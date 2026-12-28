package main

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"time"
)

// Runner menjalankan siklus agent: ambil sampel, tulis latest ke
// RTDB, tulis history berkala, evaluasi alert + push/webhook saat
// transisi, polling perintah notifikasi uji, dan pruning data lama.
// Perintah restart container dipolling goroutine terpisah (lihat
// commands.go) agar tidak mengganggu siklus metrik; restart yang
// selesai memicu satu siklus segera lewat wakeLatest.
//
// Kegagalan satu langkah (jaringan, rules, FCM) dicatat di log dan
// tidak menghentikan langkah lain maupun siklus berikutnya; agent
// monitoring tidak boleh mati hanya karena Firebase sesaat error.

const (
	// Pruning dijalankan berkala, bukan tiap siklus.
	pruneInterval = time.Hour
	// Batas penghapusan per siklus pruning (multi-path PATCH).
	pruneBatchLimit = 500
	// Perintah notifikasi uji yang lebih tua dari ini dianggap basi
	// (agent sempat offline) dan dibuang tanpa mengirim push.
	testPushMaxAge = 10 * time.Minute
)

type runner struct {
	cfg     Config
	fb      *firebaseClient
	fcm     *fcmClient // nil = push nonaktif
	engine  *alertEngine
	collect func(ctx context.Context) Sample
	now     func() time.Time
	webhook *http.Client

	// Perintah restart container (commands.go). docker/demo diisi
	// configureCommands dari main; processor dibuat malas agar test
	// siklus metrik tidak ikut mem-polling perintah.
	docker     *dockerClient
	demo       bool
	commands   *commandProcessor
	wakeLatest chan struct{}

	metaWritten bool
	lastHistory time.Time
	lastPrune   time.Time
	lastWebhook map[string]time.Time
	loggedUID   string
	cycleCount  int
}

func newRunner(cfg Config, fb *firebaseClient, fcm *fcmClient,
	collect func(ctx context.Context) Sample) *runner {
	return &runner{
		cfg:         cfg,
		fb:          fb,
		fcm:         fcm,
		engine:      newAlertEngine(cfg),
		collect:     collect,
		now:         time.Now,
		webhook:     &http.Client{Timeout: webhookTimeout},
		lastWebhook: map[string]time.Time{},
		wakeLatest:  make(chan struct{}, 1),
	}
}

// configureCommands memasang klien Docker (yang sama dengan pengambil
// sampel) dan mode demo untuk perintah restart container.
func (r *runner) configureCommands(docker *dockerClient, demo bool) {
	r.docker = docker
	r.demo = demo
	r.commands = nil
}

// commandProcessor mengembalikan processor perintah restart,
// membuatnya pada pemakaian pertama. Restart yang selesai "done"
// memberi sinyal non-blocking ke wakeLatest agar siklus metrik
// berikutnya berjalan segera (latest cepat segar di aplikasi);
// sinyal yang menumpuk digabung menjadi satu siklus.
func (r *runner) commandProcessor() *commandProcessor {
	if r.commands == nil {
		r.commands = newCommandProcessor(r.cfg, r.fb, r.docker, r.demo, r.now,
			func() {
				select {
				case r.wakeLatest <- struct{}{}:
				default:
				}
			})
	}
	return r.commands
}

// run menjalankan siklus pertama segera, lalu mengikuti ticker
// sampai ctx dibatalkan (SIGINT/SIGTERM). Polling perintah restart
// berjalan di goroutine sendiri dengan ticker
// COMMAND_POLL_SECONDS; restart yang selesai membangunkan siklus
// metrik segera lewat wakeLatest. Saat shutdown, perintah yang
// sedang berjalan diselesaikan dulu (terbatas timeout restart)
// agar status akhirnya tertulis, baru run kembali.
func (r *runner) run(ctx context.Context) {
	commandsDone := make(chan struct{})
	go func() {
		defer close(commandsDone)
		r.commandProcessor().run(ctx)
	}()
	ticker := time.NewTicker(time.Duration(r.cfg.IntervalSeconds) * time.Second)
	defer ticker.Stop()
	for {
		r.cycle(ctx)
		select {
		case <-ctx.Done():
			<-commandsDone
			log.Printf("agent berhenti (sinyal shutdown diterima)")
			return
		case <-ticker.C:
		case <-r.wakeLatest:
			// Restart baru selesai: kirim latest segar sekarang,
			// jangan menunggu ticker siklus berikutnya.
			ticker.Reset(time.Duration(r.cfg.IntervalSeconds) * time.Second)
		}
	}
}

// cycle menjalankan satu siklus penuh.
func (r *runner) cycle(ctx context.Context) {
	r.cycleCount++
	now := r.now()
	sample := r.collect(ctx)

	agentUID, err := r.fb.ensureToken(ctx, false)
	if err != nil {
		log.Printf("siklus gagal: %v (cpu=%.1f%% ram=%.1f%% disk=%.1f%%); dicoba lagi siklus berikutnya",
			err, sample.CPUPercent, sample.MemPercent, sample.DiskPercent)
		return
	}
	if agentUID != r.loggedUID {
		r.loggedUID = agentUID
		log.Printf("login Firebase sebagai agent uid=%s node=%s owner=%s", agentUID, r.cfg.NodeID, r.cfg.OwnerUID)
	}

	if !r.metaWritten {
		if err := r.writeMeta(ctx, agentUID, now); err != nil {
			log.Printf("menulis meta node gagal: %v", err)
		} else {
			r.metaWritten = true
		}
	}

	latestErr := r.fb.put(ctx, r.fb.latestPath(),
		sample.latest(map[string]string{".sv": "timestamp"}))
	if latestErr != nil {
		log.Printf("menulis latest ke RTDB gagal: %v", latestErr)
	}

	historyWritten := false
	if r.lastHistory.IsZero() ||
		now.Sub(r.lastHistory) >= time.Duration(r.cfg.HistoryIntervalSeconds)*time.Second {
		key := strconv.FormatInt(now.UnixMilli(), 10)
		if err := r.fb.put(ctx, r.fb.historyPath()+"/"+key, sample.history()); err != nil {
			log.Printf("menulis history ke RTDB gagal: %v", err)
		} else {
			r.lastHistory = now
			historyWritten = true
		}
	}

	transitions := r.evaluateAlerts(ctx, sample, now)
	r.pollTestPush(ctx, now)

	if r.lastPrune.IsZero() || now.Sub(r.lastPrune) >= pruneInterval {
		if remaining := r.prune(ctx, now); !remaining {
			r.lastPrune = now
		}
		// Bila masih ada sisa di atas batas batch, pruning diulang
		// siklus berikutnya, bukan menunggu sejam.
	}

	log.Printf("siklus %d: cpu=%.1f%% ram=%.1f%% disk=%.1f%% container=%d docker=%v latest=%s history=%v alert_aktif=%d transisi=%d",
		r.cycleCount, sample.CPUPercent, sample.MemPercent, sample.DiskPercent,
		len(sample.Containers), sample.DockerAvailable,
		map[bool]string{true: "gagal", false: "ok"}[latestErr != nil],
		historyWritten, r.engine.activeCount(), len(transitions))
}

// writeMeta memastikan meta node ada dan mutakhir. created_at yang
// sudah ada dipertahankan; agent_uid selalu uid agent ini.
func (r *runner) writeMeta(ctx context.Context, agentUID string, now time.Time) error {
	var existing nodeMeta
	found, err := r.fb.get(ctx, r.fb.metaPath(), nil, &existing)
	if err != nil {
		return err
	}
	if !found {
		return r.fb.put(ctx, r.fb.metaPath(), nodeMeta{
			Name:      r.cfg.NodeName,
			AgentUID:  agentUID,
			CreatedAt: now.UnixMilli(),
		})
	}
	if existing.Name == r.cfg.NodeName && existing.AgentUID == agentUID {
		return nil
	}
	// PATCH agar created_at tidak tertimpa.
	return r.fb.patch(ctx, r.fb.metaPath(), map[string]any{
		"name":      r.cfg.NodeName,
		"agent_uid": agentUID,
	})
}

// evaluateAlerts men-seed state dari RTDB bila belum, mengevaluasi
// sampel, menulis transisi, lalu mengirim push/webhook satu kali
// per transisi yang berhasil ditulis.
func (r *runner) evaluateAlerts(ctx context.Context, sample Sample, now time.Time) []alertTransition {
	if !r.engine.seeded {
		records := map[string]alertRecord{}
		if _, err := r.fb.get(ctx, r.fb.alertsPath(), nil, &records); err != nil {
			// Tanpa state awal, alert lama bisa dianggap baru dan
			// push terkirim ulang. Lewati evaluasi siklus ini.
			log.Printf("membaca alerts awal dari RTDB gagal: %v (evaluasi alert dilewati siklus ini)", err)
			return nil
		}
		r.engine.seed(records)
		log.Printf("state alert awal dimuat dari RTDB: %d alert aktif", r.engine.activeCount())
	}

	transitions := r.engine.evaluate(sample, now)
	var written []alertTransition
	for _, tr := range transitions {
		if tr.Resolved {
			// Mobile mungkin sudah meng-ack alert ini setelah agent
			// men-seed state awal; pertahankan acked_at (dan since)
			// terkini dari RTDB agar tidak tertimpa.
			var current alertRecord
			if found, err := r.fb.get(ctx, r.fb.alertsPath()+"/"+tr.Key, nil, &current); err == nil && found {
				tr.Record.AckedAt = current.AckedAt
				if current.Since > 0 {
					tr.Record.Since = current.Since
				}
			}
		}
		if err := r.fb.put(ctx, r.fb.alertsPath()+"/"+tr.Key, tr.Record); err != nil {
			log.Printf("menulis alert %s ke RTDB gagal: %v (dicoba lagi siklus berikutnya)", tr.Key, err)
			r.engine.revert(tr)
			continue
		}
		if tr.Resolved {
			log.Printf("alert pulih: %s", tr.Record.Title)
		} else {
			log.Printf("alert aktif: %s — %s", tr.Record.Title, tr.Record.Message)
		}
		written = append(written, tr)
	}
	if len(written) > 0 {
		r.notifyTransitions(ctx, written, now)
	}
	return written
}

// notifyTransitions mengirim push FCM (bila aktif) dan webhook
// (bila dikonfigurasi) untuk transisi yang sudah tertulis di RTDB.
func (r *runner) notifyTransitions(ctx context.Context, transitions []alertTransition, now time.Time) {
	if r.cfg.AlertWebhookURL != "" {
		for _, tr := range transitions {
			if last, ok := r.lastWebhook[tr.Key]; ok && now.Sub(last) < webhookCooldown {
				continue
			}
			r.lastWebhook[tr.Key] = now
			sendWebhook(ctx, r.webhook, r.cfg, tr)
		}
	}
	if r.fcm == nil {
		return
	}
	var notifications []pushNotification
	for _, tr := range transitions {
		if tr.Resolved && !r.cfg.PushOnResolve {
			continue
		}
		notifications = append(notifications, alertPushNotification(r.cfg, tr))
	}
	if len(notifications) == 0 {
		return
	}
	devices, err := r.readDevices(ctx)
	if err != nil {
		log.Printf("membaca devices dari RTDB gagal, push alert tidak terkirim: %v", err)
		return
	}
	if len(devices) == 0 {
		log.Printf("push alert tidak terkirim: belum ada device terdaftar di RTDB")
		return
	}
	pushCtx, cancel := context.WithTimeout(ctx, pushSendTimeout)
	defer cancel()
	for _, notif := range notifications {
		sent, failed := sendToDevices(pushCtx, r.fb, r.fcm, devices, notif)
		log.Printf("push alert %q terkirim ke %d device, gagal %d", notif.Title, sent, failed)
	}
}

func (r *runner) readDevices(ctx context.Context) (map[string]deviceRecord, error) {
	devices := map[string]deviceRecord{}
	_, err := r.fb.get(ctx, r.fb.devicesPath(), nil, &devices)
	return devices, err
}

// pollTestPush memeriksa perintah notifikasi uji dari aplikasi.
// Perintah diklaim dengan DELETE bersyarat ETag sebelum push
// dikirim, agar bila beberapa agent node berjalan untuk owner yang
// sama hanya satu yang mengirim notifikasi uji.
func (r *runner) pollTestPush(ctx context.Context, now time.Time) {
	var cmd testPushCommand
	found, etag, err := r.fb.getWithETag(ctx, r.fb.testPushPath(), &cmd)
	if err != nil {
		log.Printf("memeriksa perintah notifikasi uji gagal: %v", err)
		return
	}
	if !found {
		return
	}
	claimed, err := r.fb.deleteIfMatch(ctx, r.fb.testPushPath(), etag)
	if err != nil {
		log.Printf("mengklaim perintah notifikasi uji gagal: %v", err)
		return
	}
	if !claimed {
		return // agent node lain sudah mengklaimnya
	}
	if cmd.RequestedAt > 0 && now.UnixMilli()-cmd.RequestedAt > testPushMaxAge.Milliseconds() {
		log.Printf("perintah notifikasi uji sudah basi (diminta %s lalu), dibuang tanpa mengirim push",
			now.Sub(time.UnixMilli(cmd.RequestedAt)).Round(time.Second))
		return
	}
	if r.fcm == nil {
		log.Printf("perintah notifikasi uji diterima tetapi push FCM nonaktif di agent ini (FCM_SERVICE_ACCOUNT_FILE kosong/rusak), notifikasi tidak terkirim")
		return
	}
	devices, err := r.readDevices(ctx)
	if err != nil {
		log.Printf("membaca devices dari RTDB gagal, notifikasi uji tidak terkirim: %v", err)
		return
	}
	if len(devices) == 0 {
		log.Printf("notifikasi uji tidak terkirim: belum ada device terdaftar di RTDB")
		return
	}
	pushCtx, cancel := context.WithTimeout(ctx, pushSendTimeout)
	defer cancel()
	sent, failed := sendToDevices(pushCtx, r.fb, r.fcm, devices, testPushNotification(r.cfg))
	log.Printf("notifikasi uji terkirim ke %d device, gagal %d", sent, failed)
}

// prune menghapus history dan alert pulih yang melewati retensi,
// memakai satu multi-path PATCH berisi null di level node, dibatasi
// pruneBatchLimit penghapusan per siklus. Mengembalikan true bila
// masih ada sisa yang harus dipruning siklus berikutnya.
func (r *runner) prune(ctx context.Context, now time.Time) (remaining bool) {
	cutoff := now.Add(-time.Duration(r.cfg.HistoryRetentionDays) * 24 * time.Hour)
	cutoffMillis := cutoff.UnixMilli()
	updates := map[string]any{}

	// History: cukup baca kuncinya saja (shallow), jangan unduh isinya.
	keys := map[string]bool{}
	if _, err := r.fb.get(ctx, r.fb.historyPath(),
		url.Values{"shallow": {"true"}}, &keys); err != nil {
		log.Printf("pruning: membaca kunci history gagal: %v", err)
	} else {
		var old []int64
		for key := range keys {
			if ts, err := strconv.ParseInt(key, 10, 64); err == nil && ts < cutoffMillis {
				old = append(old, ts)
			}
		}
		sort.Slice(old, func(i, j int) bool { return old[i] < old[j] })
		for _, ts := range old {
			if len(updates) >= pruneBatchLimit {
				remaining = true
				break
			}
			updates[fmt.Sprintf("history/%d", ts)] = nil
		}
	}

	// Alerts: hanya yang sudah pulih dan resolved_at melewati
	// retensi. Alert aktif tidak pernah dipruning.
	if len(updates) < pruneBatchLimit {
		records := map[string]alertRecord{}
		if _, err := r.fb.get(ctx, r.fb.alertsPath(), nil, &records); err != nil {
			log.Printf("pruning: membaca alerts gagal: %v", err)
		} else {
			var oldKeys []string
			for key, rec := range records {
				if !rec.Active && rec.ResolvedAt > 0 && rec.ResolvedAt < cutoffMillis {
					oldKeys = append(oldKeys, key)
				}
			}
			sort.Strings(oldKeys)
			for _, key := range oldKeys {
				if len(updates) >= pruneBatchLimit {
					remaining = true
					break
				}
				updates["alerts/"+key] = nil
			}
		}
	} else {
		remaining = true
	}

	if len(updates) == 0 {
		return remaining
	}
	if err := r.fb.patch(ctx, r.fb.nodePath(), updates); err != nil {
		log.Printf("pruning: menghapus %d data lama gagal: %v", len(updates), err)
		return true
	}
	log.Printf("pruning: %d data lama (history/alert pulih > %d hari) dihapus", len(updates), r.cfg.HistoryRetentionDays)
	return remaining
}
