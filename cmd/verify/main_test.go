package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/firzaaditiya/backend-fim/internal/ledger"
	"github.com/firzaaditiya/backend-fim/internal/models"
)

// buildLedger membuat database berisi tiga blok dan mengembalikan path-nya
// beserta head hash. Database ditutup agar bisa dibuka read-only.
func buildLedger(t *testing.T) (string, string) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "fim.db")
	l, err := ledger.New(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"/www/a.php", "/www/b.php", "/www/c.php"} {
		if _, err := l.AppendBlock(models.AnomalyEvent{FilePath: p, Action: models.ActionCreated, NewHash: "h"}); err != nil {
			t.Fatal(err)
		}
	}
	head := l.VerifyChain().HeadHash
	if err := l.Close(); err != nil {
		t.Fatal(err)
	}
	return path, head
}

// writeExport menulis ekspor JSON dari database; edit dipanggil pada blok
// sebelum ditulis (nil = tanpa perubahan).
func writeExport(t *testing.T, dbPath string, edit func([]models.Block)) string {
	t.Helper()
	l, err := ledger.OpenReadOnly(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	exp, err := l.ExportAll(false)
	if err != nil {
		t.Fatal(err)
	}
	if edit != nil {
		edit(exp.Blocks)
	}
	data, err := json.Marshal(exp)
	if err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(t.TempDir(), "export.json")
	if err := os.WriteFile(out, data, 0o600); err != nil {
		t.Fatal(err)
	}
	return out
}

func runVerify(args ...string) (int, string) {
	var out, errOut bytes.Buffer
	code := run(args, &out, &errOut)
	return code, out.String() + errOut.String()
}

func TestVerifyExport(t *testing.T) {
	dbPath, head := buildLedger(t)
	good := writeExport(t, dbPath, nil)
	tampered := writeExport(t, dbPath, func(b []models.Block) { b[1].FilePath = "/www/readme.txt" })

	cases := []struct {
		name string
		args []string
		want int
		text string
	}{
		{"intact", []string{good}, exitOK, "VALID: 3 blok"},
		{"tampered", []string{tampered}, exitFail, "INVALID"},
		{"anchor match", []string{"--anchor", strings.ToUpper(head), good}, exitOK, "ANCHOR: cocok"},
		{"anchor mismatch", []string{"--anchor", strings.Repeat("0", 64), good}, exitFail, "ANCHOR: BERBEDA"},
		{"database", []string{"--db", dbPath}, exitOK, "VALID: 3 blok"},
		{"database anchor", []string{"--db", "--anchor", head, dbPath}, exitOK, "ANCHOR: cocok"},
		{"database without baseline warns only", []string{"--db", dbPath}, exitOK, "BASELINE: peringatan"},
		{"no argument", nil, exitUsage, "pemakaian"},
		{"missing file", []string{filepath.Join(t.TempDir(), "none.json")}, exitUsage, "tidak dapat membaca"},
		{"missing database", []string{"--db", filepath.Join(t.TempDir(), "none.db")}, exitUsage, "tidak dapat membuka"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			code, out := runVerify(tc.args...)
			if code != tc.want || !strings.Contains(out, tc.text) {
				t.Fatalf("exit %d, want %d; output %q does not contain %q", code, tc.want, out, tc.text)
			}
		})
	}
}

func TestVerifyEmptyExport(t *testing.T) {
	path := filepath.Join(t.TempDir(), "empty.json")
	if err := os.WriteFile(path, []byte(`{"blocks": []}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if code, out := runVerify(path); code != exitFail || !strings.Contains(out, "tidak ada blok") {
		t.Fatalf("exit %d, output %q", code, out)
	}
}
