package middleware

import (
	"encoding/json"
	"log"
	"net/http"
	"runtime/debug"
)

// SecurityHeaders menambahkan header pertahanan dasar ke setiap respons API.
// HSTS dikirim bila koneksi memang TLS: langsung (r.TLS != nil) atau lewat
// proxy tepercaya yang melaporkan X-Forwarded-Proto: https. Di produksi,
// TLS diakhiri Cloudflare Tunnel lalu diteruskan ke Nginx lewat HTTP, jadi
// r.TLS tidak pernah terisi; sinyalnya adalah header X-Forwarded-Proto
// yang ditulis edge Cloudflare. Header itu hanya dipercaya bila
// FIM_TRUST_PROXY=1 (tanpa itu, siapa pun bisa memalsukannya). Nginx tidak
// menimpa header ini, jadi nilai edge diteruskan apa adanya ke backend.
func SecurityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
		h.Set("Cross-Origin-Opener-Policy", "same-origin")
		h.Set("Cross-Origin-Resource-Policy", "same-origin")
		h.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'; base-uri 'none'")
		if r.TLS != nil || (trustProxy && r.Header.Get("X-Forwarded-Proto") == "https") {
			h.Set("Strict-Transport-Security", "max-age=31536000; includeSubDomains")
		}
		next.ServeHTTP(w, r)
	})
}

// Recover mengubah panic pada handler menjadi respons 500 JSON yang rapi
// (bukan koneksi yang diputus tanpa keterangan) dan mencatat stack trace.
func Recover(logger *log.Logger, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				if logger != nil {
					logger.Printf("[PANIC] %s %s: %v\n%s", r.Method, r.URL.Path, rec, debug.Stack())
				}
				WriteError(w, http.StatusInternalServerError, "internal server error")
			}
		}()
		next.ServeHTTP(w, r)
	})
}

// Kode error stabil yang dikirim di field "code". Pesan "error" ditujukan
// untuk log dan diagnostik (bahasa Inggris); klien memakai "code" untuk
// menampilkan pesan dalam bahasanya sendiri.
const (
	CodeBadRequest       = "bad_request"
	CodeUnauthorized     = "unauthorized"
	CodeForbidden        = "forbidden"
	CodeNotFound         = "not_found"
	CodeMethodNotAllowed = "method_not_allowed"
	CodeConflict         = "conflict"
	CodeRateLimited      = "rate_limited"
	CodeInternal         = "internal"
	CodeUnavailable      = "unavailable"
	CodeUpstream         = "upstream_failed"
)

// DefaultCode memetakan status HTTP ke kode error generik.
func DefaultCode(status int) string {
	switch status {
	case http.StatusBadRequest:
		return CodeBadRequest
	case http.StatusUnauthorized:
		return CodeUnauthorized
	case http.StatusForbidden:
		return CodeForbidden
	case http.StatusNotFound:
		return CodeNotFound
	case http.StatusMethodNotAllowed:
		return CodeMethodNotAllowed
	case http.StatusConflict:
		return CodeConflict
	case http.StatusTooManyRequests:
		return CodeRateLimited
	case http.StatusServiceUnavailable:
		return CodeUnavailable
	case http.StatusBadGateway:
		return CodeUpstream
	default:
		return CodeInternal
	}
}

// ErrorBody adalah bentuk seluruh respons error API.
type ErrorBody struct {
	Error string `json:"error"`
	Code  string `json:"code"`
}

// WriteError menulis respons error JSON dengan kode generik sesuai status.
// http.Error tidak dipakai karena selalu mengirim text/plain.
func WriteError(w http.ResponseWriter, status int, msg string) {
	WriteErrorCode(w, status, DefaultCode(status), msg)
}

// WriteErrorCode menulis respons error JSON dengan kode spesifik.
func WriteErrorCode(w http.ResponseWriter, status int, code, msg string) {
	WriteErrorBody(w, status, ErrorBody{Error: msg, Code: code})
}

// WriteErrorBody menulis body error apa adanya; dipakai bila respons
// membawa field tambahan di samping ErrorBody.
func WriteErrorBody(w http.ResponseWriter, status int, body interface{}) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
