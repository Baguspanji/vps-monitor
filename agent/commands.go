package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"sort"
	"strings"
	"sync"
	"time"
)

// Perintah restart container dari aplikasi mobile.
//
// Alur (tetap RTDB Spark, tanpa server/Cloud Function):
//
//   - Mobile (owner terautentikasi) menulis
//     users/{ownerUid}/nodes/{nodeId}/commands/{commandId} dengan
//     {action:"restart", container_id, container_name, requested_at
//     (server timestamp ms), status:"pending"}.
//   - Agent polling commands node-nya sendiri tiap
//     COMMAND_POLL_SECONDS di goroutine terpisah dari siklus metrik,
//     jadi restart yang lambat tidak menunda penulisan latest.
//   - Perintah pending yang lebih tua dari COMMAND_TTL_SECONDS
//     ditandai "expired" dan tidak dieksekusi. Perintah yang akan
//     dieksekusi ditandai "running" + claimed_at lebih dulu.
//   - Sebelum restart, container di-inspect dan Id (prefix boleh)
//     serta nama (bila perintah menyebut container_name) dicocokkan,
//     agar agent tidak me-restart container sembarangan. Eksekusi
//     hanya POST /containers/{id}/restart — tidak ada stop, remove,
//     atau exec. Hasil akhir selalu ditulis balik sebagai status
//     done/failed/expired + result_message + completed_at (server
//     timestamp).
//   - ALLOW_CONTAINER_RESTART=false membuat agent read-only:
//     perintah ditolak "failed" dengan pesan jelas.
//   - Setelah restart "done", siklus metrik dipicu segera agar
//     latest di aplikasi cepat segar.
//   - Riwayat perintah selesai dipangkas: simpan 20 terakhir dan
//     maks 7 hari. Pending/running tidak pernah dipangkas.

const (
	commandStatusPending = "pending"
	commandStatusRunning = "running"
	commandStatusDone    = "done"
	commandStatusFailed  = "failed"
	commandStatusExpired = "expired"

	// Riwayat perintah selesai yang disimpan di RTDB.
	commandHistoryKeep    = 20
	commandHistoryMaxAge  = 7 * 24 * time.Hour
	commandWriteTimeout   = 15 * time.Second
	commandStaleRunMargin = 2 * time.Minute
)

// containerRestarter mengeksekusi satu restart yang sudah lolos
// validasi dasar (action, TTL, izin). Implementasi nyata bicara ke
// Docker; implementasi demo mensimulasikan container demo.
type containerRestarter interface {
	restart(ctx context.Context, cmd containerCommand, timeoutSeconds int) (string, error)
}

// dockerRestarter me-restart container sungguhan lewat unix socket,
// setelah inspect + pencocokan Id/nama.
type dockerRestarter struct {
	docker *dockerClient
}

func (r dockerRestarter) restart(ctx context.Context, cmd containerCommand, timeoutSeconds int) (string, error) {
	inspect, err := r.docker.inspectContainer(ctx, cmd.ContainerID)
	if err != nil {
		if errors.Is(err, errContainerNotFound) {
			return "", fmt.Errorf("container %s tidak ditemukan di Docker (mungkin sudah dihapus); restart dibatalkan",
				commandTargetLabel(cmd))
		}
		return "", fmt.Errorf("memeriksa container %s ke Docker gagal: %w",
			commandTargetLabel(cmd), err)
	}
	if err := matchInspectedContainer(cmd, inspect.ID, inspect.Name); err != nil {
		return "", err
	}
	// Restart memakai Id penuh hasil inspect, bukan prefix dari
	// perintah, agar targetnya tidak ambigu.
	targetID := inspect.ID
	if targetID == "" {
		targetID = cmd.ContainerID
	}
	name := strings.TrimPrefix(inspect.Name, "/")
	if name == "" {
		name = cmd.ContainerName
	}
	log.Printf("[command] menjalankan restart container %s (id %s, timeout %ds)",
		name, shortContainerID(targetID), timeoutSeconds)
	if err := r.docker.restartContainer(ctx, targetID, timeoutSeconds); err != nil {
		if errors.Is(err, errContainerNotFound) {
			return "", fmt.Errorf("container %s tidak ditemukan di Docker saat restart (mungkin sudah dihapus)",
				commandTargetLabel(cmd))
		}
		return "", fmt.Errorf("Docker gagal me-restart container %s: %w",
			commandTargetLabel(cmd), err)
	}
	return fmt.Sprintf("Container %s berhasil di-restart.", name), nil
}

// demoRestarter mensimulasikan restart untuk mode --demo: hanya
// container demo yang dikenal, tidak ada Docker yang disentuh.
type demoRestarter struct {
	now func() time.Time
}

func (r demoRestarter) restart(ctx context.Context, cmd containerCommand, timeoutSeconds int) (string, error) {
	now := time.Now()
	if r.now != nil {
		now = r.now()
	}
	for _, c := range demoSample(now).Containers {
		if err := matchInspectedContainer(cmd, c.ID, c.Name); err == nil {
			log.Printf("[command] demo: mensimulasikan restart container %s (id %s)",
				c.Name, shortContainerID(c.ID))
			return fmt.Sprintf("Demo: container %s disimulasikan di-restart (mode --demo, tidak ada container sungguhan yang di-restart).", c.Name), nil
		}
	}
	return "", fmt.Errorf("container %s tidak ditemukan di data demo; restart dibatalkan",
		commandTargetLabel(cmd))
}

// matchInspectedContainer memastikan container hasil inspect memang
// yang diminta perintah: container_id harus prefix (atau sama
// persis) dengan Id hasil inspect, dan bila perintah menyebut
// container_name, nama hasil inspect harus sama.
func matchInspectedContainer(cmd containerCommand, inspectedID, inspectedName string) error {
	wantID := strings.ToLower(strings.TrimSpace(cmd.ContainerID))
	gotID := strings.ToLower(strings.TrimSpace(inspectedID))
	if wantID == "" || gotID == "" || !strings.HasPrefix(gotID, wantID) {
		return fmt.Errorf("id container hasil inspect (%s) tidak cocok dengan perintah (%s); restart dibatalkan",
			shortContainerID(inspectedID), shortContainerID(cmd.ContainerID))
	}
	if wantName := strings.TrimPrefix(strings.TrimSpace(cmd.ContainerName), "/"); wantName != "" {
		gotName := strings.TrimPrefix(strings.TrimSpace(inspectedName), "/")
		if gotName != wantName {
			return fmt.Errorf("nama container hasil inspect (%q) tidak cocok dengan perintah (%q); restart dibatalkan",
				gotName, wantName)
		}
	}
	return nil
}

func shortContainerID(id string) string {
	id = strings.TrimSpace(id)
	if len(id) > 12 {
		return id[:12]
	}
	return id
}

// commandTargetLabel adalah label container untuk log/pesan hasil:
// nama bila ada, selain itu id pendek. Bukan secret.
func commandTargetLabel(cmd containerCommand) string {
	if name := strings.TrimSpace(cmd.ContainerName); name != "" {
		return fmt.Sprintf("%s (%s)", name, shortContainerID(cmd.ContainerID))
	}
	return shortContainerID(cmd.ContainerID)
}

// commandProcessor mem-polling dan mengeksekusi perintah restart
// node ini. mu memastikan satu perintah berjalan pada satu waktu
// per agent, juga bila pollOnce dipanggil bersamaan.
type commandProcessor struct {
	cfg       Config
	fb        *firebaseClient
	restarter containerRestarter
	now       func() time.Time
	// onRestartDone dipanggil (non-blocking di sisi pemanggil)
	// setelah restart selesai "done" agar latest segera dikirim.
	onRestartDone func()

	mu sync.Mutex
}

func newCommandProcessor(cfg Config, fb *firebaseClient, docker *dockerClient, demo bool,
	now func() time.Time, onRestartDone func()) *commandProcessor {
	if now == nil {
		now = time.Now
	}
	var restarter containerRestarter
	if demo {
		restarter = demoRestarter{now: now}
	} else {
		if docker == nil {
			docker = newDockerClient(cfg.DockerSocket)
		}
		restarter = dockerRestarter{docker: docker}
	}
	return &commandProcessor{
		cfg:           cfg,
		fb:            fb,
		restarter:     restarter,
		now:           now,
		onRestartDone: onRestartDone,
	}
}

// run mem-polling perintah sampai ctx dibatalkan. Polling pertama
// segera (perintah basi akan ditandai expired, bukan dieksekusi),
// berikutnya tiap COMMAND_POLL_SECONDS. Perintah yang sedang
// berjalan diselesaikan dulu sebelum run kembali, agar status
// akhirnya tetap tertulis saat shutdown.
func (p *commandProcessor) run(ctx context.Context) {
	interval := time.Duration(p.cfg.CommandPollSeconds) * time.Second
	if interval < time.Second {
		interval = time.Second
	}
	log.Printf("[command] polling perintah restart tiap %s (TTL %ds, timeout restart %ds, ALLOW_CONTAINER_RESTART=%v)",
		interval, p.cfg.CommandTTLSeconds, p.cfg.RestartTimeoutSeconds, p.cfg.AllowContainerRestart)
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		p.pollOnce(ctx)
		select {
		case <-ctx.Done():
			log.Printf("[command] polling perintah berhenti (sinyal shutdown diterima)")
			return
		case <-ticker.C:
		}
	}
}

// pollOnce membaca commands node ini sekali, memproses perintah
// pending berurutan dari yang paling lama diminta (satu per satu),
// memulihkan perintah "running" yang ditinggal agent yang berhenti
// di tengah jalan, lalu memangkas riwayat selesai.
func (p *commandProcessor) pollOnce(ctx context.Context) {
	p.mu.Lock()
	defer p.mu.Unlock()

	commands := map[string]containerCommand{}
	found, err := p.fb.get(ctx, p.fb.commandsPath(), nil, &commands)
	if err != nil {
		if ctx.Err() == nil {
			log.Printf("[command] membaca perintah dari RTDB gagal: %v (dicoba lagi polling berikutnya)", err)
		}
		return
	}
	if !found || len(commands) == 0 {
		return
	}
	now := p.now()

	// Container yang sedang di-restart (running yang masih wajar)
	// memblokir perintah dobel untuk container yang sama.
	active := map[string]string{} // kunci container -> commandId
	for id, cmd := range commands {
		if cmd.Status != commandStatusRunning {
			continue
		}
		if p.runningStale(cmd, now) {
			// Agent sebelumnya berhenti saat perintah ini berjalan;
			// hasil restart-nya tidak diketahui, jadi jangan
			// dieksekusi ulang — tandai failed agar tidak menggantung.
			msg := "Agent berhenti saat perintah ini berjalan; hasil restart tidak diketahui dan perintah tidak dieksekusi ulang. Kirim perintah baru bila container masih perlu di-restart."
			if p.finish(ctx, id, cmd, commandStatusFailed, msg) {
				cmd.Status = commandStatusFailed
				cmd.ResultMessage = msg
				cmd.CompletedAt = now.UnixMilli()
				commands[id] = cmd
			}
			continue
		}
		active[commandContainerKey(cmd)] = id
	}

	for _, id := range sortedCommandIDs(commands) {
		cmd := commands[id]
		if cmd.Status != commandStatusPending {
			continue
		}
		updated, claimed := p.processPending(ctx, id, cmd, now, active)
		commands[id] = updated
		if claimed {
			// Perintah ini sudah diklaim/dieksekusi pada batch ini;
			// perintah berikutnya untuk container yang sama adalah
			// dobel (diajukan saat yang ini masih pending/running).
			active[commandContainerKey(cmd)] = id
		}
		if ctx.Err() != nil {
			// Shutdown: perintah yang belum diproses tetap pending
			// dan akan dinilai TTL-nya pada start berikutnya.
			break
		}
	}

	p.pruneHistory(ctx, commands, now)
}

// processPending menilai satu perintah pending. Mengembalikan
// perintah dengan status terbaru (untuk pruning) dan claimed=true
// bila perintah sempat diklaim untuk dieksekusi pada batch ini.
func (p *commandProcessor) processPending(ctx context.Context, id string, cmd containerCommand,
	now time.Time, active map[string]string) (containerCommand, bool) {
	// Kedaluwarsa dinilai lebih dulu: perintah basi tidak pernah
	// dieksekusi, apa pun isinya.
	if cmd.RequestedAt <= 0 {
		msg := "Perintah tidak valid: requested_at tidak ada; perintah tidak dieksekusi."
		log.Printf("[command] perintah %s ditolak: %s", id, msg)
		return p.finishLocal(ctx, id, cmd, commandStatusFailed, msg, now), false
	}
	if age := now.Sub(time.UnixMilli(cmd.RequestedAt)); age > time.Duration(p.cfg.CommandTTLSeconds)*time.Second {
		msg := fmt.Sprintf("Perintah kedaluwarsa: diminta %s lalu, melewati batas %d detik; container tidak di-restart. Kirim perintah baru bila masih perlu.",
			age.Round(time.Second), p.cfg.CommandTTLSeconds)
		log.Printf("[command] perintah %s untuk %s kedaluwarsa (umur %s), tidak dieksekusi",
			id, commandTargetLabel(cmd), age.Round(time.Second))
		return p.finishLocal(ctx, id, cmd, commandStatusExpired, msg, now), false
	}
	if cmd.Action != "restart" {
		msg := fmt.Sprintf("Aksi %q tidak didukung; agent hanya menjalankan restart container.", cmd.Action)
		log.Printf("[command] perintah %s ditolak: %s", id, msg)
		return p.finishLocal(ctx, id, cmd, commandStatusFailed, msg, now), false
	}
	if strings.TrimSpace(cmd.ContainerID) == "" {
		msg := "Perintah tidak valid: container_id kosong; perintah tidak dieksekusi."
		log.Printf("[command] perintah %s ditolak: %s", id, msg)
		return p.finishLocal(ctx, id, cmd, commandStatusFailed, msg, now), false
	}
	if !p.cfg.AllowContainerRestart {
		msg := "Restart container dimatikan di agent ini (ALLOW_CONTAINER_RESTART=false); agent berjalan read-only."
		log.Printf("[command] perintah %s untuk %s ditolak: ALLOW_CONTAINER_RESTART=false",
			id, commandTargetLabel(cmd))
		return p.finishLocal(ctx, id, cmd, commandStatusFailed, msg, now), false
	}
	if otherID, dup := active[commandContainerKey(cmd)]; dup && otherID != id {
		msg := fmt.Sprintf("Perintah dobel digabung: restart container %s sudah diminta pada perintah %s yang masih pending/running; perintah ini tidak dieksekusi dua kali.",
			commandTargetLabel(cmd), otherID)
		log.Printf("[command] perintah %s untuk %s adalah dobel dari %s, tidak dieksekusi",
			id, commandTargetLabel(cmd), otherID)
		return p.finishLocal(ctx, id, cmd, commandStatusFailed, msg, now), false
	}

	// Klaim dulu, baru eksekusi: status running + claimed_at harus
	// tertulis agar aplikasi melihat progres dan perintah yang sama
	// tidak diambil dua kali.
	log.Printf("[command] perintah %s diterima: restart container %s", id, commandTargetLabel(cmd))
	if err := p.patchCommand(ctx, id, map[string]any{
		"status":     commandStatusRunning,
		"claimed_at": map[string]string{".sv": "timestamp"},
	}); err != nil {
		log.Printf("[command] mengklaim perintah %s gagal: %v (perintah tidak dieksekusi, dicoba lagi polling berikutnya)", id, err)
		return cmd, false
	}
	cmd.Status = commandStatusRunning
	cmd.ClaimedAt = now.UnixMilli()

	// Eksekusi tidak dibatalkan sinyal shutdown di tengah jalan
	// (restart Docker sendiri dibatasi RESTART_TIMEOUT_SECONDS +
	// margin di klien Docker); status akhir tetap ditulis sesudahnya.
	execCtx := context.WithoutCancel(ctx)
	message, err := p.restarter.restart(execCtx, cmd, p.cfg.RestartTimeoutSeconds)
	if err != nil {
		log.Printf("[command] perintah %s gagal: %v", id, err)
		return p.finishLocal(ctx, id, cmd, commandStatusFailed, err.Error(), p.now()), true
	}
	log.Printf("[command] perintah %s selesai: %s", id, message)
	updated := p.finishLocal(ctx, id, cmd, commandStatusDone, message, p.now())
	if p.onRestartDone != nil {
		p.onRestartDone()
	}
	return updated, true
}

// finishLocal menulis status akhir ke RTDB dan mengembalikan salinan
// lokal dengan status itu (untuk pruning). Bila penulisan gagal,
// kembalikan status lama: di RTDB perintah itu belum selesai, jadi
// tidak boleh ikut terpangkas sebagai riwayat.
func (p *commandProcessor) finishLocal(ctx context.Context, id string, cmd containerCommand,
	status, message string, now time.Time) containerCommand {
	if !p.finish(ctx, id, cmd, status, message) {
		return cmd
	}
	cmd.Status = status
	cmd.ResultMessage = message
	cmd.CompletedAt = now.UnixMilli()
	return cmd
}

// finish menulis status akhir + result_message + completed_at
// (server timestamp). Penulisan memakai context tanpa pembatalan
// shutdown (berbatas waktu) agar hasil perintah yang sudah berjalan
// tetap tercatat saat agent dimatikan.
func (p *commandProcessor) finish(ctx context.Context, id string, cmd containerCommand,
	status, message string) bool {
	err := p.patchCommand(ctx, id, map[string]any{
		"status":         status,
		"result_message": message,
		"completed_at":   map[string]string{".sv": "timestamp"},
	})
	if err != nil {
		log.Printf("[command] menulis hasil perintah %s (status %s) ke RTDB gagal: %v", id, status, err)
		return false
	}
	return true
}

func (p *commandProcessor) patchCommand(ctx context.Context, id string, fields map[string]any) error {
	writeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), commandWriteTimeout)
	defer cancel()
	return p.fb.patch(writeCtx, p.fb.commandPath(id), fields)
}

// runningStale menilai perintah running yang ditinggal agent yang
// berhenti: diklaim lebih lama dari timeout restart + margin.
func (p *commandProcessor) runningStale(cmd containerCommand, now time.Time) bool {
	since := cmd.ClaimedAt
	if since <= 0 {
		since = cmd.RequestedAt
	}
	if since <= 0 {
		return true
	}
	limit := time.Duration(p.cfg.RestartTimeoutSeconds)*time.Second + commandStaleRunMargin
	return now.Sub(time.UnixMilli(since)) > limit
}

// commandContainerKey adalah kunci identitas container untuk deteksi
// dobel: container_id ternormalisasi, atau nama bila id kosong.
func commandContainerKey(cmd containerCommand) string {
	if id := strings.ToLower(strings.TrimSpace(cmd.ContainerID)); id != "" {
		return "id:" + id
	}
	return "name:" + strings.TrimPrefix(strings.TrimSpace(cmd.ContainerName), "/")
}

// sortedCommandIDs mengurutkan perintah dari yang paling lama
// diminta; id sebagai penentu seri agar urutannya deterministik.
func sortedCommandIDs(commands map[string]containerCommand) []string {
	ids := make([]string, 0, len(commands))
	for id := range commands {
		ids = append(ids, id)
	}
	sort.Slice(ids, func(i, j int) bool {
		a, b := commands[ids[i]], commands[ids[j]]
		if a.RequestedAt != b.RequestedAt {
			return a.RequestedAt < b.RequestedAt
		}
		return ids[i] < ids[j]
	})
	return ids
}

// pruneHistory memangkas riwayat perintah selesai: simpan
// commandHistoryKeep terakhir dan yang berumur maks
// commandHistoryMaxAge. Pending/running tidak pernah dihapus.
// Penghapusan satu multi-path PATCH berisi null di level commands.
func (p *commandProcessor) pruneHistory(ctx context.Context, commands map[string]containerCommand, now time.Time) {
	type finished struct {
		id string
		at int64
	}
	var done []finished
	for id, cmd := range commands {
		switch cmd.Status {
		case commandStatusDone, commandStatusFailed, commandStatusExpired:
		default:
			continue
		}
		at := cmd.CompletedAt
		if at <= 0 {
			at = cmd.RequestedAt
		}
		done = append(done, finished{id: id, at: at})
	}
	if len(done) == 0 {
		return
	}
	sort.Slice(done, func(i, j int) bool {
		if done[i].at != done[j].at {
			return done[i].at > done[j].at // terbaru dulu
		}
		return done[i].id > done[j].id
	})
	cutoff := now.Add(-commandHistoryMaxAge).UnixMilli()
	updates := map[string]any{}
	for i, item := range done {
		if i >= commandHistoryKeep || item.at < cutoff {
			updates[item.id] = nil
		}
	}
	if len(updates) == 0 {
		return
	}
	writeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), commandWriteTimeout)
	defer cancel()
	if err := p.fb.patch(writeCtx, p.fb.commandsPath(), updates); err != nil {
		log.Printf("[command] memangkas riwayat perintah gagal: %v (dicoba lagi polling berikutnya)", err)
		return
	}
	log.Printf("[command] riwayat perintah dipangkas: %d perintah selesai lama dihapus (simpan %d terakhir, maks 7 hari)",
		len(updates), commandHistoryKeep)
}
