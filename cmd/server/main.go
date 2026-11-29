package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"runtime"
	"runtime/debug"
	"sort"
	"sync"
	"syscall"
	"time"

	"github.com/firzaaditiya/backend-fim/internal/api"
	"github.com/firzaaditiya/backend-fim/internal/backup"
	"github.com/firzaaditiya/backend-fim/internal/config"
	"github.com/firzaaditiya/backend-fim/internal/ledger"
	"github.com/firzaaditiya/backend-fim/internal/metrics"
	"github.com/firzaaditiya/backend-fim/internal/models"
	"github.com/firzaaditiya/backend-fim/internal/notifier"
	"github.com/firzaaditiya/backend-fim/internal/quarantine"
	"github.com/firzaaditiya/backend-fim/internal/realtime"
	"github.com/firzaaditiya/backend-fim/internal/scanner"
)

// CriticalAnomalyThreshold: jumlah anomali dalam satu cycle yang memicu
// backup ledger otomatis di luar jadwal 24 jam.
const CriticalAnomalyThreshold = 5

const (
	// alertQueueSize adalah kapasitas antrean alert Telegram; jauh di atas
	// volume normal (~5 pekerjaan per siklus).
	alertQueueSize = 64
	// shutdownTimeout membatasi waktu menunggu request HTTP yang sedang
	// berjalan saat shutdown.
	shutdownTimeout = 10 * time.Second
	// alertDrainTimeout membatasi waktu menunggu alert yang sedang dikirim.
	alertDrainTimeout = 5 * time.Second
)

// unresolved mencatat anomali yang belum berhasil dikarantina (atau file yang
// tidak terbaca). Deteksi berulang dengan fingerprint sama tidak ditulis lagi
// ke ledger setiap siklus, tetapi tetap dicatat di log agar tidak silent.
var (
	unresolvedMu sync.Mutex
	unresolved   = make(map[string]string)

	scanAlertMu sync.Mutex
	lastScanErr string
)

func main() {
	log.SetFlags(log.LstdFlags | log.Lshortfile)
	log.Println("[FIM] Starting File Integrity Monitoring System...")

	configPath := getConfigPath()

	cfg, err := config.Load(configPath)
	if err != nil {
		log.Fatalf("[FIM] Failed to load config: %v", err)
	}

	log.Printf("[FIM] Config loaded. Server port: %s, Workers: %d", cfg.ServerPort, cfg.WorkerCount)
	log.Printf("[FIM] Watch paths: %v", cfg.WatchPaths)

	db, err := ledger.New(cfg.DBPath)
	if err != nil {
		log.Fatalf("[FIM] Failed to initialize ledger: %v", err)
	}
	log.Println("[FIM] Ledger initialized")

	sc := scanner.New(cfg.GetWorkerCount(), cfg.GetWatchPaths())
	sc.SetExcludeGlobs(cfg.GetExcludeGlobs())
	log.Println("[FIM] Scanner initialized")

	tg := notifier.NewTelegram(cfg.TelegramToken, cfg.TelegramChatID)
	log.Println("[FIM] Telegram notifier initialized")

	// Backup manager: default interval 24 jam.
	bm := backup.NewManager(db, tg, cfg.BackupWebhookURL, 24*time.Hour)
	bm.Start()
	log.Println("[FIM] Backup manager started (24h interval)")

	// Hub realtime untuk SSE (dashboard live update).
	hub := realtime.NewHub()
	log.Println("[FIM] Realtime hub initialized")

	// Antrean alert Telegram: pengiriman berjalan di goroutine terpisah agar
	// API Telegram yang lambat/mati tidak pernah menahan pipeline scan.
	alertJobs := make(chan alertJob, alertQueueSize)
	stopBackground := make(chan struct{})
	alertDone := startAlertWorker(tg, alertJobs, stopBackground)

	// Verifikasi rantai terjadwal: sekali per jam, plus sekali sesaat
	// setelah boot agar status "terakhir diverifikasi" segera tersedia.
	verifyDone := startVerificationLoop(db, alertJobs, stopBackground)

	sc.RegisterScanCycle(func() {
		runFullScanCycle(sc, db, bm, hub, alertJobs)
	})

	router := api.NewRouter(cfg, db, sc, tg, bm, hub)

	snap := cfg.Snapshot()

	// Secret HMAC webhook (env-only, FIM_WEBHOOK_SECRET). Kosong berarti
	// webhook dikirim tanpa tanda tangan.
	bm.SetWebhookSecret(snap.WebhookSecret)

	// Auto-resume monitoring (sejak v1.1.0): status monitoring dipertahankan
	// di config.json oleh handler Start/Stop, jadi restart proses (mis.
	// systemctl restart, reboot VPS) TIDAK mematikan perlindungan secara
	// diam-diam. Shutdown proses tidak mengubah flag ini; hanya tombol Stop
	// di dashboard yang boleh mematikannya. Bila baseline kosong (mis. DB
	// di-reset), flag dibersihkan agar tidak mencoba start tiap boot.
	if snap.MonitoringEnabled {
		if count, err := db.GetBaselineCount(); err != nil {
			log.Printf("[FIM] Auto-resume skipped: cannot read baseline: %v", err)
		} else if count == 0 {
			log.Println("[FIM] Auto-resume skipped: baseline empty, clearing flag")
			cfg.Update(func(c *config.Config) { c.MonitoringEnabled = false })
			if err := cfg.Persist(); err != nil {
				log.Printf("[FIM] Failed to persist cleared monitoring flag: %v", err)
			}
		} else {
			sc.StartMonitoring(snap.ScanIntervalSec)
			log.Printf("[FIM] Monitoring auto-resumed (%d baseline files)", count)
		}
	}

	server := &http.Server{
		Addr:              snap.ServerPort,
		Handler:           router,
		ReadTimeout:       15 * time.Second,
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	log.Printf("[FIM] REST API server starting on %s", snap.ServerPort)
	log.Printf("[FIM] Login endpoint: %s", snap.LoginPath)

	// Sinyal didaftarkan sebelum listener berjalan agar SIGTERM yang datang
	// sesaat setelah boot tetap melewati jalur shutdown yang rapi.
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)

	serveErr := make(chan error, 1)
	go func() { serveErr <- server.ListenAndServe() }()

	exitCode := 0
	select {
	case sig := <-sigChan:
		log.Printf("[FIM] Received %s, shutting down...", sig)
	case err := <-serveErr:
		if !errors.Is(err, http.ErrServerClosed) {
			log.Printf("[FIM] Server failed: %v", err)
			exitCode = 1
		}
	}

	// Urutan shutdown penting:
	//  1. Hub SSE ditutup dulu: stream berumur panjang tidak pernah idle,
	//     jadi server.Shutdown akan menunggu sampai timeout bila stream
	//     masih terbuka.
	//  2. HTTP berhenti menerima request dan menunggu request yang sedang
	//     berjalan, sehingga tidak ada handler yang menyalakan monitoring
	//     atau menulis ledger setelah langkah berikutnya.
	//  3. Scanner, backup, dan goroutine latar dihentikan dan ditunggu.
	//  4. Ledger ditutup terakhir.
	hub.Close()
	ctx, cancel := context.WithTimeout(context.Background(), shutdownTimeout)
	if err := server.Shutdown(ctx); err != nil {
		log.Printf("[FIM] HTTP shutdown incomplete: %v", err)
	}
	cancel()
	sc.StopMonitoring()
	bm.Stop()
	close(stopBackground)
	<-verifyDone
	// Worker alert tidak menyentuh ledger; tunggu sebentar agar alert
	// yang sedang dikirim sempat selesai tanpa menahan systemd stop.
	select {
	case <-alertDone:
	case <-time.After(alertDrainTimeout):
		log.Println("[FIM] Alert worker still sending; exiting without waiting")
	}

	if err := db.Close(); err != nil {
		log.Printf("[FIM] Failed to close ledger: %v", err)
		exitCode = 1
	}
	if exitCode != 0 {
		os.Exit(exitCode)
	}
	log.Println("[FIM] Server stopped gracefully")
}

func getConfigPath() string {
	if p := os.Getenv("FIM_CONFIG_PATH"); p != "" {
		return p
	}
	return "./data/config.json"
}

func eventFingerprint(e models.AnomalyEvent) string {
	return e.Action + "|" + e.OldHash + "|" + e.NewHash + "|" + e.ScanErr + "|" + e.QuarantineErr
}

func isUnresolved(path, fingerprint string) bool {
	unresolvedMu.Lock()
	defer unresolvedMu.Unlock()
	return unresolved[path] == fingerprint
}

func markUnresolved(path, fingerprint string) {
	unresolvedMu.Lock()
	unresolved[path] = fingerprint
	unresolvedMu.Unlock()
}

func clearUnresolved(path string) {
	unresolvedMu.Lock()
	delete(unresolved, path)
	unresolvedMu.Unlock()
}

// alertJob adalah satu pekerjaan pengiriman Telegram. Seluruh alert
// Telegram berjalan lewat antrean ini (sejak v1.5.0) agar API Telegram yang
// lambat/mati tidak pernah menahan pipeline scan: pengiriman sinkron (retry
// sampai ~48 detik per pesan, sampai ~190 detik per siklus) bisa melewati
// interval 120 detik dan membuat siklus berikut di-skip sebagai overlap —
// tepat saat ketepatan deteksi paling dibutuhkan.
type alertKind int

const (
	alertSystem   alertKind = iota // kegagalan operasional (judul + pesan)
	alertFailures                  // karantina gagal dalam satu siklus
	alertBlocks                    // anomali yang tercatat dalam satu siklus
)

func (k alertKind) String() string {
	switch k {
	case alertSystem:
		return "system"
	case alertFailures:
		return "failures"
	case alertBlocks:
		return "blocks"
	default:
		return "unknown"
	}
}

type alertJob struct {
	kind     alertKind
	title    string
	message  string
	failures []notifier.QuarantineFailure
	blocks   []*models.Block
	recorded int
}

func startAlertWorker(tg *notifier.Telegram, jobs <-chan alertJob, stop <-chan struct{}) <-chan struct{} {
	done := make(chan struct{})
	go func() {
		defer close(done)
		for {
			select {
			case job := <-jobs:
				if tg == nil || !tg.IsConfigured() {
					continue
				}
				switch job.kind {
				case alertSystem:
					if err := tg.SendSystemAlert(job.title, job.message); err != nil {
						log.Printf("[Telegram] System alert failed: %v", err)
					}
				case alertFailures:
					if err := tg.SendQuarantineFailures(job.failures); err != nil {
						log.Printf("[Telegram] Quarantine-failure alert failed: %v", err)
					}
				case alertBlocks:
					if len(job.blocks) <= 3 {
						for _, block := range job.blocks {
							if err := tg.SendAlert(block); err != nil {
								log.Printf("[Telegram] Alert failed: %v", err)
							}
						}
					} else if err := tg.SendBatchAlert(job.blocks, job.recorded); err != nil {
						log.Printf("[Telegram] Batch alert failed: %v", err)
					}
				}
			case <-stop:
				return
			}
		}
	}()
	return done
}

// verificationInterval adalah jeda verifikasi rantai terjadwal (T-06).
// Verifikasi pertama berjalan 1 menit setelah boot (bukan langsung —
// daemon butuh waktu menyelesaikan auto-resume monitoring), lalu setiap
// jam. Interval ini sengaja konstanta, bukan konfigurasi: jangkar
// eksternal hanya bermakna bila verifikasinya berjalan tanpa perlu
// diingat operator.
const verificationInterval = time.Hour

const verificationFirstDelay = time.Minute

// startVerificationLoop menjalankan verifikasi rantai + digest baseline
// secara berkala di goroutine terpisah. Hasilnya dicatat (lihat
// runVerification) dan ditampilkan dasbor sebagai "terakhir
// diverifikasi". Kegagalan RANTAI memicu alert Telegram URGENT —
// ketidakcocokan digest baseline TIDAK dialert: perubahan sah (unggahan,
// update plugin) memang membuat digest usang sampai rebuild, dan alert
// untuk itu hanya akan melatih operator mengabaikan alert.
func startVerificationLoop(db *ledger.Ledger, alertJobs chan<- alertJob, stop <-chan struct{}) <-chan struct{} {
	done := make(chan struct{})
	go func() {
		defer close(done)
		timer := time.NewTimer(verificationFirstDelay)
		defer timer.Stop()
		ticker := time.NewTicker(verificationInterval)
		defer ticker.Stop()
		for {
			select {
			case <-timer.C:
				runVerification(db, alertJobs)
			case <-ticker.C:
				runVerification(db, alertJobs)
			case <-stop:
				return
			}
		}
	}()
	return done
}

// runVerification memeriksa rantai dan digest baseline, mencatat hasilnya
// (bertahan melewati restart), dan mengirim alert bila rantai rusak.
// Mengembalikan hasil yang dicatat, agar bisa diuji tanpa worker.
func runVerification(db *ledger.Ledger, alertJobs chan<- alertJob) models.LastVerification {
	chain := db.VerifyChain()
	baseline, berr := db.VerifyBaselineDigest()

	lv := models.LastVerification{
		VerifiedAt:      chain.VerifiedAt,
		ChainValid:      chain.Valid,
		ChainMessage:    chain.Message,
		HeadBlockID:     chain.HeadBlockID,
		HeadHash:        chain.HeadHash,
		TotalBlocks:     chain.TotalBlocks,
		BaselineMatch:   berr == nil && baseline.Match,
		BaselineBlockID: baseline.BlockID,
		BaselineMessage: baseline.Message,
	}
	if berr != nil {
		lv.BaselineMessage = berr.Error()
	}
	if err := db.RecordVerification(lv); err != nil {
		log.Printf("[Verify] Failed to record verification: %v", err)
	}

	if !chain.Valid {
		log.Printf("[Verify] CHAIN INVALID at %s: %s", chain.FailedBlock, chain.Message)
		enqueueAlert(alertJobs, alertJob{
			kind:  alertSystem,
			title: notifier.TitleChainBroken,
			message: fmt.Sprintf("Verifikasi rantai terjadwal GAGAL pada %s: %s. Block terakhir: %s, head hash: %s. Segera periksa ledger — jangan jalankan baseline/update sebelum penyebabnya jelas.",
				chain.FailedBlock, chain.Message, chain.HeadBlockID, chain.HeadHash),
		})
	} else if !lv.BaselineMatch {
		log.Printf("[Verify] Chain OK (%d blocks, head %s); baseline mismatch: %s", chain.TotalBlocks, chain.HeadBlockID, lv.BaselineMessage)
	} else {
		log.Printf("[Verify] Chain OK (%d blocks, head %s); baseline match", chain.TotalBlocks, chain.HeadBlockID)
	}
	return lv
}

// enqueueAlert mengirim pekerjaan ke antrean tanpa pernah memblokir
// pipeline scan. Bila antrean penuh (64 pekerjaan tertunda — jauh di atas
// volume normal ~5 per siklus), pekerjaan dibuang dan dicatat di log.
// jobs boleh nil (pengujian tanpa worker): pekerjaan dibuang diam-diam.
func enqueueAlert(jobs chan<- alertJob, job alertJob) {
	if jobs == nil {
		return
	}
	select {
	case jobs <- job:
	default:
		log.Printf("[Telegram] Alert queue full, dropping %s alert", job.kind)
	}
}

// notifyScanFailure mengirim satu peringatan per jenis error. Pengulangan
// setiap siklus tidak dikirim ulang agar kanal tidak banjir, tetapi tetap
// dicatat di log oleh caller.
func notifyScanFailure(jobs chan<- alertJob, err error) {
	message := err.Error()

	scanAlertMu.Lock()
	if message == lastScanErr {
		scanAlertMu.Unlock()
		return
	}
	lastScanErr = message
	scanAlertMu.Unlock()

	enqueueAlert(jobs, alertJob{kind: alertSystem, title: notifier.TitleScanFailed, message: message})
}

func clearScanFailure() {
	scanAlertMu.Lock()
	lastScanErr = ""
	scanAlertMu.Unlock()
}

// baselineUpdateAllowed memastikan file berbahaya tidak pernah dianggap
// "normal" saat karantina gagal. DELETED selalu boleh dihapus dari baseline;
// CREATED/MODIFIED/MODE_CHANGED hanya boleh setelah chmod berhasil;
// UNREADABLE tidak pernah boleh karena isi terbaru tidak pernah berhasil
// dibaca.
func baselineUpdateAllowed(action string, qres quarantine.Result) bool {
	switch action {
	case models.ActionDeleted:
		return true
	case models.ActionCreated, models.ActionModified, models.ActionModeChanged:
		return qres.Success
	default:
		return false
	}
}

// quarantineLeavesReadable: di Windows karantina hanya menyetel atribut
// ReadOnly, sehingga berkas terkarantina tetap terbaca dan hashing tidak
// gagal. Variabel (bukan konstanta) agar uji dapat memeriksa kedua perilaku.
var quarantineLeavesReadable = runtime.GOOS == "windows"

// filterActiveQuarantine membuang hasil hash berkas yang sedang dikarantina
// (chmod 000 / ReadOnly) dan belum berubah sejak itu, bukan karena serangan
// baru. Di Linux hasil itu berupa galat baca; di Windows berkas tetap
// terbaca, dan tanpa penyaringan ini izin ReadOnly hasil karantina sendiri
// terbaca sebagai MODE_CHANGED pada siklus berikutnya (dan menimpa catatan
// izin asli yang dipakai saat pelepasan).
// Baseline untuk path tersebut juga tidak dibandingkan agar tidak muncul
// DELETED palsu. File yang hilang, berubah ukuran/mtime, atau izinnya sudah
// dikembalikan tetap dibandingkan normal.
func filterActiveQuarantine(results []models.ScanResult, baseline map[string]models.FileRecord, quarantined map[string]bool) []models.ScanResult {
	if len(quarantined) == 0 || len(results) == 0 {
		return results
	}

	filtered := make([]models.ScanResult, 0, len(results))
	for _, r := range results {
		if !quarantined[r.Path] || (r.Err == nil && !quarantineLeavesReadable) {
			filtered = append(filtered, r)
			continue
		}

		rec, inBaseline := baseline[r.Path]
		if !inBaseline {
			// File baru yang tidak terbaca dan bukan hasil karantina kita:
			// tetap laporkan sebagai UNREADABLE.
			filtered = append(filtered, r)
			continue
		}

		info, err := os.Lstat(r.Path)
		if err != nil || !isQuarantineEffective(info) {
			filtered = append(filtered, r)
			continue
		}
		if info.Size() != rec.Size || !rec.ModTime.Equal(info.ModTime()) {
			// Isi berubah setelah karantina; jangan diamkan.
			filtered = append(filtered, r)
			continue
		}

		delete(baseline, r.Path)
	}
	return filtered
}

func isQuarantineEffective(info os.FileInfo) bool {
	if info == nil || info.Mode()&os.ModeSymlink != 0 {
		return false
	}
	if runtime.GOOS == "windows" {
		// os.Chmod(000) di Windows menjadi atribut ReadOnly.
		return info.Mode().Perm()&0o200 == 0
	}
	return info.Mode().Perm()&0o444 == 0
}

// detectQuarantineBreaches memeriksa ulang setiap berkas yang tercatat
// dikarantina (T-01, v1.6.0). Tanpa langkah ini, pemulihan izin oleh pemilik
// berkas lolos diam-diam: setelah karantina berhasil, baseline menyimpan
// hash dan mode hasil scan SEBELUM chmod 000, sehingga chmod kembali ke
// mode asli membuat hash dan mode sama persis dengan baseline dan
// perbandingan biasa tidak memicu event apa pun — sementara ledger tetap
// menyatakan berkas terkarantina.
//
// Pemeriksaan memakai definisi "karantina berlaku" yang sama dengan
// filterActiveQuarantine (isQuarantineEffective): berkas dianggap dibobol
// bila dapat dibaca atau dijalankan lagi. Berkas yang hanya bisa ditulis
// (mis. 0200) tetap dianggap karantina berlaku karena tidak dapat dibaca
// maupun dijalankan; begitu izinnya dipulihkan penuh, MODIFIED atau breach
// akan menangkapnya pada siklus itu.
//
// Hanya path TANPA event perbandingan yang diperiksa: bila perbandingan
// sudah menghasilkan event (mis. MODIFIED karena isi ikut berubah), alur
// normal yang menangani — termasuk karantina ulang — sehingga tidak ada
// blok ganda untuk satu kejadian. Berkas yang hilang dilewati: DELETED
// sudah ditangani perbandingan. OldMode selalu 000 (izin yang seharusnya
// berlaku saat dikarantina); NewMode adalah izin yang ditemukan di disk.
func detectQuarantineBreaches(baseline map[string]models.FileRecord, quarantined map[string]bool, eventPaths map[string]bool, scanMap map[string]models.ScanResult) []models.AnomalyEvent {
	if len(quarantined) == 0 {
		return nil
	}
	paths := make([]string, 0, len(quarantined))
	for p := range quarantined {
		paths = append(paths, p)
	}
	sort.Strings(paths)

	var breaches []models.AnomalyEvent
	for _, path := range paths {
		if eventPaths[path] {
			continue
		}
		info, err := os.Lstat(path)
		if err != nil {
			continue
		}
		if isQuarantineEffective(info) {
			continue
		}
		ev := models.AnomalyEvent{
			FilePath: path,
			Action:   models.ActionQuarantineBreach,
			OldMode:  0,
			NewMode:  uint32(info.Mode().Perm()),
		}
		if rec, ok := baseline[path]; ok {
			ev.OldHash = rec.Hash
		}
		if sr, ok := scanMap[path]; ok {
			ev.NewHash = sr.Hash
			if sr.Err != nil {
				ev.ScanErr = sr.Err.Error()
			}
		}
		breaches = append(breaches, ev)
	}
	return breaches
}

// runFullScanCycle adalah pipeline eksekusi satu siklus scan:
//
//	metrics.Start()  →  scanner.Scan()  →  compare  →  quarantine  →  ledger.AppendBlock  →  metrics.Finish → saveMetric  →  broadcast SSE  →  telegram alert (async, via antrean)  →  optional backup
func runFullScanCycle(sc *scanner.Scanner, db *ledger.Ledger, bm *backup.Manager, hub *realtime.Hub, alertJobs chan<- alertJob) {
	// Satu panic di pipeline tidak boleh mematikan daemon. FinishScan (defer
	// yang didaftarkan di bawah) tetap dijalankan lebih dulu karena urutan LIFO.
	defer func() {
		if rec := recover(); rec != nil {
			log.Printf("[Scan] PANIC recovered: %v\n%s", rec, debug.Stack())
			if hub != nil {
				hub.Publish("status", map[string]interface{}{
					"reason":           "scan_panic",
					"is_monitoring":    sc.IsRunning(),
					"maintenance_mode": sc.IsMaintenance(),
				})
			}
		}
	}()

	cycle := metrics.Start()

	// 0) Maintenance mode gate
	if sc.IsMaintenance() {
		cycle.MarkSkipped("maintenance_mode")
		m := cycle.Finish(0, 0, 0)
		saveMetric(db, m)
		broadcastScan(hub, m)
		log.Println("[Scan] Skipped: maintenance mode active")
		return
	}

	// 1) Overlap guard
	if !sc.TryStartScan() {
		cycle.MarkSkipped("overlap")
		m := cycle.Finish(0, 0, 0)
		saveMetric(db, m)
		broadcastScan(hub, m)
		log.Println("[Scan] Skipped: previous scan cycle still running")
		return
	}
	defer sc.FinishScan()

	log.Println("[Scan] Starting scan cycle...")

	// 2) Scan
	results, err := sc.Scan()
	if err != nil {
		log.Printf("[Scan] Error during scan: %v", err)
		notifyScanFailure(alertJobs, err)
		m := cycle.Finish(0, 0, 0)
		saveMetric(db, m)
		broadcastScan(hub, m)
		return
	}
	clearScanFailure()

	// File yang berhasil dibaca menandakan masalah sementara sudah pulih.
	// Hapus penanda unresolved agar masalah baru pada path yang sama tetap
	// dilaporkan (bukan selamanya dianggap duplikat).
	for _, r := range results {
		if r.Err == nil {
			clearUnresolved(r.Path)
		}
	}

	baseline, err := db.GetBaseline()
	if err != nil {
		log.Printf("[Scan] Error getting baseline: %v", err)
		m := cycle.Finish(len(results), 0, 0)
		saveMetric(db, m)
		broadcastScan(hub, m)
		return
	}

	if len(baseline) == 0 {
		log.Println("[Scan] No baseline found. Please initialize baseline first.")
		m := cycle.Finish(len(results), 0, 0)
		saveMetric(db, m)
		broadcastScan(hub, m)
		return
	}

	// File yang sedang dikarantina memang tidak dapat dibaca di Linux.
	// Jangan laporkan sebagai UNREADABLE/DELETED berulang setiap siklus.
	quarantinedPaths, qerr := db.GetCurrentlyQuarantinedPaths()
	if qerr != nil {
		log.Printf("[Scan] Failed to load quarantine state: %v", qerr)
	} else {
		results = filterActiveQuarantine(results, baseline, quarantinedPaths)
	}

	// 3) Compare.
	compareResult := scanner.CompareWithBaseline(results, baseline, sc.Exclusions())

	// Adopsi mode baseline lama (Mode == 0, dari sebelum v1.5.0): satu
	// transaksi, tanpa event — agar perubahan izin pada siklus berikutnya
	// benar-benar terdeteksi dan 3901 file lama tidak sekaligus
	// dilaporkan berubah pada siklus pertama setelah upgrade.
	if len(compareResult.ModeAdoptions) > 0 {
		if err := db.AdoptBaselineModes(compareResult.ModeAdoptions); err != nil {
			log.Printf("[Scan] Failed to adopt baseline modes: %v", err)
		} else {
			log.Printf("[Scan] Adopted modes for %d baseline file(s) (pre-v1.5.0 records)", len(compareResult.ModeAdoptions))
		}
	}
	if compareResult.SkippedOversize > 0 {
		log.Printf("[Scan] %d file(s) skipped (oversize >50 MB, non-kode): isi tidak diperiksa", compareResult.SkippedOversize)
	}
	if compareResult.ExcludedFiles > 0 {
		log.Printf("[Scan] %d file(s) excluded from detection (exclude_globs / uploads policy)", compareResult.ExcludedFiles)
	}

	// Map hasil scan untuk lookup (dipakai deteksi breach dan pembaruan
	// baseline di bawah).
	scanMap := make(map[string]models.ScanResult, len(results))
	for _, r := range results {
		if r.Err == nil {
			scanMap[r.Path] = r
		}
	}

	// Berkas yang dikecualikan (T-05) tetap masuk baseline agar terlacak
	// dan tercakup digest — yang tidak terjadi hanyalah event dan
	// karantina. Entri ditulis hanya bila berkasnya baru atau berubah
	// (bandingkan dengan baseline), agar siklus yang tenang tidak menulis
	// ulang seluruh baseline setiap kali.
	for _, path := range compareResult.Excluded {
		sr, ok := scanMap[path]
		if !ok {
			continue
		}
		if rec, exists := baseline[path]; exists && rec.Hash == sr.Hash && rec.Mode == sr.Mode && rec.Size == sr.Size {
			continue
		}
		if err := db.UpdateBaselineEntry(models.RecordFromScan(sr, time.Now())); err != nil {
			log.Printf("[Scan] Failed to update baseline entry for excluded file %s: %v", path, err)
		}
	}

	// 3b) Verifikasi karantina (T-01, v1.6.0): pembatalan karantina oleh
	// pemilik berkas tidak menghasilkan event perbandingan, jadi periksa
	// ulang lewat Lstat. Event breach digabung ke daftar event agar
	// dikarantina ulang, dicatat di ledger, dan dialert seperti anomali
	// lain; bila tidak ada event sama sekali, siklus tetap berakhir
	// sebagai "No anomalies detected".
	eventPaths := make(map[string]bool, len(compareResult.AllEvents()))
	for _, ev := range compareResult.AllEvents() {
		eventPaths[ev.FilePath] = true
	}
	breachEvents := detectQuarantineBreaches(baseline, quarantinedPaths, eventPaths, scanMap)
	if len(breachEvents) > 0 {
		log.Printf("[Scan] ALERT: %d quarantine breach(es) detected!", len(breachEvents))
	}
	allEvents := append(compareResult.AllEvents(), breachEvents...)
	totalAnomalies := compareResult.TotalAnomalies() + len(breachEvents)

	if totalAnomalies == 0 {
		log.Println("[Scan] Scan complete. No anomalies detected.")
		m := cycle.Finish(len(results), 0, 0)
		m.SkippedOversize = compareResult.SkippedOversize
		m.ExcludedFiles = compareResult.ExcludedFiles
		saveMetric(db, m)
		broadcastScan(hub, m)
		return
	}

	log.Printf("[Scan] ALERT: %d anomalies detected!", totalAnomalies)

	// 4) Quarantine + AppendBlock (per event)
	var blocks []*models.Block
	var quarantinedCount int
	var quarantineFailures []notifier.QuarantineFailure

	for _, event := range allEvents {
		// Karantina untuk CREATED/MODIFIED/MODE_CHANGED/UNREADABLE.
		// DELETED tidak punya file.
		attemptQuarantine := event.Action != models.ActionDeleted
		var qres quarantine.Result

		if attemptQuarantine {
			qres = quarantine.Apply(event.FilePath)
			event.Quarantined = qres.Success

			switch {
			case qres.Err != nil:
				event.QuarantineErr = qres.Err.Error()
				log.Printf("[Quarantine] FAILED for %s: %v", event.FilePath, qres.Err)
			case qres.SkipReason != "":
				event.QuarantineErr = qres.SkipReason
				log.Printf("[Quarantine] SKIPPED for %s: %s", event.FilePath, qres.SkipReason)
			default:
				quarantinedCount++
				log.Printf("[Quarantine] OK: %s (chmod 000)", event.FilePath)
				// Catat permission asli agar Release mengembalikannya
				// persis (bukan default 0644). Gagal mencatat tidak
				// membatalkan karantina; Release memakai fallback 0644.
				if err := db.RecordQuarantineMode(event.FilePath, uint32(qres.OriginalMode)); err != nil {
					log.Printf("[Quarantine] Failed to record original mode for %s: %v", event.FilePath, err)
				}
			}
		}

		// Alasan file tidak dapat dipindai tetap disimpan di ledger. Bila
		// karantina juga gagal, kedua alasan digabung agar admin tahu bahwa
		// file belum benar-benar dilumpuhkan.
		if event.Action == models.ActionUnreadable && event.ScanErr != "" {
			if event.QuarantineErr != "" {
				event.QuarantineErr = "pemindaian: " + event.ScanErr + "; karantina: " + event.QuarantineErr
			} else {
				event.QuarantineErr = "pemindaian: " + event.ScanErr
			}
		}

		// Deteksi berulang untuk masalah yang sama tidak ditulis ulang setiap
		// siklus. Alasan (Ops/ScanErr) ikut fingerprint agar perubahan jenis
		// masalah tetap memicu alert baru.
		fingerprint := eventFingerprint(event)
		persistent := event.Action == models.ActionUnreadable ||
			(attemptQuarantine && !qres.Success)
		if persistent && isUnresolved(event.FilePath, fingerprint) {
			log.Printf("[Scan] Unresolved anomaly still present (alert suppressed): %s", event.FilePath)
			continue
		}

		// Append ke ledger. Baseline TIDAK boleh diperbarui bila append gagal,
		// agar temuan yang sama dicoba lagi pada siklus berikutnya.
		block, err := db.AppendBlock(event)
		if err != nil {
			log.Printf("[Scan] Failed to record anomaly: %v", err)
			continue
		}
		blocks = append(blocks, block)

		if persistent {
			markUnresolved(event.FilePath, fingerprint)
		} else {
			clearUnresolved(event.FilePath)
		}

		if attemptQuarantine && !qres.Success {
			reason := event.QuarantineErr
			if reason == "" {
				reason = "karantina dilewati"
			}
			quarantineFailures = append(quarantineFailures, notifier.QuarantineFailure{
				FilePath: event.FilePath,
				Reason:   reason,
			})
		}

		// Auto-update baseline HANYA setelah file berhasil dikarantina.
		// Bila karantina gagal/dilewati, baseline lama dipertahankan supaya
		// file berbahaya tidak "dianggap normal" pada siklus berikutnya.
		switch event.Action {
		case models.ActionDeleted:
			if err := db.RemoveBaselineEntry(event.FilePath); err != nil {
				log.Printf("[Scan] Failed to remove baseline entry: %v", err)
			}
			// Catatan mode karantina sudah tidak relevan: file-nya hilang.
			if err := db.DeleteQuarantineMode(event.FilePath); err != nil {
				log.Printf("[Scan] Failed to clear quarantine mode record: %v", err)
			}
		case models.ActionModified, models.ActionCreated, models.ActionModeChanged:
			if !baselineUpdateAllowed(event.Action, qres) {
				log.Printf("[Scan] Baseline retained for %s (quarantine not successful)", event.FilePath)
				break
			}
			if sr, ok := scanMap[event.FilePath]; ok {
				if err := db.UpdateBaselineEntry(models.RecordFromScan(sr, time.Now())); err != nil {
					log.Printf("[Scan] Failed to update baseline entry: %v", err)
				}
			}
		case models.ActionUnreadable:
			log.Printf("[Scan] Baseline retained for %s (file remains unreadable)", event.FilePath)
		}
	}

	// 5) Metrics. Anomali yang sudah tercatat dan masih unresolved tidak
	// dihitung ulang agar grafik tidak naik tanpa ada temuan baru.
	recorded := len(blocks)
	m := cycle.Finish(len(results), recorded, quarantinedCount)
	m.SkippedOversize = compareResult.SkippedOversize
	m.ExcludedFiles = compareResult.ExcludedFiles
	saveMetric(db, m)
	log.Printf("[Metrics] cycle: elapsed=%dms mem_alloc=%.2fMB files=%d anomalies=%d quarantined=%d skipped_oversize=%d excluded=%d",
		m.ElapsedMs, float64(m.MemAllocBytes)/1024.0/1024.0, m.FilesScanned, m.Anomalies, m.Quarantined, m.SkippedOversize, m.ExcludedFiles)
	broadcastScan(hub, m)

	// 6) Telegram alerts — async lewat antrean (lihat startAlertWorker):
	// pipeline scan tidak pernah menunggu jaringan.
	if len(quarantineFailures) > 0 {
		enqueueAlert(alertJobs, alertJob{kind: alertFailures, failures: quarantineFailures})
	}
	if len(blocks) > 0 {
		enqueueAlert(alertJobs, alertJob{kind: alertBlocks, blocks: blocks, recorded: recorded})
	}

	// 7) Trigger backup jika temuan BARU di siklus ini dianggap kritis.
	if recorded >= CriticalAnomalyThreshold && bm != nil {
		go func(n int) {
			if err := bm.RunOnce("critical-anomaly"); err != nil {
				log.Printf("[Backup] Critical-anomaly backup failed: %v", err)
			} else {
				log.Printf("[Backup] Critical-anomaly backup executed (n=%d)", n)
			}
		}(recorded)
	}

	log.Printf("[Scan] Scan cycle complete. %d detected, %d recorded to ledger, %d suppressed (unresolved).",
		totalAnomalies, recorded, totalAnomalies-recorded)
}

// saveMetric menyimpan metrik siklus; kegagalan (mis. disk penuh) dicatat
// di log dan tidak menghentikan pipeline.
func saveMetric(db *ledger.Ledger, m models.ScanMetric) {
	if err := db.SaveMetric(m); err != nil {
		log.Printf("[Metrics] Failed to save: %v", err)
	}
}

// broadcastScan menyiarkan ringkasan siklus scan ke klien SSE. Dipanggil
// setelah metrik tersimpan agar dashboard bisa memperbarui tanpa polling.
func broadcastScan(hub *realtime.Hub, m models.ScanMetric) {
	if hub == nil {
		return
	}
	hub.Publish("scan", map[string]interface{}{
		"elapsed_ms":    m.ElapsedMs,
		"files_scanned": m.FilesScanned,
		"anomalies":     m.Anomalies,
		"quarantined":   m.Quarantined,
		"at":            m.Timestamp,
	})
}
