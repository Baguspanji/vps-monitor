package main

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

// mockFirebase meniru Firebase Auth REST, RTDB REST, FCM HTTP v1,
// dan webhook dalam satu httptest server. Data RTDB disimpan sebagai
// map path -> JSON mentah agar test bisa seed dan memeriksa hasil.
type mockFirebase struct {
	server *httptest.Server

	mu       sync.Mutex
	data     map[string]json.RawMessage
	versions map[string]int
	requests []mockRequest

	signIns       int
	refreshes     int
	failSignIn    bool
	failNext401   bool
	oauthHits     int
	fcmSends      []map[string]any
	unregistered  map[string]bool
	webhookBodies []map[string]any
}

type mockRequest struct {
	Method string
	Path   string
	Query  url.Values
	Body   string
}

func newMockFirebase(t *testing.T) *mockFirebase {
	t.Helper()
	m := &mockFirebase{
		data:         map[string]json.RawMessage{},
		versions:     map[string]int{},
		unregistered: map[string]bool{},
	}
	m.server = httptest.NewServer(http.HandlerFunc(m.handle))
	t.Cleanup(m.server.Close)
	return m
}

func (m *mockFirebase) handle(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	m.mu.Lock()
	defer m.mu.Unlock()
	m.requests = append(m.requests, mockRequest{r.Method, r.URL.Path, r.URL.Query(), string(body)})
	w.Header().Set("Content-Type", "application/json")

	switch {
	case r.URL.Path == "/v1/accounts:signInWithPassword":
		m.signIns++
		if m.failSignIn {
			w.WriteHeader(http.StatusBadRequest)
			fmt.Fprint(w, `{"error":{"code":400,"message":"INVALID_LOGIN_CREDENTIALS"}}`)
			return
		}
		fmt.Fprint(w, `{"idToken":"id-token-1","refreshToken":"refresh-1","expiresIn":"3600","localId":"agent-uid-1"}`)
	case r.URL.Path == "/v1/token":
		m.refreshes++
		fmt.Fprint(w, `{"id_token":"id-token-2","refresh_token":"refresh-2","expires_in":"3600","user_id":"agent-uid-1"}`)
	case r.URL.Path == "/oauth-token":
		m.oauthHits++
		fmt.Fprint(w, `{"access_token":"mock-access-token","expires_in":3600,"token_type":"Bearer"}`)
	case strings.HasPrefix(r.URL.Path, "/v1/projects/"):
		var payload map[string]any
		_ = json.Unmarshal(body, &payload)
		m.fcmSends = append(m.fcmSends, payload)
		token := ""
		if msg, ok := payload["message"].(map[string]any); ok {
			token, _ = msg["token"].(string)
		}
		if m.unregistered[token] {
			w.WriteHeader(http.StatusNotFound)
			fmt.Fprint(w, `{"error":{"code":404,"message":"Requested entity was not found.","status":"NOT_FOUND","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}`)
			return
		}
		fmt.Fprint(w, `{"name":"projects/proyek-test/messages/1"}`)
	case r.URL.Path == "/webhook":
		var payload map[string]any
		_ = json.Unmarshal(body, &payload)
		m.webhookBodies = append(m.webhookBodies, payload)
		fmt.Fprint(w, `{}`)
	default:
		m.handleRTDB(w, r, body)
	}
}

func (m *mockFirebase) etag(path string) string {
	return fmt.Sprintf(`"v%d"`, m.versions[path])
}

func (m *mockFirebase) handleRTDB(w http.ResponseWriter, r *http.Request, body []byte) {
	if m.failNext401 {
		m.failNext401 = false
		w.WriteHeader(http.StatusUnauthorized)
		fmt.Fprint(w, `{"error":"Auth token is expired"}`)
		return
	}
	if !strings.HasPrefix(r.URL.Query().Get("auth"), "id-token") {
		w.WriteHeader(http.StatusUnauthorized)
		fmt.Fprint(w, `{"error":"Permission denied"}`)
		return
	}
	path := strings.TrimSuffix(strings.Trim(r.URL.Path, "/"), ".json")
	switch r.Method {
	case http.MethodGet:
		if r.Header.Get("X-Firebase-ETag") == "true" {
			w.Header().Set("ETag", m.etag(path))
		}
		if r.URL.Query().Get("shallow") == "true" {
			keys := map[string]bool{}
			for key := range m.data {
				if strings.HasPrefix(key, path+"/") {
					seg := strings.SplitN(strings.TrimPrefix(key, path+"/"), "/", 2)[0]
					keys[seg] = true
				}
			}
			if len(keys) == 0 {
				fmt.Fprint(w, "null")
				return
			}
			_ = json.NewEncoder(w).Encode(keys)
			return
		}
		if raw, ok := m.data[path]; ok {
			_, _ = w.Write(raw)
			return
		}
		children := map[string]json.RawMessage{}
		for key, raw := range m.data {
			if strings.HasPrefix(key, path+"/") {
				rest := strings.TrimPrefix(key, path+"/")
				if !strings.Contains(rest, "/") {
					children[rest] = raw
				}
			}
		}
		if len(children) == 0 {
			fmt.Fprint(w, "null")
			return
		}
		_ = json.NewEncoder(w).Encode(children)
	case http.MethodPut:
		m.deleteSubtree(path)
		m.data[path] = json.RawMessage(body)
		m.versions[path]++
		_, _ = w.Write(body)
	case http.MethodPatch:
		var updates map[string]json.RawMessage
		_ = json.Unmarshal(body, &updates)
		for key, raw := range updates {
			target := path + "/" + key
			if string(raw) == "null" {
				m.deleteSubtree(target)
				continue
			}
			if strings.Contains(key, "/") {
				m.data[target] = raw
				m.versions[target]++
				continue
			}
			// Merge dangkal ke objek yang ada (mis. PATCH meta).
			obj := map[string]json.RawMessage{}
			if existing, ok := m.data[path]; ok {
				_ = json.Unmarshal(existing, &obj)
			}
			obj[key] = raw
			merged, _ := json.Marshal(obj)
			m.data[path] = merged
			m.versions[path]++
		}
		_, _ = w.Write(body)
	case http.MethodDelete:
		if match := r.Header.Get("if-match"); match != "" && match != m.etag(path) {
			w.WriteHeader(http.StatusPreconditionFailed)
			fmt.Fprint(w, `{"error":"ETag does not match"}`)
			return
		}
		m.deleteSubtree(path)
		m.versions[path]++
		fmt.Fprint(w, "null")
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func (m *mockFirebase) deleteSubtree(path string) {
	for key := range m.data {
		if key == path || strings.HasPrefix(key, path+"/") {
			delete(m.data, key)
		}
	}
}

func (m *mockFirebase) seed(path string, value any) {
	data, _ := json.Marshal(value)
	m.mu.Lock()
	defer m.mu.Unlock()
	m.data[path] = data
	m.versions[path]++
}

func (m *mockFirebase) stored(path string, out any) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	raw, ok := m.data[path]
	if !ok {
		return false
	}
	if out != nil {
		_ = json.Unmarshal(raw, out)
	}
	return true
}

func (m *mockFirebase) countRequests(method, path string) int {
	m.mu.Lock()
	defer m.mu.Unlock()
	n := 0
	for _, req := range m.requests {
		if req.Method == method && req.Path == path {
			n++
		}
	}
	return n
}

func (m *mockFirebase) requestsFor(method, path string) []mockRequest {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []mockRequest
	for _, req := range m.requests {
		if req.Method == method && req.Path == path {
			out = append(out, req)
		}
	}
	return out
}

func (m *mockFirebase) fcmSendCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.fcmSends)
}

func (m *mockFirebase) fcmTitles() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	var titles []string
	for _, send := range m.fcmSends {
		if msg, ok := send["message"].(map[string]any); ok {
			if notif, ok := msg["notification"].(map[string]any); ok {
				title, _ := notif["title"].(string)
				titles = append(titles, title)
			}
		}
	}
	sort.Strings(titles)
	return titles
}

// harness merangkai runner dengan mock Firebase/FCM dan jam/sampel
// yang bisa dikendalikan test.
type harness struct {
	mock   *mockFirebase
	cfg    Config
	fb     *firebaseClient
	runner *runner
	sample Sample
	clock  time.Time
}

func newHarness(t *testing.T, withFCM bool) *harness {
	t.Helper()
	mock := newMockFirebase(t)
	cfg := configFromMap(validEnv())
	cfg.DatabaseURL = mock.server.URL
	if err := cfg.validate(true); err != nil {
		t.Fatal(err)
	}
	fb := newFirebaseClient(cfg)
	fb.authBaseURL = mock.server.URL
	fb.tokenBaseURL = mock.server.URL
	fb.databaseURL = mock.server.URL

	h := &harness{
		mock:  mock,
		cfg:   cfg,
		fb:    fb,
		clock: time.UnixMilli(1_700_000_000_000),
		sample: Sample{
			Hostname: "vps-1", OS: "Ubuntu 24.04 LTS", Kernel: "6.8.0",
			CPUPercent: 20, MemUsedBytes: 4 << 30, MemTotalBytes: 8 << 30,
			MemPercent: 50, DiskUsedBytes: 40 << 30, DiskTotalBytes: 80 << 30,
			DiskPercent: 50, Load1: 0.5, Load5: 0.4, Load15: 0.3,
			UptimeSeconds: 86400, NetRxBps: 1000, NetTxBps: 500,
			DockerAvailable: true,
			Containers: []Container{{
				ID: "a1b2c3d4e5f6", Name: "app", Image: "app:latest",
				State: "running", Status: "Up 3 days", Health: "healthy",
			}},
		},
	}
	var fcm *fcmClient
	if withFCM {
		key, err := rsa.GenerateKey(rand.Reader, 2048)
		if err != nil {
			t.Fatal(err)
		}
		fcm = &fcmClient{
			projectID:   "proyek-test",
			clientEmail: "firebase-adminsdk@proyek-test.iam.gserviceaccount.com",
			privateKey:  key,
			httpClient:  &http.Client{Timeout: 5 * time.Second},
			tokenURL:    mock.server.URL + "/oauth-token",
			fcmBaseURL:  mock.server.URL,
			now:         time.Now,
		}
	}
	h.runner = newRunner(cfg, fb, fcm, func(ctx context.Context) Sample {
		return h.sample
	})
	h.runner.now = func() time.Time { return h.clock }
	fb.now = func() time.Time { return h.clock }
	return h
}

func (h *harness) cycle() {
	h.runner.cycle(context.Background())
}

func (h *harness) seedDevices() {
	h.mock.seed("users/owner-uid-1/devices/hash-1", deviceRecord{
		Token: "token-hp-1", Platform: "android", UpdatedAt: h.clock.UnixMilli(),
	})
	h.mock.seed("users/owner-uid-1/devices/hash-2", deviceRecord{
		Token: "token-hp-2", Platform: "ios", UpdatedAt: h.clock.UnixMilli(),
	})
}

func TestAuthSignInDanRefresh(t *testing.T) {
	h := newHarness(t, false)
	ctx := context.Background()
	uid, err := h.fb.ensureToken(ctx, false)
	if err != nil || uid != "agent-uid-1" {
		t.Fatalf("sign-in uid=%q err=%v", uid, err)
	}
	reqs := h.mock.requestsFor(http.MethodPost, "/v1/accounts:signInWithPassword")
	if len(reqs) != 1 {
		t.Fatalf("sign-in dipanggil %d kali", len(reqs))
	}
	if reqs[0].Query.Get("key") != "api-key-test" {
		t.Fatalf("query key sign-in = %q", reqs[0].Query.Get("key"))
	}
	var body map[string]any
	_ = json.Unmarshal([]byte(reqs[0].Body), &body)
	if body["email"] != h.cfg.AgentEmail || body["returnSecureToken"] != true {
		t.Fatalf("body sign-in tidak sesuai: %v", body)
	}
	// Token masih berlaku: tidak login/refresh lagi.
	if _, err := h.fb.ensureToken(ctx, false); err != nil {
		t.Fatal(err)
	}
	if h.mock.signIns != 1 || h.mock.refreshes != 0 {
		t.Fatalf("signIns=%d refreshes=%d", h.mock.signIns, h.mock.refreshes)
	}
	// Mendekati kedaluwarsa: refresh, bukan sign-in ulang.
	h.fb.expiry = h.clock.Add(time.Minute)
	if _, err := h.fb.ensureToken(ctx, false); err != nil {
		t.Fatal(err)
	}
	if h.mock.signIns != 1 || h.mock.refreshes != 1 {
		t.Fatalf("setelah expiry signIns=%d refreshes=%d", h.mock.signIns, h.mock.refreshes)
	}
	if h.fb.idToken != "id-token-2" {
		t.Fatalf("idToken setelah refresh = %q", h.fb.idToken)
	}
	refreshReqs := h.mock.requestsFor(http.MethodPost, "/v1/token")
	form, _ := url.ParseQuery(refreshReqs[0].Body)
	if form.Get("grant_type") != "refresh_token" || form.Get("refresh_token") != "refresh-1" {
		t.Fatalf("form refresh tidak sesuai: %v", form)
	}
}

func TestAuthGagalPesanIndonesia(t *testing.T) {
	h := newHarness(t, false)
	h.mock.failSignIn = true
	_, err := h.fb.ensureToken(context.Background(), false)
	if err == nil || !strings.Contains(err.Error(), "email/password agent salah") {
		t.Fatalf("error login harus Bahasa Indonesia dan jelas: %v", err)
	}
	if strings.Contains(err.Error(), h.cfg.AgentPassword) {
		t.Fatalf("error membocorkan password: %v", err)
	}
	// Siklus dengan login gagal tidak menulis apa pun dan tidak panic.
	h.cycle()
	if n := h.mock.countRequests(http.MethodPut, "/users/owner-uid-1/nodes/vps-1/latest.json"); n != 0 {
		t.Fatalf("latest tetap ditulis walau login gagal (%d kali)", n)
	}
}

func TestRTDB401RetrySekaliSetelahRefresh(t *testing.T) {
	h := newHarness(t, false)
	ctx := context.Background()
	if _, err := h.fb.ensureToken(ctx, false); err != nil {
		t.Fatal(err)
	}
	h.mock.failNext401 = true
	if err := h.fb.put(ctx, h.fb.latestPath(), map[string]any{"ts": 1}); err != nil {
		t.Fatalf("PUT setelah 401 harus berhasil lewat retry: %v", err)
	}
	if h.mock.refreshes != 1 {
		t.Fatalf("refresh setelah 401 = %d kali, mau 1", h.mock.refreshes)
	}
	puts := h.mock.requestsFor(http.MethodPut, "/users/owner-uid-1/nodes/vps-1/latest.json")
	if len(puts) != 2 {
		t.Fatalf("PUT dicoba %d kali, mau 2 (awal + 1 retry)", len(puts))
	}
	if puts[1].Query.Get("auth") != "id-token-2" {
		t.Fatalf("retry harus memakai token baru, auth=%q", puts[1].Query.Get("auth"))
	}
}

func TestSiklusMenulisMetaLatestHistory(t *testing.T) {
	h := newHarness(t, true)
	h.cycle()

	var meta nodeMeta
	if !h.mock.stored("users/owner-uid-1/nodes/vps-1/meta", &meta) {
		t.Fatal("meta tidak tertulis")
	}
	if meta.Name != "VPS Utama" || meta.AgentUID != "agent-uid-1" ||
		meta.CreatedAt != h.clock.UnixMilli() {
		t.Fatalf("meta tidak sesuai kontrak: %+v", meta)
	}

	puts := h.mock.requestsFor(http.MethodPut, "/users/owner-uid-1/nodes/vps-1/latest.json")
	if len(puts) != 1 {
		t.Fatalf("PUT latest %d kali", len(puts))
	}
	var latest map[string]any
	_ = json.Unmarshal([]byte(puts[0].Body), &latest)
	ts, _ := latest["ts"].(map[string]any)
	if ts[".sv"] != "timestamp" {
		t.Fatalf("ts latest harus server timestamp, dapat: %v", latest["ts"])
	}
	if latest["hostname"] != "vps-1" || latest["docker_available"] != true {
		t.Fatalf("isi latest tidak sesuai: %v", latest)
	}
	containers, _ := latest["containers"].([]any)
	if len(containers) != 1 {
		t.Fatalf("containers latest = %v", latest["containers"])
	}

	historyKey := fmt.Sprintf("users/owner-uid-1/nodes/vps-1/history/%d", h.clock.UnixMilli())
	var point historyPoint
	if !h.mock.stored(historyKey, &point) {
		t.Fatalf("history %s tidak tertulis", historyKey)
	}
	if point.CPUPercent != 20 || point.NetRxBps != 1000 {
		t.Fatalf("isi history tidak sesuai: %+v", point)
	}

	// Siklus kedua 30 detik kemudian: latest ditimpa, history belum
	// (interval 300 detik), meta tidak dibaca/ditulis ulang.
	h.clock = h.clock.Add(30 * time.Second)
	h.cycle()
	if n := h.mock.countRequests(http.MethodPut, "/users/owner-uid-1/nodes/vps-1/latest.json"); n != 2 {
		t.Fatalf("PUT latest setelah 2 siklus = %d", n)
	}
	historyPuts := 0
	for _, req := range h.mock.requests {
		if req.Method == http.MethodPut && strings.Contains(req.Path, "/history/") {
			historyPuts++
		}
	}
	if historyPuts != 1 {
		t.Fatalf("PUT history = %d, mau 1 (belum waktunya lagi)", historyPuts)
	}
	if n := h.mock.countRequests(http.MethodGet, "/users/owner-uid-1/nodes/vps-1/meta.json"); n != 1 {
		t.Fatalf("GET meta = %d, mau 1", n)
	}
}

func TestMetaCreatedAtDipertahankan(t *testing.T) {
	h := newHarness(t, false)
	h.mock.seed("users/owner-uid-1/nodes/vps-1/meta", nodeMeta{
		Name: "Nama Lama", AgentUID: "agent-uid-1", CreatedAt: 111,
	})
	h.cycle()
	var meta nodeMeta
	if !h.mock.stored("users/owner-uid-1/nodes/vps-1/meta", &meta) {
		t.Fatal("meta hilang")
	}
	if meta.CreatedAt != 111 || meta.Name != "VPS Utama" {
		t.Fatalf("created_at harus dipertahankan dan nama diperbarui: %+v", meta)
	}
	if n := h.mock.countRequests(http.MethodPatch, "/users/owner-uid-1/nodes/vps-1/meta.json"); n != 1 {
		t.Fatalf("PATCH meta = %d, mau 1", n)
	}
}

func TestAlertTransisiPushSekaliDanAckDipertahankan(t *testing.T) {
	h := newHarness(t, true)
	h.cfg.AlertWebhookURL = h.mock.server.URL + "/webhook"
	h.runner.cfg = h.cfg
	h.seedDevices()

	h.sample.DiskPercent = 95
	h.cycle()
	var rec alertRecord
	if !h.mock.stored("users/owner-uid-1/nodes/vps-1/alerts/disk", &rec) {
		t.Fatal("alert disk tidak tertulis")
	}
	if !rec.Active || rec.Kind != "disk" || rec.Since != h.clock.UnixMilli() ||
		rec.ResolvedAt != 0 || rec.AckedAt != 0 ||
		!strings.HasPrefix(rec.Title, "Disk hampir penuh") {
		t.Fatalf("record alert disk tidak sesuai: %+v", rec)
	}
	if got := h.mock.fcmSendCount(); got != 2 {
		t.Fatalf("push alert terkirim %d, mau 2 (satu per device)", got)
	}
	if len(h.mock.webhookBodies) != 1 ||
		h.mock.webhookBodies[0]["event"] != "alert_started" {
		t.Fatalf("webhook alert_started tidak sesuai: %v", h.mock.webhookBodies)
	}

	// Siklus berikutnya kondisi sama: tidak ada push/tulis ulang.
	h.clock = h.clock.Add(30 * time.Second)
	h.cycle()
	if got := h.mock.fcmSendCount(); got != 2 {
		t.Fatalf("push terkirim ulang saat alert masih aktif: total %d", got)
	}
	if n := h.mock.countRequests(http.MethodPut, "/users/owner-uid-1/nodes/vps-1/alerts/disk.json"); n != 1 {
		t.Fatalf("alert ditulis ulang %d kali", n)
	}

	// Mobile meng-ack alert, lalu disk pulih: acked_at dan since
	// harus dipertahankan pada record pulih.
	rec.AckedAt = h.clock.UnixMilli()
	h.mock.seed("users/owner-uid-1/nodes/vps-1/alerts/disk", rec)
	h.clock = h.clock.Add(31 * time.Minute) // lewati cooldown webhook
	h.sample.DiskPercent = 40
	h.cycle()
	var resolved alertRecord
	if !h.mock.stored("users/owner-uid-1/nodes/vps-1/alerts/disk", &resolved) {
		t.Fatal("record alert pulih hilang")
	}
	if resolved.Active || resolved.ResolvedAt != h.clock.UnixMilli() ||
		resolved.AckedAt != rec.AckedAt || resolved.Since != rec.Since ||
		!strings.HasPrefix(resolved.Title, "Disk kembali normal") {
		t.Fatalf("record pulih tidak sesuai: %+v (sebelumnya %+v)", resolved, rec)
	}
	if got := h.mock.fcmSendCount(); got != 4 {
		t.Fatalf("push pulih terkirim total %d, mau 4", got)
	}
	if len(h.mock.webhookBodies) != 2 ||
		h.mock.webhookBodies[1]["event"] != "alert_resolved" {
		t.Fatalf("webhook alert_resolved tidak sesuai: %v", h.mock.webhookBodies)
	}
}

func TestStartupAlertAktifTidakPushUlang(t *testing.T) {
	h := newHarness(t, true)
	h.seedDevices()
	since := h.clock.Add(-time.Hour).UnixMilli()
	h.mock.seed("users/owner-uid-1/nodes/vps-1/alerts/disk", alertRecord{
		Kind: "disk", Title: "Disk hampir penuh: VPS Utama",
		Message: "Disk VPS Utama terpakai 95.0% (ambang 85%)",
		Active:  true, Since: since, AckedAt: since + 1000,
	})
	h.sample.DiskPercent = 96
	h.cycle()
	if got := h.mock.fcmSendCount(); got != 0 {
		t.Fatalf("alert lama dari RTDB memicu %d push ulang", got)
	}
	if n := h.mock.countRequests(http.MethodPut, "/users/owner-uid-1/nodes/vps-1/alerts/disk.json"); n != 0 {
		t.Fatalf("alert lama ditulis ulang %d kali", n)
	}
	// Lalu pulih: tepat satu transisi + push, ack dipertahankan.
	h.clock = h.clock.Add(30 * time.Second)
	h.sample.DiskPercent = 30
	h.cycle()
	var rec alertRecord
	_ = h.mock.stored("users/owner-uid-1/nodes/vps-1/alerts/disk", &rec)
	if rec.Active || rec.Since != since || rec.AckedAt != since+1000 {
		t.Fatalf("record pulih dari seed tidak sesuai: %+v", rec)
	}
	if got := h.mock.fcmSendCount(); got != 2 {
		t.Fatalf("push pulih = %d, mau 2", got)
	}
}

func TestTokenUnregisteredMenghapusDevice(t *testing.T) {
	h := newHarness(t, true)
	h.seedDevices()
	h.mock.unregistered["token-hp-2"] = true
	h.sample.DiskPercent = 95
	h.cycle()
	if got := h.mock.fcmSendCount(); got != 2 {
		t.Fatalf("push dicoba %d kali, mau 2", got)
	}
	if h.mock.stored("users/owner-uid-1/devices/hash-2", nil) {
		t.Fatal("device UNREGISTERED harus dihapus dari RTDB")
	}
	if !h.mock.stored("users/owner-uid-1/devices/hash-1", nil) {
		t.Fatal("device sehat ikut terhapus")
	}
	if n := h.mock.countRequests(http.MethodDelete, "/users/owner-uid-1/devices/hash-2.json"); n != 1 {
		t.Fatalf("DELETE device mati = %d kali", n)
	}
}

func TestTestPushDiklaimDihapusLaluPush(t *testing.T) {
	h := newHarness(t, true)
	h.seedDevices()
	h.mock.seed("users/owner-uid-1/commands/testPush", testPushCommand{
		RequestedAt: h.clock.UnixMilli(), RequestedBy: "owner-uid-1",
	})
	h.cycle()
	if h.mock.stored("users/owner-uid-1/commands/testPush", nil) {
		t.Fatal("perintah testPush harus dihapus (diklaim) sebelum push")
	}
	if got := h.mock.fcmSendCount(); got != 2 {
		t.Fatalf("push uji terkirim %d, mau 2", got)
	}
	for _, title := range h.mock.fcmTitles() {
		if title != "Notifikasi uji VPS Monitor" {
			t.Fatalf("judul push uji = %q", title)
		}
	}
	// Siklus berikutnya tidak ada perintah: tidak ada push lagi.
	h.clock = h.clock.Add(30 * time.Second)
	h.cycle()
	if got := h.mock.fcmSendCount(); got != 2 {
		t.Fatalf("push uji terkirim ulang: total %d", got)
	}
}

func TestTestPushBasiDibuang(t *testing.T) {
	h := newHarness(t, true)
	h.seedDevices()
	h.mock.seed("users/owner-uid-1/commands/testPush", testPushCommand{
		RequestedAt: h.clock.Add(-time.Hour).UnixMilli(), RequestedBy: "owner-uid-1",
	})
	h.cycle()
	if h.mock.stored("users/owner-uid-1/commands/testPush", nil) {
		t.Fatal("perintah basi harus tetap dibuang")
	}
	if got := h.mock.fcmSendCount(); got != 0 {
		t.Fatalf("perintah basi memicu %d push", got)
	}
}

func TestKlaimTestPushETag(t *testing.T) {
	h := newHarness(t, false)
	ctx := context.Background()
	h.mock.seed("users/owner-uid-1/commands/testPush", testPushCommand{
		RequestedAt: h.clock.UnixMilli(), RequestedBy: "owner-uid-1",
	})
	var cmd testPushCommand
	found, etag, err := h.fb.getWithETag(ctx, h.fb.testPushPath(), &cmd)
	if err != nil || !found || etag == "" {
		t.Fatalf("getWithETag found=%v etag=%q err=%v", found, etag, err)
	}
	// Agent lain mengubah/mengklaim lebih dulu (versi berubah):
	// klaim dengan ETag lama harus gagal tanpa error.
	h.mock.seed("users/owner-uid-1/commands/testPush", testPushCommand{
		RequestedAt: h.clock.UnixMilli(), RequestedBy: "owner-uid-1",
	})
	claimed, err := h.fb.deleteIfMatch(ctx, h.fb.testPushPath(), etag)
	if err != nil || claimed {
		t.Fatalf("klaim ETag basi claimed=%v err=%v, mau false/nil", claimed, err)
	}
	if !h.mock.stored("users/owner-uid-1/commands/testPush", nil) {
		t.Fatal("perintah ikut terhapus oleh klaim yang kalah")
	}
}

func TestPruningHistoryDanAlertPulih(t *testing.T) {
	h := newHarness(t, false)
	old := h.clock.Add(-8 * 24 * time.Hour).UnixMilli()
	older := h.clock.Add(-9 * 24 * time.Hour).UnixMilli()
	recent := h.clock.Add(-time.Hour).UnixMilli()
	base := "users/owner-uid-1/nodes/vps-1"
	h.mock.seed(fmt.Sprintf("%s/history/%d", base, old), historyPoint{CPUPercent: 1})
	h.mock.seed(fmt.Sprintf("%s/history/%d", base, older), historyPoint{CPUPercent: 1})
	h.mock.seed(fmt.Sprintf("%s/history/%d", base, recent), historyPoint{CPUPercent: 1})
	h.mock.seed(base+"/alerts/cpu", alertRecord{
		Kind: "cpu", Active: false, Since: older, ResolvedAt: old,
	})
	h.mock.seed(base+"/alerts/memory", alertRecord{
		Kind: "memory", Active: false, Since: recent, ResolvedAt: recent,
	})
	// Alert disk aktif yang tua tidak boleh dipruning; sampel disk
	// tinggi agar tetap aktif selama siklus ini.
	h.mock.seed(base+"/alerts/disk", alertRecord{
		Kind: "disk", Active: true, Since: older,
	})
	h.sample.DiskPercent = 95
	h.cycle()

	patches := h.mock.requestsFor(http.MethodPatch, "/"+base+".json")
	if len(patches) != 1 {
		t.Fatalf("multi-path PATCH pruning = %d kali, mau 1", len(patches))
	}
	var updates map[string]any
	_ = json.Unmarshal([]byte(patches[0].Body), &updates)
	wantNull := []string{
		fmt.Sprintf("history/%d", old),
		fmt.Sprintf("history/%d", older),
		"alerts/cpu",
	}
	if len(updates) != len(wantNull) {
		t.Fatalf("isi PATCH pruning = %v", updates)
	}
	for _, key := range wantNull {
		if value, ok := updates[key]; !ok || value != nil {
			t.Fatalf("PATCH pruning harus memuat %q: null, isi: %v", key, updates)
		}
	}
	if h.mock.stored(fmt.Sprintf("%s/history/%d", base, old), nil) ||
		h.mock.stored(base+"/alerts/cpu", nil) {
		t.Fatal("data lama masih ada setelah pruning")
	}
	if !h.mock.stored(fmt.Sprintf("%s/history/%d", base, recent), nil) ||
		!h.mock.stored(base+"/alerts/memory", nil) ||
		!h.mock.stored(base+"/alerts/disk", nil) {
		t.Fatal("data yang masih dalam retensi/alert aktif ikut terhapus")
	}
}

func TestPruningDibatasiPerSiklus(t *testing.T) {
	h := newHarness(t, false)
	base := "users/owner-uid-1/nodes/vps-1"
	start := h.clock.Add(-30 * 24 * time.Hour).UnixMilli()
	for i := 0; i < pruneBatchLimit+100; i++ {
		h.mock.seed(fmt.Sprintf("%s/history/%d", base, start+int64(i)*1000),
			historyPoint{CPUPercent: 1})
	}
	h.cycle()
	patches := h.mock.requestsFor(http.MethodPatch, "/"+base+".json")
	if len(patches) != 1 {
		t.Fatalf("PATCH pruning siklus pertama = %d", len(patches))
	}
	var updates map[string]any
	_ = json.Unmarshal([]byte(patches[0].Body), &updates)
	if len(updates) != pruneBatchLimit {
		t.Fatalf("pruning siklus pertama menghapus %d, mau batas %d", len(updates), pruneBatchLimit)
	}
	// Sisa dipruning siklus berikutnya, bukan menunggu sejam.
	h.clock = h.clock.Add(30 * time.Second)
	h.cycle()
	patches = h.mock.requestsFor(http.MethodPatch, "/"+base+".json")
	if len(patches) != 2 {
		t.Fatalf("PATCH pruning total = %d, mau 2", len(patches))
	}
	updates = nil
	_ = json.Unmarshal([]byte(patches[1].Body), &updates)
	if len(updates) != 100 {
		t.Fatalf("pruning siklus kedua menghapus %d, mau 100", len(updates))
	}
}

func TestMesinAlertStreakRestartContainer(t *testing.T) {
	cfg := configFromMap(validEnv())
	engine := newAlertEngine(cfg)
	engine.seed(nil)
	now := time.UnixMilli(1_700_000_000_000)
	base := Sample{DockerAvailable: true, Containers: []Container{
		{Name: "app", State: "running", Health: "healthy", RestartCount: 0},
	}}

	// CPU tinggi 2 sampel: belum alert. Sampel ke-3: alert.
	hot := base
	hot.CPUPercent = 95
	for i := 0; i < 2; i++ {
		if tr := engine.evaluate(hot, now); len(tr) != 0 {
			t.Fatalf("CPU alert terlalu dini pada sampel %d: %v", i+1, tr)
		}
		now = now.Add(30 * time.Second)
	}
	tr := engine.evaluate(hot, now)
	if len(tr) != 1 || tr[0].Key != "cpu" || tr[0].Resolved {
		t.Fatalf("transisi CPU sampel ke-3 = %+v", tr)
	}
	// Turun sekali: langsung pulih dan streak reset.
	now = now.Add(30 * time.Second)
	tr = engine.evaluate(base, now)
	if len(tr) != 1 || !tr[0].Resolved {
		t.Fatalf("transisi pulih CPU = %+v", tr)
	}

	// Container exited langsung alert; Docker mati tidak me-resolve-nya.
	dead := base
	dead.Containers = []Container{{Name: "app", State: "exited", Status: "Exited (1) 1 minute ago", Health: "none"}}
	now = now.Add(30 * time.Second)
	tr = engine.evaluate(dead, now)
	if len(tr) != 1 || tr[0].Key != "container_exited_app" {
		t.Fatalf("transisi container exited = %+v", tr)
	}
	noDocker := Sample{DockerAvailable: false}
	now = now.Add(30 * time.Second)
	if tr := engine.evaluate(noDocker, now); len(tr) != 0 {
		t.Fatalf("Docker tidak terjangkau tidak boleh me-resolve alert container: %+v", tr)
	}
	now = now.Add(30 * time.Second)
	tr = engine.evaluate(base, now)
	if len(tr) != 1 || !tr[0].Resolved || tr[0].Key != "container_exited_app" {
		t.Fatalf("transisi container jalan lagi = %+v", tr)
	}

	// Restart naik 3 kali dalam 10 menit: alert restart.
	restarting := base
	for i := 1; i <= 3; i++ {
		restarting.Containers = []Container{
			{Name: "app", State: "running", Health: "healthy", RestartCount: i},
		}
		now = now.Add(30 * time.Second)
		tr = engine.evaluate(restarting, now)
		if i < 3 && len(tr) != 0 {
			t.Fatalf("alert restart terlalu dini pada kenaikan %d: %+v", i, tr)
		}
	}
	if len(tr) != 1 || tr[0].Key != "container_restart_app" {
		t.Fatalf("transisi restart berulang = %+v", tr)
	}
}

func TestPushNonaktifTetapMenulisRTDB(t *testing.T) {
	// FCM_SERVICE_ACCOUNT_FILE kosong -> initFCM nil.
	cfg := configFromMap(validEnv())
	if client := initFCM(cfg); client != nil {
		t.Fatal("initFCM tanpa file harus nil (push nonaktif)")
	}
	// File rusak -> nil, agent tetap jalan.
	bad := filepath.Join(t.TempDir(), "service-account.json")
	if err := os.WriteFile(bad, []byte("{bukan json"), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg.FCMServiceAccountFile = bad
	if client := initFCM(cfg); client != nil {
		t.Fatal("initFCM file rusak harus nil (push nonaktif)")
	}
	cfg.FCMServiceAccountFile = filepath.Join(t.TempDir(), "tidak-ada.json")
	if client := initFCM(cfg); client != nil {
		t.Fatal("initFCM file tidak ada harus nil (push nonaktif)")
	}

	// Runner tanpa FCM: alert tetap tertulis, testPush tetap diklaim.
	h := newHarness(t, false)
	h.seedDevices()
	h.mock.seed("users/owner-uid-1/commands/testPush", testPushCommand{
		RequestedAt: h.clock.UnixMilli(), RequestedBy: "owner-uid-1",
	})
	h.sample.DiskPercent = 95
	h.cycle()
	if !h.mock.stored("users/owner-uid-1/nodes/vps-1/alerts/disk", nil) {
		t.Fatal("alert harus tetap tertulis ke RTDB walau push nonaktif")
	}
	if h.mock.stored("users/owner-uid-1/commands/testPush", nil) {
		t.Fatal("testPush harus tetap diklaim/dibuang walau push nonaktif")
	}
	if got := h.mock.fcmSendCount(); got != 0 {
		t.Fatalf("push nonaktif tetapi terkirim %d", got)
	}
}
