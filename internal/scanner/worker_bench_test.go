package scanner

import (
	"fmt"
	"testing"

	"github.com/firzaaditiya/backend-fim/internal/models"
)

// BenchmarkCompareWithBaseline mengukur satu siklus perbandingan pada
// ukuran situs WordPress tipikal (5.000 berkas, 1% berubah).
func BenchmarkCompareWithBaseline(b *testing.B) {
	const n = 5000
	baseline := make(map[string]models.FileRecord, n)
	results := make([]models.ScanResult, 0, n)
	for i := 0; i < n; i++ {
		p := fmt.Sprintf("/var/www/html/wp-content/plugins/p%04d.php", i)
		baseline[p] = models.FileRecord{Path: p, Hash: "h", Mode: 0o644}
		hash := "h"
		if i%100 == 0 {
			hash = "changed"
		}
		results = append(results, models.ScanResult{Path: p, Hash: hash, Mode: 0o644})
	}
	b.ReportAllocs()
	for b.Loop() {
		CompareWithBaseline(results, baseline, nil)
	}
}
