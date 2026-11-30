// Command fim-verify memeriksa ulang rantai hash ledger, dari berkas
// ekspor JSON (hasil GET /api/v1/ledger/export atau backup Telegram/webhook)
// atau langsung dari salinan database fim.db. Logika verifikasinya sama
// dengan yang dipakai server (ledger.VerifyBlocks / VerifyChain) —
// mencakup formula hash v1, v2, dan v3 — sehingga hasilnya tidak bisa
// berbeda dari verifikasi langsung di server.
//
// Pemakaian:
//
//	fim-verify [--anchor <head-hash>] <export.json>
//	fim-verify --db [--anchor <head-hash>] <fim.db>
//
// --db membuka database read-only dan juga melaporkan digest baseline
// (informasi saja: baseline yang belum diperbarui sesudah perubahan sah
// tidak membuat database rusak); daemon yang memakai berkas itu harus
// berhenti dulu. --anchor adalah head
// hash yang tersimpan di luar server (caption backup atau alert Telegram);
// bila head hash rantai berbeda, ada blok terakhir yang hilang atau
// ditambahkan sesudah jangkar itu.
//
// Kode keluar: 0 = rantai utuh (dan cocok dengan jangkar bila diberikan),
// 1 = rantai rusak, head hash berbeda dari jangkar, atau tidak ada blok, 2 = pemakaian salah atau berkas tidak bisa dibaca.
//
// Tanpa jangkar, verifier TIDAK dapat mendeteksi pemotongan ekor (tail
// truncation): menghapus blok-blok terakhir menghasilkan rantai yang lebih
// pendek tetapi tetap utuh.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/firzaaditiya/backend-fim/internal/ledger"
	"github.com/firzaaditiya/backend-fim/internal/models"
)

const (
	exitOK    = 0
	exitFail  = 1
	exitUsage = 2
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("fim-verify", flag.ContinueOnError)
	fs.SetOutput(stderr)
	anchor := fs.String("anchor", "", "head hash dari luar server (caption backup / alert Telegram)")
	useDB := fs.Bool("db", false, "argumen adalah berkas database fim.db, bukan ekspor JSON")
	fs.Usage = func() {
		fmt.Fprintln(stderr, "pemakaian: fim-verify [--anchor <head-hash>] <export.json>")
		fmt.Fprintln(stderr, "           fim-verify --db [--anchor <head-hash>] <fim.db>")
		fs.PrintDefaults()
	}
	if err := fs.Parse(args); err != nil {
		if err == flag.ErrHelp {
			return exitOK
		}
		return exitUsage
	}
	if fs.NArg() != 1 {
		fs.Usage()
		return exitUsage
	}
	path := fs.Arg(0)
	want := strings.ToLower(strings.TrimSpace(*anchor))

	var res ledger.VerifyResult
	if *useDB {
		l, err := ledger.OpenReadOnly(path)
		if err != nil {
			fmt.Fprintf(stderr, "tidak dapat membuka %s: %v (hentikan daemon yang memakainya)\n", path, err)
			return exitUsage
		}
		defer l.Close()
		res = l.VerifyChain()
		bv, err := l.VerifyBaselineDigest()
		switch {
		case err != nil:
			fmt.Fprintf(stdout, "BASELINE: tidak dapat diperiksa: %v\n", err)
		case bv.Match:
			fmt.Fprintf(stdout, "BASELINE: cocok, %d berkas (%s)\n", bv.ActualCount, bv.BlockID)
		default:
			// Informasi saja: baseline yang belum diperbarui sesudah
			// perubahan sah tidak berarti database rusak.
			fmt.Fprintf(stdout, "BASELINE: peringatan, tidak cocok: %s\n", bv.Message)
		}
	} else {
		data, err := os.ReadFile(path)
		if err != nil {
			fmt.Fprintf(stderr, "tidak dapat membaca %s: %v\n", path, err)
			return exitUsage
		}
		blocks, err := parseExport(data)
		if err != nil {
			fmt.Fprintf(stderr, "tidak dapat mem-parse %s: %v\n", path, err)
			return exitUsage
		}
		res = ledger.VerifyBlocks(blocks)
	}

	if res.TotalBlocks == 0 {
		fmt.Fprintln(stdout, "INVALID: tidak ada blok")
		return exitFail
	}
	if !res.Valid {
		fmt.Fprintf(stdout, "INVALID: %s (gagal pada %s)\n", res.Message, res.FailedBlock)
		return exitFail
	}
	fmt.Fprintf(stdout, "VALID: %d blok, head %s (%s)\n", res.TotalBlocks, res.HeadBlockID, res.HeadHash)

	if want != "" {
		if want != strings.ToLower(res.HeadHash) {
			fmt.Fprintf(stdout, "ANCHOR: BERBEDA: jangkar %s, rantai %s\n", want, res.HeadHash)
			return exitFail
		}
		fmt.Fprintln(stdout, "ANCHOR: cocok")
	}
	return exitOK
}

// parseExport menerima dua bentuk ekspor: objek {"blocks": [...]} (format
// GET /api/v1/ledger/export) dan array blok polos [...].
func parseExport(data []byte) ([]models.Block, error) {
	var exp struct {
		Blocks []models.Block `json:"blocks"`
	}
	if err := json.Unmarshal(data, &exp); err == nil && exp.Blocks != nil {
		return exp.Blocks, nil
	}
	var blocks []models.Block
	if err := json.Unmarshal(data, &blocks); err != nil {
		return nil, err
	}
	return blocks, nil
}
