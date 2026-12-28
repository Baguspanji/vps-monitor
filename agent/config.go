package main

import (
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// Config agent. Nilai diambil dari environment asli; bila tidak ada,
// diambil dari file .env di direktori kerja saat ini (cwd).
// Environment asli selalu menang atas .env.
//
// Agent tidak lagi bicara ke server sendiri: ia login sebagai user
// Firebase khusus agent (AGENT_EMAIL/AGENT_PASSWORD), lalu menulis
// metrik ke Realtime Database di bawah users/{OWNER_UID}/nodes/
// {NODE_ID}. Lihat .env.example untuk daftar lengkapnya.
type Config struct {
	// Firebase (wajib kecuali mode --once).
	DatabaseURL   string // FIREBASE_DATABASE_URL, mis. https://proyek-default-rtdb.asia-southeast1.firebasedatabase.app
	APIKey        string // FIREBASE_API_KEY (Web API key proyek Firebase)
	AgentEmail    string // AGENT_EMAIL: akun Firebase Auth khusus agent ini
	AgentPassword string // AGENT_PASSWORD: tidak pernah ditulis ke log
	OwnerUID      string // OWNER_UID: uid akun pemilik (yang login di aplikasi)
	NodeID        string // NODE_ID: id node di RTDB, mis. vps-utama
	NodeName      string // NODE_NAME: nama tampil (default hostname)

	IntervalSeconds        int // INTERVAL_SECONDS, default 30, minimum 5
	HistoryIntervalSeconds int // HISTORY_INTERVAL_SECONDS, default 300
	HistoryRetentionDays   int // HISTORY_RETENTION_DAYS, default 7

	// Ambang alert (persen). Nama variabel sama seperti server lama.
	AlertDiskPercent float64 // ALERT_DISK_PERCENT, default 85
	AlertMemPercent  float64 // ALERT_MEM_PERCENT, default 90
	AlertCPUPercent  float64 // ALERT_CPU_PERCENT, default 90

	PushOnResolve         bool   // PUSH_ON_RESOLVE, default true
	FCMServiceAccountFile string // FCM_SERVICE_ACCOUNT_FILE, opsional (kosong = push nonaktif)
	AlertWebhookURL       string // ALERT_WEBHOOK_URL, opsional

	DockerSocket string // DOCKER_SOCKET, default /var/run/docker.sock
	DiskPath     string // DISK_PATH, default /

	// Perintah restart container dari aplikasi (RTDB commands node ini).
	CommandPollSeconds    int  // COMMAND_POLL_SECONDS, default 5
	CommandTTLSeconds     int  // COMMAND_TTL_SECONDS, default 120
	RestartTimeoutSeconds int  // RESTART_TIMEOUT_SECONDS, default 10 (parameter t restart Docker)
	AllowContainerRestart bool // ALLOW_CONTAINER_RESTART, default true; false = agent read-only

	// SumberConfig menjelaskan dari mana konfigurasi dimuat (untuk log).
	SumberConfig string
	// invalid mencatat variabel angka/boolean yang gagal di-parse agar
	// validate() bisa memberi pesan yang jelas (bukan diam-diam default).
	invalid []string
}

// parseDotEnv mem-parsing isi file .env sederhana: KEY=VALUE per baris,
// baris kosong dan komentar (#) diabaikan, tanda kutip di sekeliling
// nilai dilepas. Baris tanpa "=" diabaikan.
func parseDotEnv(content string) map[string]string {
	out := map[string]string{}
	for _, line := range strings.Split(content, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		key, value, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		key = strings.TrimSpace(key)
		value = strings.TrimSpace(value)
		if len(value) >= 2 {
			if (value[0] == '"' && value[len(value)-1] == '"') ||
				(value[0] == '\'' && value[len(value)-1] == '\'') {
				value = value[1 : len(value)-1]
			}
		}
		if key != "" {
			out[key] = value
		}
	}
	return out
}

// loadConfig membaca .env di cwd (bila ada) lalu menimpanya dengan
// environment asli: environment asli selalu menang atas .env.
func loadConfig() Config {
	dotEnv := map[string]string{}
	sumber := "environment"
	if cwd, err := os.Getwd(); err == nil {
		path := filepath.Join(cwd, ".env")
		if data, err := os.ReadFile(path); err == nil {
			dotEnv = parseDotEnv(string(data))
			sumber = "file .env di " + path + " (environment asli menimpa .env)"
		}
	}
	get := func(key string) string {
		if v, ok := os.LookupEnv(key); ok && v != "" {
			return v
		}
		return dotEnv[key]
	}
	cfg := configFrom(get)
	cfg.SumberConfig = sumber
	return cfg
}

// configFrom membangun Config dari fungsi pengambil variabel.
// Dipisah dari loadConfig agar mudah diuji tanpa menyentuh environment.
func configFrom(get func(string) string) Config {
	var invalid []string
	getInt := func(key string, def int) int {
		raw := strings.TrimSpace(get(key))
		if raw == "" {
			return def
		}
		if n, err := strconv.Atoi(raw); err == nil {
			return n
		}
		invalid = append(invalid, fmt.Sprintf("%s=%q harus berupa angka bulat, contoh: %s=%d", key, raw, key, def))
		return def
	}
	getFloat := func(key string, def float64) float64 {
		raw := strings.TrimSpace(get(key))
		if raw == "" {
			return def
		}
		if n, err := strconv.ParseFloat(raw, 64); err == nil {
			return n
		}
		invalid = append(invalid, fmt.Sprintf("%s=%q harus berupa angka persen, contoh: %s=%v", key, raw, key, def))
		return def
	}
	getBool := func(key string, def bool) bool {
		switch strings.ToLower(strings.TrimSpace(get(key))) {
		case "":
			return def
		case "true", "1", "yes", "on":
			return true
		case "false", "0", "no", "off":
			return false
		default:
			invalid = append(invalid, fmt.Sprintf("%s=%q harus true atau false", key, strings.TrimSpace(get(key))))
			return def
		}
	}

	hostname, _ := os.Hostname()
	cfg := Config{
		DatabaseURL:            strings.TrimRight(strings.TrimSpace(get("FIREBASE_DATABASE_URL")), "/"),
		APIKey:                 strings.TrimSpace(get("FIREBASE_API_KEY")),
		AgentEmail:             strings.TrimSpace(get("AGENT_EMAIL")),
		AgentPassword:          get("AGENT_PASSWORD"),
		OwnerUID:               strings.TrimSpace(get("OWNER_UID")),
		NodeID:                 strings.TrimSpace(get("NODE_ID")),
		NodeName:               strings.TrimSpace(get("NODE_NAME")),
		IntervalSeconds:        getInt("INTERVAL_SECONDS", 30),
		HistoryIntervalSeconds: getInt("HISTORY_INTERVAL_SECONDS", 300),
		HistoryRetentionDays:   getInt("HISTORY_RETENTION_DAYS", 7),
		AlertDiskPercent:       getFloat("ALERT_DISK_PERCENT", 85),
		AlertMemPercent:        getFloat("ALERT_MEM_PERCENT", 90),
		AlertCPUPercent:        getFloat("ALERT_CPU_PERCENT", 90),
		PushOnResolve:          getBool("PUSH_ON_RESOLVE", true),
		FCMServiceAccountFile:  strings.TrimSpace(get("FCM_SERVICE_ACCOUNT_FILE")),
		AlertWebhookURL:        strings.TrimSpace(get("ALERT_WEBHOOK_URL")),
		DockerSocket:           strings.TrimSpace(get("DOCKER_SOCKET")),
		DiskPath:               strings.TrimSpace(get("DISK_PATH")),
		CommandPollSeconds:     getInt("COMMAND_POLL_SECONDS", 5),
		CommandTTLSeconds:      getInt("COMMAND_TTL_SECONDS", 120),
		RestartTimeoutSeconds:  getInt("RESTART_TIMEOUT_SECONDS", 10),
		AllowContainerRestart:  getBool("ALLOW_CONTAINER_RESTART", true),
		invalid:                invalid,
	}
	if cfg.NodeName == "" {
		cfg.NodeName = hostname
	}
	if cfg.DockerSocket == "" {
		cfg.DockerSocket = "/var/run/docker.sock"
	}
	if cfg.DiskPath == "" {
		cfg.DiskPath = "/"
	}
	return cfg
}

// isPlaceholderValue mendeteksi nilai contoh dari .env.example yang
// belum diganti, agar agent menolak start dengan pesan yang jelas
// alih-alih gagal login dengan error Firebase yang membingungkan.
func isPlaceholderValue(v string) bool {
	lower := strings.ToLower(v)
	for _, marker := range []string{"ganti", "contoh", "example", "placeholder", "change-me", "changeme"} {
		if strings.Contains(lower, marker) {
			return true
		}
	}
	return false
}

// validRTDBKey memeriksa apakah s boleh menjadi satu segmen path RTDB
// (tidak boleh mengandung . $ # [ ] / atau karakter kontrol).
func validRTDBKey(s string) bool {
	if s == "" {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return false
		}
		switch r {
		case '.', '$', '#', '[', ']', '/':
			return false
		}
	}
	return true
}

// validate memeriksa konfigurasi. needFirebase=false untuk mode
// --once (hanya mencetak JSON lokal, jadi kredensial Firebase tidak
// wajib). Pesan error Bahasa Indonesia dan tidak memuat secret.
func (c *Config) validate(needFirebase bool) error {
	if len(c.invalid) > 0 {
		return fmt.Errorf("%s", strings.Join(c.invalid, "; "))
	}
	if c.IntervalSeconds < 5 {
		// Minimum 5 detik agar tidak membanjiri RTDB (kuota Spark).
		c.IntervalSeconds = 5
	}
	if c.HistoryIntervalSeconds < c.IntervalSeconds {
		c.HistoryIntervalSeconds = c.IntervalSeconds
	}
	if c.CommandPollSeconds < 1 {
		return fmt.Errorf("COMMAND_POLL_SECONDS harus minimal 1, bukan %d", c.CommandPollSeconds)
	}
	if c.CommandTTLSeconds < 1 {
		return fmt.Errorf("COMMAND_TTL_SECONDS harus minimal 1, bukan %d", c.CommandTTLSeconds)
	}
	if c.RestartTimeoutSeconds < 0 {
		return fmt.Errorf("RESTART_TIMEOUT_SECONDS tidak boleh negatif, bukan %d", c.RestartTimeoutSeconds)
	}
	if c.HistoryRetentionDays < 1 {
		return fmt.Errorf("HISTORY_RETENTION_DAYS harus minimal 1, bukan %d", c.HistoryRetentionDays)
	}
	for _, th := range []struct {
		name  string
		value float64
	}{
		{"ALERT_DISK_PERCENT", c.AlertDiskPercent},
		{"ALERT_MEM_PERCENT", c.AlertMemPercent},
		{"ALERT_CPU_PERCENT", c.AlertCPUPercent},
	} {
		if th.value <= 0 || th.value > 100 {
			return fmt.Errorf("%s harus di antara 0 dan 100, bukan %v", th.name, th.value)
		}
	}
	if c.AlertWebhookURL != "" {
		u, err := url.Parse(c.AlertWebhookURL)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
			return fmt.Errorf("ALERT_WEBHOOK_URL tidak valid (harus diawali http:// atau https://)")
		}
	}
	if !needFirebase {
		return nil
	}
	if c.DatabaseURL == "" || isPlaceholderValue(c.DatabaseURL) {
		return fmt.Errorf("FIREBASE_DATABASE_URL belum diisi (contoh: FIREBASE_DATABASE_URL=https://proyek-anda-default-rtdb.asia-southeast1.firebasedatabase.app)")
	}
	u, err := url.Parse(c.DatabaseURL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return fmt.Errorf("FIREBASE_DATABASE_URL tidak valid: %q (harus diawali https:// dan tanpa path tambahan)", c.DatabaseURL)
	}
	if c.APIKey == "" || isPlaceholderValue(c.APIKey) {
		return fmt.Errorf("FIREBASE_API_KEY belum diisi (Web API key dari Firebase Console > Project settings)")
	}
	if c.AgentEmail == "" || isPlaceholderValue(c.AgentEmail) {
		return fmt.Errorf("AGENT_EMAIL belum diisi (email akun Firebase Auth khusus agent ini)")
	}
	if !strings.Contains(c.AgentEmail, "@") {
		return fmt.Errorf("AGENT_EMAIL tidak valid: %q (harus alamat email akun agent)", c.AgentEmail)
	}
	if c.AgentPassword == "" || isPlaceholderValue(c.AgentPassword) {
		return fmt.Errorf("AGENT_PASSWORD belum diisi (password akun Firebase Auth khusus agent ini)")
	}
	if c.OwnerUID == "" || isPlaceholderValue(c.OwnerUID) {
		return fmt.Errorf("OWNER_UID belum diisi (uid akun pemilik yang login di aplikasi, dari Firebase Console > Authentication)")
	}
	if !validRTDBKey(c.OwnerUID) {
		return fmt.Errorf("OWNER_UID tidak valid (tidak boleh mengandung . $ # [ ] /)")
	}
	if c.NodeID == "" || isPlaceholderValue(c.NodeID) {
		return fmt.Errorf("NODE_ID belum diisi (id node ini di database, contoh: NODE_ID=vps-utama)")
	}
	if !validRTDBKey(c.NodeID) {
		return fmt.Errorf("NODE_ID tidak valid: %q (pakai huruf/angka/-/_ saja, tanpa . $ # [ ] /)", c.NodeID)
	}
	return nil
}
