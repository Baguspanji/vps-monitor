package main

import (
	"bytes"
	"encoding/json"
	"math"
	"strings"
	"testing"
	"time"
)

func TestParseProcStat(t *testing.T) {
	content := "cpu  100 0 100 800 50 0 50 0 0 0\ncpu0 50 0 50 400 25 0 25 0 0 0\nintr 123\n"
	got, ok := parseProcStat(content)
	if !ok {
		t.Fatal("parseProcStat gagal")
	}
	if got.total != 1100 || got.idle != 850 {
		t.Fatalf("total/idle = %d/%d, mau 1100/850", got.total, got.idle)
	}
	next := cpuTimes{total: 1300, idle: 950}
	if pct := cpuPercentBetween(got, next); math.Abs(pct-50) > 0.001 {
		t.Fatalf("cpu%% = %v, mau 50", pct)
	}
	if pct := cpuPercentBetween(got, got); pct != 0 {
		t.Fatalf("cpu%% tanpa delta = %v, mau 0", pct)
	}
}

func TestParseMeminfo(t *testing.T) {
	content := "MemTotal:       16384000 kB\nMemFree:         1024000 kB\nMemAvailable:    8192000 kB\n"
	used, total := parseMeminfo(content)
	if total != 16384000*1024 {
		t.Fatalf("total = %d", total)
	}
	if used != (16384000-8192000)*1024 {
		t.Fatalf("used = %d", used)
	}
}

func TestParseNetDev(t *testing.T) {
	content := `Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 1000000 100 0 0 0 0 0 0 1000000 100 0 0 0 0 0 0
  eth0: 5000000 200 0 0 0 0 0 0 3000000 150 0 0 0 0 0 0
docker0:  700000  50 0 0 0 0 0 0  200000  40 0 0 0 0 0 0
`
	rx, tx := parseNetDev(content)
	if rx != 5700000 || tx != 3200000 {
		t.Fatalf("rx/tx = %d/%d, mau 5700000/3200000 (lo diabaikan)", rx, tx)
	}
}

func TestParseLoadavgUptimeOSRelease(t *testing.T) {
	l1, l5, l15 := parseLoadavg("0.52 0.58 0.59 2/345 6789")
	if l1 != 0.52 || l5 != 0.58 || l15 != 0.59 {
		t.Fatalf("load = %v %v %v", l1, l5, l15)
	}
	if got := parseUptime("12345.67 89012.34"); got != 12345 {
		t.Fatalf("uptime = %d", got)
	}
	osr := "NAME=\"Ubuntu\"\nPRETTY_NAME=\"Ubuntu 24.04.1 LTS\"\n"
	if got := parseOSRelease(osr); got != "Ubuntu 24.04.1 LTS" {
		t.Fatalf("os = %q", got)
	}
}

func TestDockerCPUPercent(t *testing.T) {
	var stats dockerStats
	stats.CPUStats.CPUUsage.TotalUsage = 2_000_000_000
	stats.PreCPUStats.CPUUsage.TotalUsage = 1_000_000_000
	stats.CPUStats.SystemCPUUsage = 20_000_000_000
	stats.PreCPUStats.SystemCPUUsage = 10_000_000_000
	stats.CPUStats.OnlineCPUs = 4
	if pct := dockerCPUPercent(stats); math.Abs(pct-40) > 0.001 {
		t.Fatalf("cpu%% docker = %v, mau 40", pct)
	}
	var zero dockerStats
	if pct := dockerCPUPercent(zero); pct != 0 {
		t.Fatalf("cpu%% docker nol = %v, mau 0", pct)
	}
	stats.CPUStats.OnlineCPUs = 0
	stats.CPUStats.CPUUsage.PercpuUsage = []uint64{1, 2}
	if pct := dockerCPUPercent(stats); math.Abs(pct-20) > 0.001 {
		t.Fatalf("cpu%% docker percpu = %v, mau 20", pct)
	}
}

func TestParseDotEnv(t *testing.T) {
	content := "# komentar\nFIREBASE_DATABASE_URL=https://proyek-default-rtdb.firebaseio.com\nAGENT_PASSWORD='rahasia agent'\nexport INTERVAL_SECONDS=15\nBARIS_RUSAK\n\nDISK_PATH=/\n"
	env := parseDotEnv(content)
	want := map[string]string{
		"FIREBASE_DATABASE_URL": "https://proyek-default-rtdb.firebaseio.com",
		"AGENT_PASSWORD":        "rahasia agent",
		"INTERVAL_SECONDS":      "15",
		"DISK_PATH":             "/",
	}
	for k, v := range want {
		if env[k] != v {
			t.Fatalf("%s = %q, mau %q", k, env[k], v)
		}
	}
	if _, ok := env["BARIS_RUSAK"]; ok {
		t.Fatal("baris tanpa = harus diabaikan")
	}
}

func TestDemoSample(t *testing.T) {
	p := demoSample(time.Now())
	if !p.DockerAvailable || len(p.Containers) != 5 {
		t.Fatalf("demo docker=%v container=%d", p.DockerAvailable, len(p.Containers))
	}
	states := map[string]string{}
	exited := 0
	for _, c := range p.Containers {
		states[c.Name] = c.State
		if c.State == "exited" {
			exited++
		}
	}
	if states["app"] != "running" || states["backup"] != "exited" || exited != 1 {
		t.Fatalf("state demo tidak stabil: %v exited=%d", states, exited)
	}
	if p.CPUPercent < 0 || p.CPUPercent > 100 || p.MemTotalBytes == 0 {
		t.Fatalf("metrik demo tidak wajar: cpu=%v memTotal=%d", p.CPUPercent, p.MemTotalBytes)
	}
}

// validEnv adalah konfigurasi Firebase lengkap yang valid untuk test.
func validEnv() map[string]string {
	return map[string]string{
		"FIREBASE_DATABASE_URL": "https://proyek-test-default-rtdb.asia-southeast1.firebasedatabase.app",
		"FIREBASE_API_KEY":      "api-key-test",
		"AGENT_EMAIL":           "agent-vps1@proyek-test.iam.gserviceaccount.com",
		"AGENT_PASSWORD":        "password-agent-test",
		"OWNER_UID":             "owner-uid-1",
		"NODE_ID":               "vps-1",
		"NODE_NAME":             "VPS Utama",
	}
}

func configFromMap(env map[string]string) Config {
	return configFrom(func(key string) string { return env[key] })
}

func TestConfigDefaultsDanValid(t *testing.T) {
	cfg := configFromMap(validEnv())
	if err := cfg.validate(true); err != nil {
		t.Fatalf("config valid ditolak: %v", err)
	}
	if cfg.IntervalSeconds != 30 || cfg.HistoryIntervalSeconds != 300 ||
		cfg.HistoryRetentionDays != 7 || cfg.AlertDiskPercent != 85 ||
		cfg.AlertMemPercent != 90 || cfg.AlertCPUPercent != 90 ||
		!cfg.PushOnResolve || cfg.DockerSocket != "/var/run/docker.sock" ||
		cfg.DiskPath != "/" {
		t.Fatalf("default tidak sesuai: %+v", cfg)
	}
}

func TestConfigOnceTidakButuhFirebase(t *testing.T) {
	cfg := configFromMap(map[string]string{})
	if err := cfg.validate(false); err != nil {
		t.Fatalf("--once tidak boleh butuh Firebase: %v", err)
	}
	if err := cfg.validate(true); err == nil ||
		!strings.Contains(err.Error(), "FIREBASE_DATABASE_URL") {
		t.Fatalf("tanpa Firebase harus error menyebut variabelnya, dapat: %v", err)
	}
}

func TestConfigValidateWajibDanPlaceholder(t *testing.T) {
	for _, key := range []string{
		"FIREBASE_DATABASE_URL", "FIREBASE_API_KEY", "AGENT_EMAIL",
		"AGENT_PASSWORD", "OWNER_UID", "NODE_ID",
	} {
		env := validEnv()
		delete(env, key)
		cfg := configFromMap(env)
		if err := cfg.validate(true); err == nil || !strings.Contains(err.Error(), key) {
			t.Fatalf("%s kosong harus error menyebut %s, dapat: %v", key, key, err)
		}
		env = validEnv()
		env[key] = "GANTI_DENGAN_NILAI_ASLI"
		cfg = configFromMap(env)
		if err := cfg.validate(true); err == nil || !strings.Contains(err.Error(), key) {
			t.Fatalf("%s placeholder harus ditolak, dapat: %v", key, err)
		}
	}
}

func TestConfigValidateNilaiSalah(t *testing.T) {
	cases := []struct {
		mutate  func(map[string]string)
		wantSub string
	}{
		{func(e map[string]string) { e["FIREBASE_DATABASE_URL"] = "proyek.firebasedatabase.app" }, "FIREBASE_DATABASE_URL"},
		{func(e map[string]string) { e["AGENT_EMAIL"] = "bukan-email" }, "AGENT_EMAIL"},
		{func(e map[string]string) { e["NODE_ID"] = "vps.utama/1" }, "NODE_ID"},
		{func(e map[string]string) { e["OWNER_UID"] = "owner.uid" }, "OWNER_UID"},
		{func(e map[string]string) { e["ALERT_DISK_PERCENT"] = "101" }, "ALERT_DISK_PERCENT"},
		{func(e map[string]string) { e["ALERT_CPU_PERCENT"] = "tinggi" }, "ALERT_CPU_PERCENT"},
		{func(e map[string]string) { e["INTERVAL_SECONDS"] = "sebentar" }, "INTERVAL_SECONDS"},
		{func(e map[string]string) { e["HISTORY_RETENTION_DAYS"] = "0" }, "HISTORY_RETENTION_DAYS"},
		{func(e map[string]string) { e["PUSH_ON_RESOLVE"] = "mungkin" }, "PUSH_ON_RESOLVE"},
		{func(e map[string]string) { e["ALERT_WEBHOOK_URL"] = "webhook-tanpa-skema" }, "ALERT_WEBHOOK_URL"},
	}
	for _, tc := range cases {
		env := validEnv()
		tc.mutate(env)
		cfg := configFromMap(env)
		err := cfg.validate(true)
		if err == nil || !strings.Contains(err.Error(), tc.wantSub) {
			t.Fatalf("mau error menyebut %s, dapat: %v", tc.wantSub, err)
		}
		// Error tidak boleh membocorkan password agent.
		if strings.Contains(err.Error(), "password-agent-test") {
			t.Fatalf("error membocorkan password: %v", err)
		}
	}
}

func TestConfigIntervalMinimum(t *testing.T) {
	env := validEnv()
	env["INTERVAL_SECONDS"] = "1"
	env["HISTORY_INTERVAL_SECONDS"] = "2"
	cfg := configFromMap(env)
	if err := cfg.validate(true); err != nil {
		t.Fatal(err)
	}
	if cfg.IntervalSeconds != 5 || cfg.HistoryIntervalSeconds != 5 {
		t.Fatalf("interval minimum tidak diterapkan: %d/%d",
			cfg.IntervalSeconds, cfg.HistoryIntervalSeconds)
	}
}

func TestPrintOnceBentukLatest(t *testing.T) {
	var buf bytes.Buffer
	now := time.UnixMilli(1_700_000_000_000)
	if err := printOnce(&buf, demoSample(now), now); err != nil {
		t.Fatal(err)
	}
	var out map[string]any
	if err := json.Unmarshal(buf.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if out["ts"] != float64(now.UnixMilli()) {
		t.Fatalf("ts --once = %v, mau epoch millis %d", out["ts"], now.UnixMilli())
	}
	for _, field := range []string{
		"hostname", "os", "kernel", "cpu_percent", "mem_used_bytes",
		"mem_total_bytes", "mem_percent", "disk_used_bytes",
		"disk_total_bytes", "disk_percent", "load1", "load5", "load15",
		"uptime_seconds", "net_rx_bps", "net_tx_bps", "docker_available",
		"containers",
	} {
		if _, ok := out[field]; !ok {
			t.Fatalf("field latest %q hilang dari output --once: %s", field, buf.String())
		}
	}
	containers, _ := out["containers"].([]any)
	if len(containers) != 5 {
		t.Fatalf("containers --once = %d, mau 5", len(containers))
	}
	first, _ := containers[0].(map[string]any)
	for _, field := range []string{
		"id", "name", "image", "state", "status", "health",
		"restart_count", "cpu_percent", "mem_used_bytes",
		"mem_limit_bytes", "mem_percent",
	} {
		if _, ok := first[field]; !ok {
			t.Fatalf("field container %q hilang", field)
		}
	}
}

func TestAlertKeySanitasi(t *testing.T) {
	if got := alertKey(alertDisk, ""); got != "disk" {
		t.Fatalf("alertKey host = %q", got)
	}
	if got := alertKey(alertContainerExited, "app"); got != "container_exited_app" {
		t.Fatalf("alertKey container = %q", got)
	}
	a := alertKey(alertContainerExited, "my.app/x")
	b := alertKey(alertContainerExited, "my-app-x")
	if strings.ContainsAny(a, ".$#[]/") {
		t.Fatalf("alertKey mengandung karakter terlarang RTDB: %q", a)
	}
	if a == b {
		t.Fatalf("alertKey %q bertabrakan untuk target berbeda", a)
	}
	if a != alertKey(alertContainerExited, "my.app/x") {
		t.Fatal("alertKey harus deterministik")
	}
}
