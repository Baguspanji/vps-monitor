package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Klien Firebase untuk agent, hanya standard library dan REST API:
//
//   - Auth: signInWithPassword (identitytoolkit) untuk login sebagai
//     akun khusus agent, lalu refresh token (securetoken) sebelum
//     idToken kedaluwarsa. Tidak ada Admin SDK dan tidak ada server
//     sendiri; batas akses agent ditegakkan security rules RTDB
//     (lihat ../firebase/database.rules.json).
//   - RTDB: PUT/PATCH/GET/DELETE ke {FIREBASE_DATABASE_URL}/{path}.json
//     dengan ?auth={idToken}.
//
// Password, idToken, dan refreshToken tidak pernah ditulis ke log
// maupun masuk pesan error.

const (
	defaultAuthBaseURL  = "https://identitytoolkit.googleapis.com"
	defaultTokenBaseURL = "https://securetoken.googleapis.com"
	firebaseHTTPTimeout = 15 * time.Second
	// Refresh idToken bila sisa berlakunya kurang dari ini.
	tokenRefreshSlack = 5 * time.Minute
)

type firebaseClient struct {
	cfg        Config
	httpClient *http.Client

	// Base URL bisa di-override test (httptest mock); di production
	// selalu endpoint Google. DatabaseURL diambil dari config.
	authBaseURL  string
	tokenBaseURL string
	databaseURL  string

	now func() time.Time

	mu           sync.Mutex
	idToken      string
	refreshToken string
	agentUID     string
	expiry       time.Time
}

func newFirebaseClient(cfg Config) *firebaseClient {
	return &firebaseClient{
		cfg:          cfg,
		httpClient:   &http.Client{Timeout: firebaseHTTPTimeout},
		authBaseURL:  defaultAuthBaseURL,
		tokenBaseURL: defaultTokenBaseURL,
		databaseURL:  strings.TrimRight(cfg.DatabaseURL, "/"),
		now:          time.Now,
	}
}

// Path RTDB yang dipakai agent (kontrak data).
func (f *firebaseClient) nodePath() string {
	return "users/" + f.cfg.OwnerUID + "/nodes/" + f.cfg.NodeID
}
func (f *firebaseClient) metaPath() string    { return f.nodePath() + "/meta" }
func (f *firebaseClient) latestPath() string  { return f.nodePath() + "/latest" }
func (f *firebaseClient) historyPath() string { return f.nodePath() + "/history" }
func (f *firebaseClient) alertsPath() string  { return f.nodePath() + "/alerts" }
func (f *firebaseClient) devicesPath() string {
	return "users/" + f.cfg.OwnerUID + "/devices"
}
func (f *firebaseClient) commandsPath() string { return f.nodePath() + "/commands" }
func (f *firebaseClient) commandPath(commandID string) string {
	return f.commandsPath() + "/" + commandID
}
func (f *firebaseClient) testPushPath() string {
	return "users/" + f.cfg.OwnerUID + "/commands/testPush"
}

// authErrorMessage memetakan kode error Firebase Auth ke pesan
// Bahasa Indonesia yang bisa ditindaklanjuti, tanpa membocorkan
// kredensial. Kode aslinya tetap disertakan untuk debugging.
func authErrorMessage(code string) string {
	switch {
	case strings.HasPrefix(code, "EMAIL_NOT_FOUND"), strings.HasPrefix(code, "INVALID_LOGIN_CREDENTIALS"):
		return "login agent ditolak Firebase: email/password agent salah atau akun agent belum dibuat di Firebase Authentication"
	case strings.HasPrefix(code, "INVALID_PASSWORD"):
		return "login agent ditolak Firebase: AGENT_PASSWORD salah"
	case strings.HasPrefix(code, "USER_DISABLED"):
		return "login agent ditolak Firebase: akun agent dinonaktifkan di Firebase Authentication"
	case strings.HasPrefix(code, "TOO_MANY_ATTEMPTS_TRY_LATER"):
		return "login agent dibatasi Firebase karena terlalu banyak percobaan gagal; tunggu beberapa menit lalu coba lagi"
	case strings.HasPrefix(code, "API_KEY_INVALID"), strings.HasPrefix(code, "INVALID_API_KEY"):
		return "FIREBASE_API_KEY tidak valid; periksa Web API key di Firebase Console > Project settings"
	case strings.HasPrefix(code, "TOKEN_EXPIRED"), strings.HasPrefix(code, "INVALID_REFRESH_TOKEN"), strings.HasPrefix(code, "USER_NOT_FOUND"):
		return "refresh token agent sudah tidak berlaku; agent akan login ulang dengan email/password"
	default:
		if code == "" {
			return "login agent ke Firebase gagal"
		}
		return fmt.Sprintf("login agent ke Firebase gagal (kode %s)", code)
	}
}

// parseAuthError mengambil error.message dari body error Firebase.
func parseAuthError(body []byte) string {
	var parsed struct {
		Error struct {
			Message string `json:"message"`
		} `json:"error"`
	}
	_ = json.Unmarshal(body, &parsed)
	return parsed.Error.Message
}

func parseExpiresIn(raw string) time.Duration {
	secs, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil || secs <= 0 {
		return time.Hour
	}
	return time.Duration(secs) * time.Second
}

// signInLocked login email/password. Pemanggil memegang f.mu.
func (f *firebaseClient) signInLocked(ctx context.Context) error {
	payload, err := json.Marshal(map[string]any{
		"email":             f.cfg.AgentEmail,
		"password":          f.cfg.AgentPassword,
		"returnSecureToken": true,
	})
	if err != nil {
		return err
	}
	endpoint := strings.TrimRight(f.authBaseURL, "/") +
		"/v1/accounts:signInWithPassword?key=" + url.QueryEscape(f.cfg.APIKey)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := f.httpClient.Do(req)
	if err != nil {
		return fmt.Errorf("menghubungi Firebase Auth: %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s (HTTP %d)", authErrorMessage(parseAuthError(body)), resp.StatusCode)
	}
	var out struct {
		IDToken      string `json:"idToken"`
		RefreshToken string `json:"refreshToken"`
		ExpiresIn    string `json:"expiresIn"`
		LocalID      string `json:"localId"`
	}
	if err := json.Unmarshal(body, &out); err != nil || out.IDToken == "" || out.LocalID == "" {
		return fmt.Errorf("respons login Firebase Auth tidak valid")
	}
	f.idToken = out.IDToken
	f.refreshToken = out.RefreshToken
	f.agentUID = out.LocalID
	f.expiry = f.now().Add(parseExpiresIn(out.ExpiresIn))
	return nil
}

// refreshLocked menukar refresh token menjadi idToken baru.
// Pemanggil memegang f.mu.
func (f *firebaseClient) refreshLocked(ctx context.Context) error {
	form := url.Values{
		"grant_type":    {"refresh_token"},
		"refresh_token": {f.refreshToken},
	}
	endpoint := strings.TrimRight(f.tokenBaseURL, "/") +
		"/v1/token?key=" + url.QueryEscape(f.cfg.APIKey)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint,
		strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := f.httpClient.Do(req)
	if err != nil {
		return fmt.Errorf("menghubungi Firebase Auth (refresh token): %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s (HTTP %d)", authErrorMessage(parseAuthError(body)), resp.StatusCode)
	}
	var out struct {
		IDToken      string `json:"id_token"`
		RefreshToken string `json:"refresh_token"`
		ExpiresIn    string `json:"expires_in"`
		UserID       string `json:"user_id"`
	}
	if err := json.Unmarshal(body, &out); err != nil || out.IDToken == "" {
		return fmt.Errorf("respons refresh token Firebase Auth tidak valid")
	}
	f.idToken = out.IDToken
	if out.RefreshToken != "" {
		f.refreshToken = out.RefreshToken
	}
	if out.UserID != "" {
		f.agentUID = out.UserID
	}
	f.expiry = f.now().Add(parseExpiresIn(out.ExpiresIn))
	return nil
}

// ensureToken memastikan ada idToken yang masih berlaku dan
// mengembalikan uid agent. Login pertama memakai email/password;
// berikutnya refresh token sebelum kedaluwarsa. Bila refresh gagal
// (token dicabut/kedaluwarsa), login ulang dengan email/password.
// force=true memaksa refresh/login ulang (dipakai setelah RTDB 401).
func (f *firebaseClient) ensureToken(ctx context.Context, force bool) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !force && f.idToken != "" && f.now().Before(f.expiry.Add(-tokenRefreshSlack)) {
		return f.agentUID, nil
	}
	if f.refreshToken != "" {
		if err := f.refreshLocked(ctx); err == nil {
			return f.agentUID, nil
		}
		// Refresh gagal: buang token lama dan login ulang di bawah.
		f.idToken, f.refreshToken, f.expiry = "", "", time.Time{}
	}
	if err := f.signInLocked(ctx); err != nil {
		return "", err
	}
	return f.agentUID, nil
}

// rtdbError adalah error respons RTDB. Body error RTDB berbentuk
// {"error":"Permission denied"} dan tidak memuat secret.
type rtdbError struct {
	status  int
	message string
	path    string
}

func (e *rtdbError) Error() string {
	if e.status == http.StatusUnauthorized || e.status == http.StatusForbidden {
		return fmt.Sprintf("RTDB menolak akses ke %s (HTTP %d: %s); periksa security rules, pemetaan agentAccess untuk agent ini, OWNER_UID, dan NODE_ID",
			e.path, e.status, e.message)
	}
	return fmt.Sprintf("RTDB %s membalas HTTP %d: %s", e.path, e.status, e.message)
}

// escapePath meng-escape tiap segmen path RTDB untuk URL.
func escapePath(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	for i, p := range parts {
		parts[i] = url.PathEscape(p)
	}
	return strings.Join(parts, "/")
}

// doRaw menjalankan satu request RTDB dengan idToken saat ini.
// Mengembalikan status, body, dan header respons.
func (f *firebaseClient) doRaw(ctx context.Context, method, path string, query url.Values, body any, extraHeaders map[string]string) (int, []byte, http.Header, error) {
	f.mu.Lock()
	token := f.idToken
	f.mu.Unlock()
	if query == nil {
		query = url.Values{}
	}
	query.Set("auth", token)
	endpoint := f.databaseURL + "/" + escapePath(path) + ".json?" + query.Encode()

	var reader io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return 0, nil, nil, err
		}
		reader = bytes.NewReader(data)
	}
	req, err := http.NewRequestWithContext(ctx, method, endpoint, reader)
	if err != nil {
		return 0, nil, nil, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	for k, v := range extraHeaders {
		req.Header.Set(k, v)
	}
	resp, err := f.httpClient.Do(req)
	if err != nil {
		return 0, nil, nil, fmt.Errorf("menghubungi RTDB %s: %w", path, err)
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	return resp.StatusCode, data, resp.Header, nil
}

// do menjalankan request RTDB: pastikan token berlaku dulu, dan bila
// RTDB membalas 401 (token kedaluwarsa/dicabut di tengah jalan),
// refresh/login ulang lalu ulangi tepat satu kali.
func (f *firebaseClient) do(ctx context.Context, method, path string, query url.Values, body any, extraHeaders map[string]string) (int, []byte, http.Header, error) {
	if _, err := f.ensureToken(ctx, false); err != nil {
		return 0, nil, nil, err
	}
	status, data, header, err := f.doRaw(ctx, method, path, query, body, extraHeaders)
	if err != nil {
		return 0, nil, nil, err
	}
	if status == http.StatusUnauthorized {
		if _, err := f.ensureToken(ctx, true); err != nil {
			return 0, nil, nil, err
		}
		status, data, header, err = f.doRaw(ctx, method, path, query, body, extraHeaders)
		if err != nil {
			return 0, nil, nil, err
		}
	}
	if status < 200 || status >= 300 {
		message := strings.TrimSpace(string(data))
		var parsed struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &parsed) == nil && parsed.Error != "" {
			message = parsed.Error
		}
		if len(message) > 200 {
			message = message[:200]
		}
		return status, data, header, &rtdbError{status: status, message: message, path: path}
	}
	return status, data, header, nil
}

// get membaca path RTDB ke out. Mengembalikan found=false bila data
// di path itu null (belum ada), tanpa error.
func (f *firebaseClient) get(ctx context.Context, path string, query url.Values, out any) (bool, error) {
	_, data, _, err := f.do(ctx, http.MethodGet, path, query, nil, nil)
	if err != nil {
		return false, err
	}
	if len(data) == 0 || string(data) == "null" {
		return false, nil
	}
	if out != nil {
		if err := json.Unmarshal(data, out); err != nil {
			return false, fmt.Errorf("respons RTDB %s tidak valid: %w", path, err)
		}
	}
	return true, nil
}

// getWithETag membaca path beserta ETag-nya, untuk klaim perintah
// testPush secara atomik (DELETE bersyarat if-match).
func (f *firebaseClient) getWithETag(ctx context.Context, path string, out any) (found bool, etag string, err error) {
	_, data, header, err := f.do(ctx, http.MethodGet, path, nil, nil,
		map[string]string{"X-Firebase-ETag": "true"})
	if err != nil {
		return false, "", err
	}
	etag = header.Get("ETag")
	if len(data) == 0 || string(data) == "null" {
		return false, etag, nil
	}
	if out != nil {
		if err := json.Unmarshal(data, out); err != nil {
			return false, etag, fmt.Errorf("respons RTDB %s tidak valid: %w", path, err)
		}
	}
	return true, etag, nil
}

func (f *firebaseClient) put(ctx context.Context, path string, body any) error {
	_, _, _, err := f.do(ctx, http.MethodPut, path, nil, body, nil)
	return err
}

func (f *firebaseClient) patch(ctx context.Context, path string, body any) error {
	_, _, _, err := f.do(ctx, http.MethodPatch, path, nil, body, nil)
	return err
}

func (f *firebaseClient) delete(ctx context.Context, path string) error {
	_, _, _, err := f.do(ctx, http.MethodDelete, path, nil, nil, nil)
	return err
}

// deleteIfMatch menghapus path hanya bila ETag-nya masih sama.
// claimed=false (tanpa error) berarti data sudah berubah/dihapus
// pihak lain, mis. agent node lain sudah mengklaim perintah yang sama.
func (f *firebaseClient) deleteIfMatch(ctx context.Context, path, etag string) (bool, error) {
	if etag == "" {
		// Server tidak memberi ETag: klaim dengan DELETE biasa.
		return true, f.delete(ctx, path)
	}
	_, _, _, err := f.do(ctx, http.MethodDelete, path, nil, nil,
		map[string]string{"if-match": etag})
	if err != nil {
		if rerr, ok := err.(*rtdbError); ok && rerr.status == http.StatusPreconditionFailed {
			return false, nil
		}
		return false, err
	}
	return true, nil
}
