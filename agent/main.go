// Agent monitoring VPS + Docker tanpa server sendiri.
//
// Agent ini berjalan di tiap VPS, mengambil metrik host dari /proc
// dan daftar container dari Docker Engine API (unix socket), lalu:
//
//   - login ke Firebase Auth sebagai akun khusus agent,
//   - menulis latest/history/alerts ke Firebase Realtime Database
//     di bawah users/{OWNER_UID}/nodes/{NODE_ID},
//   - mengevaluasi alert secara lokal dan mengirim push FCM
//     langsung dari VPS (service account tinggal di VPS) saat alert
//     berubah, plus webhook opsional,
//   - mem-polling perintah restart container dari aplikasi
//     (users/{OWNER_UID}/nodes/{NODE_ID}/commands) dan menjalankan
//     restart Docker saja — tanpa stop/remove/exec — kecuali
//     ALLOW_CONTAINER_RESTART=false (agent read-only).
//
// Tidak ada server monitoring dan tidak ada Cloud Function. Bila VPS
// mati total, tidak ada push offline; aplikasi menampilkan node basi
// dari ts latest terakhir.
//
// Mode:
//   - tanpa flag: jalan berkala sesuai INTERVAL_SECONDS
//   - --once: cetak JSON metrik (bentuk latest) ke stdout lalu
//     keluar; tidak butuh konfigurasi Firebase
//   - --demo: tulis metrik + container palsu ke RTDB (satu container
//     exited, untuk mencoba aplikasi/alert)
//   - --once --demo: cetak JSON demo ke stdout lalu keluar
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	log.SetFlags(log.LstdFlags)
	once := flag.Bool("once", false, "cetak JSON metrik ke stdout lalu keluar (tidak butuh konfigurasi Firebase)")
	demo := flag.Bool("demo", false, "tulis metrik + container palsu ke RTDB (tetap butuh konfigurasi Firebase, kecuali digabung --once)")
	flag.Usage = func() {
		fmt.Fprintf(os.Stderr, "Penggunaan: %s [--once] [--demo]\n\n", os.Args[0])
		fmt.Fprintln(os.Stderr, "Agent monitoring VPS + Docker (Firebase RTDB + FCM, tanpa server sendiri).")
		fmt.Fprintln(os.Stderr, "Konfigurasi lewat environment atau file .env di direktori kerja (lihat .env.example):")
		fmt.Fprintln(os.Stderr, "  FIREBASE_DATABASE_URL  URL Realtime Database (wajib kecuali --once)")
		fmt.Fprintln(os.Stderr, "  FIREBASE_API_KEY       Web API key proyek Firebase (wajib kecuali --once)")
		fmt.Fprintln(os.Stderr, "  AGENT_EMAIL            email akun Firebase Auth khusus agent ini (wajib kecuali --once)")
		fmt.Fprintln(os.Stderr, "  AGENT_PASSWORD         password akun agent (wajib kecuali --once)")
		fmt.Fprintln(os.Stderr, "  OWNER_UID              uid akun pemilik di aplikasi (wajib kecuali --once)")
		fmt.Fprintln(os.Stderr, "  NODE_ID                id node ini di database, mis. vps-utama (wajib kecuali --once)")
		fmt.Fprintln(os.Stderr, "  NODE_NAME              nama node (default: hostname)")
		fmt.Fprintln(os.Stderr, "  INTERVAL_SECONDS       jeda siklus dalam detik (default 30, minimum 5)")
		fmt.Fprintln(os.Stderr, "  HISTORY_INTERVAL_SECONDS  jeda titik history (default 300)")
		fmt.Fprintln(os.Stderr, "  HISTORY_RETENTION_DAYS    retensi history + alert pulih (default 7)")
		fmt.Fprintln(os.Stderr, "  ALERT_DISK_PERCENT / ALERT_MEM_PERCENT / ALERT_CPU_PERCENT  ambang alert (default 85/90/90)")
		fmt.Fprintln(os.Stderr, "  FCM_SERVICE_ACCOUNT_FILE  path service account Firebase untuk push (opsional)")
		fmt.Fprintln(os.Stderr, "  PUSH_ON_RESOLVE        push juga saat alert pulih (default true)")
		fmt.Fprintln(os.Stderr, "  ALERT_WEBHOOK_URL      webhook transisi alert (opsional)")
		fmt.Fprintln(os.Stderr, "  DOCKER_SOCKET          path socket Docker (default /var/run/docker.sock)")
		fmt.Fprintln(os.Stderr, "  ALLOW_CONTAINER_RESTART  izinkan perintah restart container dari aplikasi (default true)")
		fmt.Fprintln(os.Stderr, "  COMMAND_POLL_SECONDS   jeda polling perintah restart, detik (default 5)")
		fmt.Fprintln(os.Stderr, "  COMMAND_TTL_SECONDS    umur maks perintah restart sebelum kedaluwarsa, detik (default 120)")
		fmt.Fprintln(os.Stderr, "  RESTART_TIMEOUT_SECONDS  timeout stop saat restart container, detik (default 10)")
		fmt.Fprintln(os.Stderr, "  DISK_PATH              path filesystem yang dipantau disk-nya (default /)")
		fmt.Fprintln(os.Stderr, "\nFlag:")
		flag.PrintDefaults()
	}
	flag.Parse()

	cfg := loadConfig()
	if err := cfg.validate(!*once); err != nil {
		log.Fatalf("konfigurasi tidak valid: %v", err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	docker := newDockerClient(cfg.DockerSocket)
	collect := makeCollector(cfg, *demo, docker)

	if *once {
		if err := printOnce(os.Stdout, collect(ctx), time.Now()); err != nil {
			log.Fatalf("gagal mencetak JSON: %v", err)
		}
		return
	}

	log.Printf("agent mulai: node=%q node_id=%s database=%s interval=%ds history=%ds retensi=%dhari docker_socket=%s disk_path=%s demo=%v restart_container=%v polling_perintah=%ds config=%s",
		cfg.NodeName, cfg.NodeID, cfg.DatabaseURL, cfg.IntervalSeconds,
		cfg.HistoryIntervalSeconds, cfg.HistoryRetentionDays,
		cfg.DockerSocket, cfg.DiskPath, *demo, cfg.AllowContainerRestart,
		cfg.CommandPollSeconds, cfg.SumberConfig)

	fb := newFirebaseClient(cfg)
	fcm := initFCM(cfg)
	runner := newRunner(cfg, fb, fcm, collect)
	runner.configureCommands(docker, *demo)
	runner.run(ctx)
}

// printOnce mencetak satu sampel dalam bentuk latest (ts epoch
// millis lokal) tanpa menyentuh Firebase sama sekali.
func printOnce(w io.Writer, sample Sample, now time.Time) error {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	return enc.Encode(sample.latest(now.UnixMilli()))
}

// makeCollector mengembalikan fungsi pengambil sampel: metrik asli
// (host + Docker) atau metrik demo.
func makeCollector(cfg Config, demo bool, docker *dockerClient) func(ctx context.Context) Sample {
	if demo {
		return func(ctx context.Context) Sample {
			return demoSample(time.Now())
		}
	}
	host := newCollector(cfg)
	return func(ctx context.Context) Sample {
		sample := host.collect(time.Now())
		containers, err := docker.listContainers(ctx, sample.MemTotalBytes)
		if err != nil {
			// Docker tidak ada/error bukan alasan berhenti: tetap
			// tulis metrik host dengan docker_available=false.
			log.Printf("docker tidak terjangkau (%v); melanjutkan dengan metrik host saja", err)
			sample.DockerAvailable = false
			sample.Containers = []Container{}
			return sample
		}
		sample.DockerAvailable = true
		sample.Containers = containers
		return sample
	}
}
