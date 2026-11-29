package handlers

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"

	"github.com/firzaaditiya/backend-fim/internal/api/middleware"
	"github.com/firzaaditiya/backend-fim/internal/backup"
	"github.com/firzaaditiya/backend-fim/internal/config"
	"github.com/firzaaditiya/backend-fim/internal/ledger"
	"github.com/firzaaditiya/backend-fim/internal/models"
	"github.com/firzaaditiya/backend-fim/internal/quarantine"
	"github.com/firzaaditiya/backend-fim/internal/realtime"
	"github.com/firzaaditiya/backend-fim/internal/scanner"
)

// MaintenanceHandler menangani toggle maintenance mode dan rebuild baseline
// pasca update / instalasi plugin.
type MaintenanceHandler struct {
	cfg     *config.Config
	scanner *scanner.Scanner
	ledger  *ledger.Ledger
	hub     *realtime.Hub
}

func NewMaintenanceHandler(cfg *config.Config, s *scanner.Scanner, l *ledger.Ledger, hub *realtime.Hub) *MaintenanceHandler {
	return &MaintenanceHandler{cfg: cfg, scanner: s, ledger: l, hub: hub}
}

func (h *MaintenanceHandler) Enable(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	// Actor dihitung di awal: mutasi di bawah tidak menaikkan epoch, tetapi
	// polanya diseragamkan dengan handler lain (lihat appendAdminBlock).
	actor := actorFromRequest(r, h.cfg, h.ledger)
	h.scanner.SetMaintenanceMode(true)
	log.Println("[Maintenance] Mode ENABLED - scan cycles akan di-skip")
	publishState(h.hub, h.scanner, "maintenance_enabled")
	audited := appendAdminBlock(h.ledger, actor, models.ActionMaintenanceOn, "")
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"maintenance_mode": true,
		"message":          "maintenance mode enabled",
		"audited":          audited,
	})
}

func (h *MaintenanceHandler) Disable(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	actor := actorFromRequest(r, h.cfg, h.ledger)
	h.scanner.SetMaintenanceMode(false)
	log.Println("[Maintenance] Mode DISABLED - scan cycles resumed")
	publishState(h.hub, h.scanner, "maintenance_disabled")
	audited := appendAdminBlock(h.ledger, actor, models.ActionMaintenanceOff, "")
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"maintenance_mode": false,
		"message":          "maintenance mode disabled",
		"audited":          audited,
	})
}

// UpdateBaseline melakukan re-scan penuh dan menggantikan baseline lama.
// Digunakan setelah admin selesai update plugin WordPress agar file yang
// legitimately berubah tidak dilaporkan sebagai anomali.
func (h *MaintenanceHandler) UpdateBaseline(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	actor := actorFromRequest(r, h.cfg, h.ledger)

	if h.scanner.IsRunning() && !h.scanner.IsMaintenance() {
		writeErrorCode(w, http.StatusConflict, "monitoring_running", "stop monitoring or enable maintenance mode before rebuilding baseline")
		return
	}

	// Rebuild membuang entri baseline untuk file yang tidak terbaca saat
	// re-scan — termasuk file yang sedang dikarantina (chmod 000). Bila
	// file itu dilepas setelah rebuild, ia tidak ada lagi di baseline dan
	// siklus berikutnya melaporkannya CREATED lalu mengkarantinanya lagi:
	// admin mengira pelepasannya gagal. Tolak rebuild selama masih ada
	// file terkarantina; admin harus melepasnya dulu (atau menghapusnya
	// dari disk) sebelum rebuild.
	qfiles, err := h.ledger.QuarantinedFiles()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "failed to check quarantine state")
		return
	}
	if len(qfiles) > 0 {
		paths := make([]string, 0, len(qfiles))
		for _, f := range qfiles {
			paths = append(paths, f.FilePath)
		}
		middleware.WriteErrorBody(w, http.StatusConflict, struct {
			middleware.ErrorBody
			QuarantinedFiles []string `json:"quarantined_files"`
		}{
			ErrorBody: middleware.ErrorBody{
				Error: "baseline rebuild refused: files are still quarantined; release or delete them first",
				Code:  "files_quarantined",
			},
			QuarantinedFiles: paths,
		})
		return
	}

	// Alasan rebuild wajib (T-03): rebuild baseline menghapus jejak
	// perubahan sebelumnya, jadi alasannya harus tercatat di ledger.
	reason, ok := parseReason(r)
	if !ok {
		writeErrorCode(w, http.StatusBadRequest, "reason_required", "reason required (1-500 characters)")
		return
	}

	log.Println("[Maintenance] Rebuilding baseline...")

	total, err := scanAndSaveBaseline(h.scanner, h.ledger)
	if err != nil {
		log.Printf("[Maintenance] Baseline rebuild failed: %v", err)
		writeBaselineError(w, err)
		return
	}

	log.Printf("[Maintenance] Baseline rebuilt with %d files", total)
	publishState(h.hub, h.scanner, "baseline_rebuilt")
	detail := reason
	audited := false
	if digest, count, derr := h.ledger.BaselineDigest(); derr != nil {
		log.Printf("[Maintenance] Baseline rebuilt but failed to compute digest: %v", derr)
		appendAdminBlock(h.ledger, actor, models.ActionBaselineUpdate, detail)
	} else {
		audited = appendAdminBlockWithDigest(h.ledger, actor, models.ActionBaselineUpdate, detail, digest, count)
	}

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"message":     "baseline rebuilt successfully",
		"total_files": total,
		"audited":     audited,
	})
}

// -----------------------------------------------------------------------------
// Quarantine
// -----------------------------------------------------------------------------

type QuarantineHandler struct {
	cfg    *config.Config
	ledger *ledger.Ledger
	hub    *realtime.Hub
}

func NewQuarantineHandler(cfg *config.Config, l *ledger.Ledger, hub *realtime.Hub) *QuarantineHandler {
	return &QuarantineHandler{cfg: cfg, ledger: l, hub: hub}
}

// Release mengembalikan permission file dari 000 ke mode ASLINYA (yang
// dicatat saat karantina). Hanya file yang berada di bawah watch path DAN
// berstatus terkarantina terakhir yang boleh dirilis. Bila catatan mode
// asli tidak ditemukan (file dikarantina sebelum v1.1.0), dipakai fallback
// 0644 dan itu dilaporkan di respons agar admin tahu ada yang tidak persis.
func (h *QuarantineHandler) Release(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	actor := actorFromRequest(r, h.cfg, h.ledger)
	var req struct {
		FilePath string `json:"file_path"`
		Reason   string `json:"reason"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.FilePath == "" {
		writeErrorCode(w, http.StatusBadRequest, "file_path_required", "file_path required")
		return
	}

	// Alasan pelepasan wajib (T-03): pelepasan adalah persetujuan operator
	// atas berkas yang tadinya dikarantina, jadi alasannya harus tercatat
	// di ledger bersama siapa yang melepas.
	reason, ok := validateReason(req.Reason)
	if !ok {
		writeErrorCode(w, http.StatusBadRequest, "reason_required", "reason required (1-500 characters)")
		return
	}

	cleanPath := filepath.Clean(req.FilePath)
	if !isPathWithinRoots(h.cfg.GetWatchPaths(), cleanPath) {
		writeErrorCode(w, http.StatusForbidden, "outside_watch_paths", "file is outside configured watch paths")
		return
	}

	quarantined, err := h.ledger.IsCurrentlyQuarantined(cleanPath)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "failed to verify quarantine state")
		return
	}
	if !quarantined {
		writeErrorCode(w, http.StatusConflict, "not_quarantined", "file is not currently quarantined")
		return
	}

	restoreMode := os.FileMode(0o644)
	restoredOriginal := false
	if stored, found, err := h.ledger.GetQuarantineMode(cleanPath); err == nil && found {
		restoreMode = os.FileMode(stored)
		restoredOriginal = true
	}

	if err := quarantine.Release(cleanPath, restoreMode); err != nil {
		// Detail error OS dicatat di server saja; klien hanya mendapat
		// pesan generik agar jalur filesystem tidak bocor ke respons.
		log.Printf("[Quarantine] Release failed for %s: %v", cleanPath, err)
		writeError(w, http.StatusInternalServerError, "failed to release file")
		return
	}
	// Catatan mode sudah tidak diperlukan lagi; kegagalan menghapusnya
	// tidak membatalkan release (hanya log, agar tidak menumpuk).
	if err := h.ledger.DeleteQuarantineMode(cleanPath); err != nil {
		log.Printf("[Quarantine] Released %s but failed to clear mode record: %v", cleanPath, err)
	}

	// Catat tindakan manual ke ledger agar jejak "siapa melepas, kapan, file
	// apa" tetap append-only dan ikut terlindungi hash-chain. Kegagalan audit
	// tidak membatalkan pelepasan file (sudah terjadi), tetapi dilaporkan.
	audited := true
	if _, err := h.ledger.AppendBlock(models.AnomalyEvent{
		FilePath: cleanPath,
		Action:   models.ActionReleased,
		Actor:    actor,
		Detail:   reason,
	}); err != nil {
		audited = false
		log.Printf("[Quarantine] Released %s but failed to record audit block: %v", cleanPath, err)
	}

	log.Printf("[Quarantine] Released: %s (mode %04o, original=%v)", cleanPath, restoreMode, restoredOriginal)
	if h.hub != nil {
		h.hub.Publish("quarantine_released", map[string]string{"file_path": cleanPath})
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"message":           fmt.Sprintf("file permission restored to %04o", restoreMode),
		"restored_mode":     fmt.Sprintf("%04o", restoreMode),
		"restored_original": restoredOriginal,
		"audited":           audited,
	})
}

// ListQuarantined mengembalikan berkas yang status TERAKHIR-nya masih
// dikarantina, beserta izin asli yang akan dipulihkan dan izin berkas
// saat ini di disk. Endpoint ini hanya membaca (Auditor boleh memakainya),
// sehingga operator dapat melihat apa yang sedang diisolasi tanpa memburu
// blok terakhir di Audit Trail. Bila berkas sudah tidak ada di disk,
// exists=false dan current_mode kosong, yang menandakan pelepasan tidak
// lagi relevan dan penghapusan dari baseline akan ditangani siklus
// pemindaian berikutnya sebagai DELETED.
func (h *QuarantineHandler) ListQuarantined(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	files, err := h.ledger.QuarantinedFiles()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "failed to list quarantined files")
		return
	}
	type item struct {
		FilePath     string  `json:"file_path"`
		OriginalMode *string `json:"original_mode"`
		CurrentMode  *string `json:"current_mode"`
		Exists       bool    `json:"exists"`
	}
	out := make([]item, 0, len(files))
	for _, f := range files {
		it := item{FilePath: f.FilePath}
		if f.OriginalMode != nil {
			m := fmt.Sprintf("%04o", *f.OriginalMode)
			it.OriginalMode = &m
		}
		if info, err := os.Lstat(f.FilePath); err == nil {
			it.Exists = true
			m := fmt.Sprintf("%04o", info.Mode().Perm())
			it.CurrentMode = &m
		}
		out = append(out, it)
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"files": out,
		"count": len(out),
	})
}

// -----------------------------------------------------------------------------
// Backup
// -----------------------------------------------------------------------------

type BackupHandler struct {
	mgr *backup.Manager
}

func NewBackupHandler(mgr *backup.Manager) *BackupHandler {
	return &BackupHandler{mgr: mgr}
}

func (h *BackupHandler) Run(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
		return
	}
	if h.mgr == nil {
		writeError(w, http.StatusServiceUnavailable, "backup manager not initialized")
		return
	}
	if err := h.mgr.RunOnce("manual"); err != nil {
		code := "backup_failed"
		if errors.Is(err, backup.ErrNoChannel) {
			code = "backup_no_channel"
		}
		writeErrorCode(w, http.StatusInternalServerError, code, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"message":     "backup executed",
		"last_run_at": h.mgr.LastRunAt(),
	})
}
