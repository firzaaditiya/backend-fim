package scanner

import (
	"errors"
	"log"
	"sort"

	"github.com/firzaaditiya/backend-fim/internal/models"
)

type CompareResult struct {
	Modified   []models.AnomalyEvent
	Created    []models.AnomalyEvent
	Deleted    []models.AnomalyEvent
	Unreadable []models.AnomalyEvent
	// ModeChanged mencatat perubahan izin (chmod) yang isinya tidak berubah.
	ModeChanged []models.AnomalyEvent
	// ModeAdoptions adalah path baseline lama (Mode == 0, dari sebelum
	// v1.5.0) yang modenya teramati pada siklus ini. Caller wajib menulis
	// adopsi ini ke baseline (AdoptBaselineModes) agar perubahan izin
	// pada siklus berikutnya benar-benar terdeteksi, tanpa menimbulkan
	// event palsu pada siklus pertama setelah upgrade.
	ModeAdoptions map[string]uint32
	// SkippedOversize menghitung file non-kode >50 MB yang dilewati pada
	// siklus ini (isinya tidak diperiksa).
	SkippedOversize int
	// ExcludedFiles menghitung berkas yang dikecualikan dari deteksi pada
	// siklus ini (exclude_globs atau kebijakan uploads, T-05). Berkas ini
	// tetap masuk baseline — yang tidak terjadi hanyalah event dan
	// karantina — sehingga angkanya harus terlihat di metrik dan dasbor
	// agar pengecualian tidak menjadi blind spot diam-diam.
	ExcludedFiles int
	// Excluded adalah daftar path yang dikecualikan pada siklus ini
	// (terurut, deterministik). Caller memakainya untuk memasukkan berkas
	// tersebut ke baseline tanpa event, agar baseline tetap mencerminkan
	// keadaan disk dan tercakup digest (lihat main.go).
	Excluded []string
}

// CompareWithBaseline membandingkan hasil scan dengan baseline.
// exclusions (nil = tidak ada) adalah aturan pengecualian: path yang
// dikecualikan tidak menghasilkan event apa pun, tetapi tetap dihitung di
// ExcludedFiles dan modenya tetap diadopsi bila baseline lama belum
// mencatatnya.
//
// Perbandingan memakai hash DAN mode (izin berkas). Perubahan mode saja —
// mis. chmod 777 pada file konfigurasi — menghasilkan MODE_CHANGED; hash
// yang sama dengan mode yang sama berarti tidak ada temuan. Baseline lama
// yang belum mencatat mode (Mode == 0) tidak menghasilkan event pada
// siklus pertama: modenya diadopsi diam-diam lewat ModeAdoptions.
//
// Seluruh pekerjaan berupa lookup map di memori, jadi dijalankan dalam
// satu goroutine: tidak ada I/O yang bisa diparalelkan, dan kanal + mutex
// per entri lebih mahal daripada loop biasa. Semua daftar event diurutkan
// menurut path agar ledger dan laporan reprodusibel.
func CompareWithBaseline(scanResults []models.ScanResult, baseline map[string]models.FileRecord, exclusions *Exclusions) *CompareResult {
	result := &CompareResult{ModeAdoptions: make(map[string]uint32)}
	excluded := make(map[string]struct{})
	isExcluded := func(path string) bool {
		if exclusions == nil || !exclusions.IsExcluded(path) {
			return false
		}
		excluded[path] = struct{}{}
		return true
	}

	scannedMap := make(map[string]models.ScanResult, len(scanResults))
	errorMap := make(map[string]models.ScanResult)
	skippedMap := make(map[string]models.ScanResult)
	for _, sr := range scanResults {
		switch {
		case sr.Err == nil:
			scannedMap[sr.Path] = sr
		case errors.Is(sr.Err, ErrFileOversize):
			// File yang dilewati karena batas ukuran tetap ada di disk:
			// jangan laporkan sebagai DELETED maupun UNREADABLE.
			skippedMap[sr.Path] = sr
		default:
			errorMap[sr.Path] = sr
		}
	}

	for _, record := range baseline {
		scanned, exists := scannedMap[record.Path]

		if isExcluded(record.Path) {
			// Tidak ada event untuk path ini — tetapi adopsi modenya bila
			// baseline lama belum mencatatnya, agar baseline tetap lengkap.
			if record.Mode == 0 {
				if mode := modeObservedFor(record.Path, scanned, exists, skippedMap, errorMap); mode != 0 {
					result.ModeAdoptions[record.Path] = mode
				}
			}
			continue
		}

		switch {
		case !exists:
			if skipped, ok := skippedMap[record.Path]; ok {
				// Ada tetapi tidak di-hash karena batas ukuran: bukan DELETED,
				// bukan UNREADABLE. Izinnya tetap teramati untuk adopsi mode.
				if record.Mode == 0 && skipped.Mode != 0 {
					result.ModeAdoptions[record.Path] = skipped.Mode
				}
				continue
			}
			if failed, ok := errorMap[record.Path]; ok {
				// File yang gagal dibaca tidak pernah dianggap DELETED: itu
				// akan menghapus baseline dan menciptakan blind spot permanen.
				result.Unreadable = append(result.Unreadable, models.AnomalyEvent{
					FilePath: record.Path,
					Action:   models.ActionUnreadable,
					OldHash:  record.Hash,
					OldMode:  record.Mode,
					NewMode:  failed.Mode,
					ScanErr:  failed.Err.Error(),
				})
				continue
			}
			result.Deleted = append(result.Deleted, models.AnomalyEvent{
				FilePath: record.Path,
				Action:   models.ActionDeleted,
				OldHash:  record.Hash,
				OldMode:  record.Mode,
			})
		case scanned.Hash != record.Hash:
			result.Modified = append(result.Modified, models.AnomalyEvent{
				FilePath: record.Path,
				Action:   models.ActionModified,
				OldHash:  record.Hash,
				NewHash:  scanned.Hash,
				OldMode:  record.Mode,
				NewMode:  scanned.Mode,
			})
		case record.Mode == 0:
			// Baseline lama belum mencatat mode: adopsi tanpa event agar
			// seluruh berkas lama tidak sekaligus dilaporkan berubah.
			if scanned.Mode != 0 {
				result.ModeAdoptions[record.Path] = scanned.Mode
			}
		case scanned.Mode != record.Mode:
			// Isi sama, izin berubah: tetap anomali integritas.
			result.ModeChanged = append(result.ModeChanged, models.AnomalyEvent{
				FilePath: record.Path,
				Action:   models.ActionModeChanged,
				OldHash:  scanned.Hash,
				NewHash:  scanned.Hash,
				OldMode:  record.Mode,
				NewMode:  scanned.Mode,
			})
		}
	}

	for path, sr := range scannedMap {
		if _, inBaseline := baseline[path]; inBaseline || isExcluded(path) {
			continue
		}
		result.Created = append(result.Created, models.AnomalyEvent{
			FilePath: path,
			Action:   models.ActionCreated,
			NewHash:  sr.Hash,
			NewMode:  sr.Mode,
		})
	}

	// File tak terbaca yang belum pernah ada di baseline juga dilaporkan.
	// Tanpa ini, backdoor dengan izin 000/symlink baru tidak akan pernah
	// masuk ledger.
	for path, sr := range errorMap {
		if _, inBaseline := baseline[path]; inBaseline || isExcluded(path) {
			continue
		}
		result.Unreadable = append(result.Unreadable, models.AnomalyEvent{
			FilePath: path,
			Action:   models.ActionUnreadable,
			NewMode:  sr.Mode,
			ScanErr:  sr.Err.Error(),
		})
	}

	result.SkippedOversize = len(skippedMap)
	result.ExcludedFiles = len(excluded)
	result.Excluded = make([]string, 0, len(excluded))
	for path := range excluded {
		result.Excluded = append(result.Excluded, path)
	}
	sort.Strings(result.Excluded)

	for _, events := range [][]models.AnomalyEvent{result.Modified, result.Created, result.Deleted, result.ModeChanged, result.Unreadable} {
		sortByPath(events)
	}

	log.Printf("[Scanner] Comparison done: %d modified, %d created, %d mode-changed, %d deleted, %d unreadable, %d skipped (oversize), %d excluded",
		len(result.Modified), len(result.Created), len(result.ModeChanged), len(result.Deleted), len(result.Unreadable), result.SkippedOversize, result.ExcludedFiles)

	return result
}

func sortByPath(events []models.AnomalyEvent) {
	sort.Slice(events, func(i, j int) bool { return events[i].FilePath < events[j].FilePath })
}

// modeObservedFor mengembalikan mode yang teramati untuk satu path dari
// hasil scan (dipakai adopsi mode baseline lama pada path yang
// dikecualikan — T-05). 0 berarti tidak ada mode yang teramati.
func modeObservedFor(path string, scanned models.ScanResult, scannedOK bool, skippedMap, errorMap map[string]models.ScanResult) uint32 {
	if scannedOK && scanned.Mode != 0 {
		return scanned.Mode
	}
	if skipped, ok := skippedMap[path]; ok {
		return skipped.Mode
	}
	if failed, ok := errorMap[path]; ok {
		return failed.Mode
	}
	return 0
}

func (cr *CompareResult) TotalAnomalies() int {
	return len(cr.Modified) + len(cr.Created) + len(cr.ModeChanged) + len(cr.Deleted) + len(cr.Unreadable)
}

func (cr *CompareResult) AllEvents() []models.AnomalyEvent {
	events := make([]models.AnomalyEvent, 0, cr.TotalAnomalies())
	events = append(events, cr.Modified...)
	events = append(events, cr.Created...)
	events = append(events, cr.ModeChanged...)
	events = append(events, cr.Unreadable...)
	events = append(events, cr.Deleted...)
	return events
}
