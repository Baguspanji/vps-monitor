package main

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// mockDocker meniru Docker Engine API di unix socket palsu:
// GET /containers/{id}/json (inspect) dan
// POST /containers/{id}/restart?t=N, dengan status/body yang bisa
// diatur test. Semua request dicatat untuk assertion path/query.
type mockDocker struct {
	mu            sync.Mutex
	requests      []string
	inspectStatus int
	inspectBody   string
	restartStatus int
	restartBody   string
}

const mockFullContainerID = "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2"

func newMockDocker(t *testing.T) (*mockDocker, *dockerClient) {
	t.Helper()
	m := &mockDocker{
		inspectStatus: http.StatusOK,
		inspectBody: fmt.Sprintf(
			`{"Id":%q,"Name":"/app","RestartCount":0,"State":{"Status":"running"}}`,
			mockFullContainerID),
		restartStatus: http.StatusNoContent,
	}
	socketPath := filepath.Join(t.TempDir(), "docker.sock")
	listener, err := net.Listen("unix", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	server := &http.Server{Handler: http.HandlerFunc(m.handle)}
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(func() { _ = server.Close() })
	return m, newDockerClient(socketPath)
}

func (m *mockDocker) handle(w http.ResponseWriter, r *http.Request) {
	m.mu.Lock()
	m.requests = append(m.requests, r.Method+" "+r.URL.RequestURI())
	inspectStatus, inspectBody := m.inspectStatus, m.inspectBody
	restartStatus, restartBody := m.restartStatus, m.restartBody
	m.mu.Unlock()

	w.Header().Set("Content-Type", "application/json")
	switch {
	case r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/json"):
		w.WriteHeader(inspectStatus)
		fmt.Fprint(w, inspectBody)
	case r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/restart"):
		w.WriteHeader(restartStatus)
		fmt.Fprint(w, restartBody)
	default:
		w.WriteHeader(http.StatusNotFound)
		fmt.Fprint(w, `{"message":"page not found"}`)
	}
}

func (m *mockDocker) recorded() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return append([]string(nil), m.requests...)
}

func (m *mockDocker) restartCount() int {
	n := 0
	for _, req := range m.recorded() {
		if strings.Contains(req, "/restart") {
			n++
		}
	}
	return n
}

// commandHarness merangkai processor perintah di atas mock RTDB
// harness yang sudah ada, dengan jam tetap.
type commandHarness struct {
	*harness
	processor *commandProcessor
	wakes     atomic.Int32
}

func newCommandHarness(t *testing.T, docker *dockerClient, demo bool) *commandHarness {
	t.Helper()
	h := newHarness(t, false)
	ch := &commandHarness{harness: h}
	ch.processor = newCommandProcessor(h.cfg, h.fb, docker, demo,
		func() time.Time { return h.clock },
		func() { ch.wakes.Add(1) })
	return ch
}

func (ch *commandHarness) seedCommand(id string, cmd containerCommand) {
	if cmd.RequestedAt == 0 {
		cmd.RequestedAt = ch.clock.UnixMilli()
	}
	if cmd.Status == "" {
		cmd.Status = commandStatusPending
	}
	ch.mock.seed("users/owner-uid-1/nodes/vps-1/commands/"+id, cmd)
}

func (ch *commandHarness) storedCommand(t *testing.T, id string) containerCommand {
	t.Helper()
	var cmd containerCommand
	if !ch.mock.stored("users/owner-uid-1/nodes/vps-1/commands/"+id, &cmd) {
		t.Fatalf("perintah %s tidak ada di RTDB mock", id)
	}
	return cmd
}

func (ch *commandHarness) poll() {
	ch.processor.pollOnce(context.Background())
}

func pendingRestart() containerCommand {
	return containerCommand{
		Action:        "restart",
		ContainerID:   "a1b2c3d4e5f6",
		ContainerName: "app",
		Status:        commandStatusPending,
	}
}

func TestRestartContainerSuksesMockDocker(t *testing.T) {
	mock, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	ch.seedCommand("cmd-1", pendingRestart())
	ch.poll()

	// Inspect memakai id dari perintah, restart memakai Id penuh
	// hasil inspect dengan query t=RESTART_TIMEOUT_SECONDS (10).
	wantRequests := []string{
		"GET /containers/a1b2c3d4e5f6/json",
		"POST /containers/" + mockFullContainerID + "/restart?t=10",
	}
	got := mock.recorded()
	if len(got) != len(wantRequests) || got[0] != wantRequests[0] || got[1] != wantRequests[1] {
		t.Fatalf("request Docker = %v, mau %v", got, wantRequests)
	}

	cmd := ch.storedCommand(t, "cmd-1")
	if cmd.Status != commandStatusDone {
		t.Fatalf("status = %q, mau done (pesan %q)", cmd.Status, cmd.ResultMessage)
	}
	if !strings.Contains(cmd.ResultMessage, "app") ||
		!strings.Contains(cmd.ResultMessage, "berhasil di-restart") {
		t.Fatalf("result_message tidak jelas: %q", cmd.ResultMessage)
	}
	if ch.wakes.Load() != 1 {
		t.Fatalf("sinyal latest segera = %d, mau 1", ch.wakes.Load())
	}

	// Status RTDB tertulis berurutan: klaim running + claimed_at
	// server timestamp, lalu done + completed_at server timestamp.
	patches := ch.mock.requestsFor(http.MethodPatch,
		"/users/owner-uid-1/nodes/vps-1/commands/cmd-1.json")
	if len(patches) != 2 {
		t.Fatalf("PATCH perintah = %d, mau 2 (klaim + hasil)", len(patches))
	}
	if !strings.Contains(patches[0].Body, `"status":"running"`) ||
		!strings.Contains(patches[0].Body, `"claimed_at":{".sv":"timestamp"}`) {
		t.Fatalf("PATCH klaim salah: %s", patches[0].Body)
	}
	if !strings.Contains(patches[1].Body, `"status":"done"`) ||
		!strings.Contains(patches[1].Body, `"completed_at":{".sv":"timestamp"}`) ||
		!strings.Contains(patches[1].Body, `"result_message"`) {
		t.Fatalf("PATCH hasil salah: %s", patches[1].Body)
	}
}

func TestRestartContainerTidakDitemukan(t *testing.T) {
	mock, docker := newMockDocker(t)
	mock.inspectStatus = http.StatusNotFound
	mock.inspectBody = `{"message":"No such container: a1b2c3d4e5f6"}`
	ch := newCommandHarness(t, docker, false)
	ch.seedCommand("cmd-1", pendingRestart())
	ch.poll()

	cmd := ch.storedCommand(t, "cmd-1")
	if cmd.Status != commandStatusFailed ||
		!strings.Contains(cmd.ResultMessage, "tidak ditemukan") {
		t.Fatalf("status/pesan = %q/%q, mau failed tidak ditemukan", cmd.Status, cmd.ResultMessage)
	}
	if mock.restartCount() != 0 {
		t.Fatalf("restart tidak boleh dipanggil, request: %v", mock.recorded())
	}
	if ch.wakes.Load() != 0 {
		t.Fatalf("restart gagal tidak boleh membangunkan latest")
	}
}

func TestRestartNamaTidakCocokDitolak(t *testing.T) {
	mock, docker := newMockDocker(t)
	mock.inspectBody = fmt.Sprintf(
		`{"Id":%q,"Name":"/mysql","RestartCount":0,"State":{"Status":"running"}}`,
		mockFullContainerID)
	ch := newCommandHarness(t, docker, false)
	ch.seedCommand("cmd-1", pendingRestart()) // container_name=app
	ch.poll()

	cmd := ch.storedCommand(t, "cmd-1")
	if cmd.Status != commandStatusFailed ||
		!strings.Contains(cmd.ResultMessage, "tidak cocok") {
		t.Fatalf("status/pesan = %q/%q, mau failed tidak cocok", cmd.Status, cmd.ResultMessage)
	}
	if mock.restartCount() != 0 {
		t.Fatalf("container yang tidak cocok tidak boleh di-restart: %v", mock.recorded())
	}
}

func TestRestartDockerError500(t *testing.T) {
	mock, docker := newMockDocker(t)
	mock.restartStatus = http.StatusInternalServerError
	mock.restartBody = `{"message":"cannot restart container: driver gagal"}`
	ch := newCommandHarness(t, docker, false)
	ch.seedCommand("cmd-1", pendingRestart())
	ch.poll()

	cmd := ch.storedCommand(t, "cmd-1")
	if cmd.Status != commandStatusFailed ||
		!strings.Contains(cmd.ResultMessage, "driver gagal") {
		t.Fatalf("status/pesan = %q/%q, mau failed berisi pesan Docker", cmd.Status, cmd.ResultMessage)
	}
	if mock.restartCount() != 1 {
		t.Fatalf("restart harus dicoba tepat sekali: %v", mock.recorded())
	}
}

func TestPerintahKedaluwarsaTidakDieksekusi(t *testing.T) {
	mock, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	cmd := pendingRestart()
	// TTL default 120 detik; perintah berumur 121 detik.
	cmd.RequestedAt = ch.clock.Add(-121 * time.Second).UnixMilli()
	ch.seedCommand("cmd-basi", cmd)
	ch.poll()

	stored := ch.storedCommand(t, "cmd-basi")
	if stored.Status != commandStatusExpired ||
		!strings.Contains(stored.ResultMessage, "kedaluwarsa") {
		t.Fatalf("status/pesan = %q/%q, mau expired", stored.Status, stored.ResultMessage)
	}
	if len(mock.recorded()) != 0 {
		t.Fatalf("perintah kedaluwarsa tidak boleh menyentuh Docker: %v", mock.recorded())
	}
}

func TestAllowContainerRestartFalseMenolak(t *testing.T) {
	mock, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	ch.processor.cfg.AllowContainerRestart = false
	ch.seedCommand("cmd-1", pendingRestart())
	ch.poll()

	cmd := ch.storedCommand(t, "cmd-1")
	if cmd.Status != commandStatusFailed ||
		!strings.Contains(cmd.ResultMessage, "ALLOW_CONTAINER_RESTART=false") {
		t.Fatalf("status/pesan = %q/%q, mau failed ALLOW_CONTAINER_RESTART=false",
			cmd.Status, cmd.ResultMessage)
	}
	if len(mock.recorded()) != 0 {
		t.Fatalf("agent read-only tidak boleh menyentuh Docker: %v", mock.recorded())
	}
}

func TestActionSelainRestartDitolak(t *testing.T) {
	mock, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	cmd := pendingRestart()
	cmd.Action = "stop"
	ch.seedCommand("cmd-1", cmd)
	ch.poll()

	stored := ch.storedCommand(t, "cmd-1")
	if stored.Status != commandStatusFailed ||
		!strings.Contains(stored.ResultMessage, "hanya menjalankan restart") {
		t.Fatalf("status/pesan = %q/%q, mau failed aksi tidak didukung",
			stored.Status, stored.ResultMessage)
	}
	if len(mock.recorded()) != 0 {
		t.Fatalf("aksi selain restart tidak boleh menyentuh Docker: %v", mock.recorded())
	}
}

func TestPerintahDobelContainerSama(t *testing.T) {
	mock, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	pertama := pendingRestart()
	pertama.RequestedAt = ch.clock.Add(-2 * time.Second).UnixMilli()
	kedua := pendingRestart()
	kedua.RequestedAt = ch.clock.Add(-1 * time.Second).UnixMilli()
	ch.seedCommand("cmd-1", pertama)
	ch.seedCommand("cmd-2", kedua)
	ch.poll()

	if cmd := ch.storedCommand(t, "cmd-1"); cmd.Status != commandStatusDone {
		t.Fatalf("perintah pertama status = %q, mau done", cmd.Status)
	}
	cmd := ch.storedCommand(t, "cmd-2")
	if cmd.Status != commandStatusFailed ||
		!strings.Contains(cmd.ResultMessage, "dobel") {
		t.Fatalf("perintah kedua status/pesan = %q/%q, mau failed dobel",
			cmd.Status, cmd.ResultMessage)
	}
	if mock.restartCount() != 1 {
		t.Fatalf("restart harus tepat sekali: %v", mock.recorded())
	}
}

func TestDemoRestartDisimulasikan(t *testing.T) {
	ch := newCommandHarness(t, nil, true)
	// Id + nama container demo dari demo.go.
	ch.seedCommand("cmd-demo", containerCommand{
		Action:        "restart",
		ContainerID:   "a1b2c3d4e5f6",
		ContainerName: "app",
		Status:        commandStatusPending,
	})
	ch.poll()

	cmd := ch.storedCommand(t, "cmd-demo")
	if cmd.Status != commandStatusDone ||
		!strings.Contains(cmd.ResultMessage, "Demo") {
		t.Fatalf("status/pesan = %q/%q, mau done menyebut demo", cmd.Status, cmd.ResultMessage)
	}
	if ch.wakes.Load() != 1 {
		t.Fatalf("demo done harus membangunkan latest sekali, dapat %d", ch.wakes.Load())
	}
}

func TestPerintahRunningBasiDipulihkan(t *testing.T) {
	mock, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	cmd := pendingRestart()
	cmd.Status = commandStatusRunning
	cmd.RequestedAt = ch.clock.Add(-11 * time.Minute).UnixMilli()
	cmd.ClaimedAt = ch.clock.Add(-10 * time.Minute).UnixMilli()
	ch.seedCommand("cmd-1", cmd)
	ch.poll()

	stored := ch.storedCommand(t, "cmd-1")
	if stored.Status != commandStatusFailed ||
		!strings.Contains(stored.ResultMessage, "tidak dieksekusi ulang") {
		t.Fatalf("status/pesan = %q/%q, mau failed pemulihan running basi",
			stored.Status, stored.ResultMessage)
	}
	if len(mock.recorded()) != 0 {
		t.Fatalf("running basi tidak boleh dieksekusi ulang: %v", mock.recorded())
	}
}

func TestPruningRiwayatPerintah(t *testing.T) {
	_, docker := newMockDocker(t)
	ch := newCommandHarness(t, docker, false)
	// 22 perintah selesai baru-baru ini: hanya 20 terakhir disimpan.
	for i := 0; i < 22; i++ {
		at := ch.clock.Add(-time.Duration(i) * time.Minute).UnixMilli()
		ch.seedCommand(fmt.Sprintf("cmd-selesai-%02d", i), containerCommand{
			Action: "restart", ContainerID: "a1b2c3d4e5f6", ContainerName: "app",
			RequestedAt: at, Status: commandStatusDone,
			ResultMessage: "ok", CompletedAt: at,
		})
	}
	// Satu selesai lebih dari 7 hari: dipangkas walau riwayat pendek.
	old := ch.clock.Add(-8 * 24 * time.Hour).UnixMilli()
	ch.seedCommand("cmd-lama", containerCommand{
		Action: "restart", ContainerID: "a1b2c3d4e5f6", ContainerName: "app",
		RequestedAt: old, Status: commandStatusFailed,
		ResultMessage: "gagal", CompletedAt: old,
	})
	// Pending/running tidak pernah dipangkas. Pending dibuat basi
	// agar berubah expired pada poll ini... jadi pakai running segar
	// dan pending untuk container lain yang akan dieksekusi; yang
	// penting keduanya tidak terhapus pruning.
	running := pendingRestart()
	running.Status = commandStatusRunning
	running.ClaimedAt = ch.clock.Add(-5 * time.Second).UnixMilli()
	ch.seedCommand("cmd-running", running)

	ch.poll()

	for _, id := range []string{"cmd-selesai-20", "cmd-selesai-21", "cmd-lama"} {
		var cmd containerCommand
		if ch.mock.stored("users/owner-uid-1/nodes/vps-1/commands/"+id, &cmd) {
			t.Fatalf("perintah %s seharusnya terpangkas", id)
		}
	}
	for i := 0; i < 20; i++ {
		ch.storedCommand(t, fmt.Sprintf("cmd-selesai-%02d", i))
	}
	if cmd := ch.storedCommand(t, "cmd-running"); cmd.Status != commandStatusRunning {
		t.Fatalf("running segar tidak boleh diubah/dipangkas, status %q", cmd.Status)
	}
}

func TestConfigPerintahRestartDefaultsDanValidasi(t *testing.T) {
	cfg := configFromMap(validEnv())
	if cfg.CommandPollSeconds != 5 || cfg.CommandTTLSeconds != 120 ||
		cfg.RestartTimeoutSeconds != 10 || !cfg.AllowContainerRestart {
		t.Fatalf("default perintah restart salah: %+v", cfg)
	}
	if err := cfg.validate(true); err != nil {
		t.Fatal(err)
	}
	for key, value := range map[string]string{
		"COMMAND_POLL_SECONDS":    "0",
		"COMMAND_TTL_SECONDS":     "0",
		"RESTART_TIMEOUT_SECONDS": "-1",
		"ALLOW_CONTAINER_RESTART": "mungkin",
	} {
		env := validEnv()
		env[key] = value
		bad := configFromMap(env)
		if err := bad.validate(true); err == nil || !strings.Contains(err.Error(), key) {
			t.Fatalf("%s=%s harus error menyebut %s, dapat %v", key, value, key, err)
		}
	}
	env := validEnv()
	env["ALLOW_CONTAINER_RESTART"] = "false"
	env["COMMAND_POLL_SECONDS"] = "3"
	cfg = configFromMap(env)
	if cfg.AllowContainerRestart || cfg.CommandPollSeconds != 3 {
		t.Fatalf("env perintah restart tidak terbaca: %+v", cfg)
	}
}

// TestRunnerRestartMemicuLatestSegera menjalankan runner penuh:
// siklus metrik 30 detik, tetapi restart yang selesai harus memicu
// penulisan latest berikutnya segera (bukan menunggu ticker).
func TestRunnerRestartMemicuLatestSegera(t *testing.T) {
	_, docker := newMockDocker(t)
	h := newHarness(t, false)
	h.runner.cfg.IntervalSeconds = 30
	h.runner.cfg.CommandPollSeconds = 1
	h.runner.configureCommands(docker, false)
	h.mock.seed("users/owner-uid-1/nodes/vps-1/commands/cmd-1", containerCommand{
		Action: "restart", ContainerID: "a1b2c3d4e5f6", ContainerName: "app",
		RequestedAt: h.clock.UnixMilli(), Status: commandStatusPending,
	})

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		h.runner.run(ctx)
	}()
	latestPath := "/users/owner-uid-1/nodes/vps-1/latest.json"
	deadline := time.Now().Add(10 * time.Second)
	for h.mock.countRequests(http.MethodPut, latestPath) < 2 {
		if time.Now().After(deadline) {
			cancel()
			t.Fatalf("latest hanya ditulis %d kali; restart selesai harus memicu latest segera",
				h.mock.countRequests(http.MethodPut, latestPath))
		}
		time.Sleep(10 * time.Millisecond)
	}
	cancel()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("runner tidak berhenti setelah ctx dibatalkan")
	}
	var cmd containerCommand
	if !h.mock.stored("users/owner-uid-1/nodes/vps-1/commands/cmd-1", &cmd) ||
		cmd.Status != commandStatusDone {
		t.Fatalf("perintah akhir = %+v, mau done", cmd)
	}
}
