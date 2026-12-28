package main

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"strings"
	"time"
)

// Mesin alert lokal agent, dipindahkan dari server lama. Karena tidak
// ada server sendiri, agent mengevaluasi kondisinya sendiri tiap
// siklus, menulis transisi ke RTDB (alerts/{alertKey}), dan mengirim
// push FCM + webhook tepat satu kali per transisi aktif/pulih.
//
// Aturan (sama seperti server lama):
//   - disk >= ambang: langsung alert;
//   - CPU/RAM >= ambang selama 3 sampel berturut-turut;
//   - container exited/dead atau health unhealthy;
//   - restart container naik >= 3 kali dalam 10 menit.
//
// Alert "offline" server lama tidak ada lagi: bila VPS mati total,
// tidak ada yang bisa mengirim push (konsekuensi arsitektur tanpa
// server; aplikasi menampilkan node basi dari ts latest terakhir).

// Jenis alert (nilai field kind di RTDB).
const (
	alertDisk               = "disk"
	alertMemory             = "memory"
	alertCPU                = "cpu"
	alertContainerExited    = "container_exited"
	alertContainerUnhealthy = "container_unhealthy"
	alertContainerRestart   = "container_restart"
)

const (
	consecutiveSamplesForAlert = 3
	restartWindow              = 10 * time.Minute
	restartThreshold           = 3
	webhookCooldown            = 30 * time.Minute
)

// condition adalah kondisi alert yang saat ini seharusnya aktif.
type condition struct {
	kind    string
	target  string // kosong untuk host, nama container untuk container
	title   string
	message string
}

// alertKey menyusun kunci RTDB deterministik dari kind + target.
// Target disanitasi karena kunci RTDB tidak boleh mengandung
// . $ # [ ] / ; bila sanitasi mengubah target, ditambah hash pendek
// agar container "a.b" dan "a-b" tidak bertabrakan kuncinya.
func alertKey(kind, target string) string {
	if target == "" {
		return kind
	}
	var b strings.Builder
	for _, r := range target {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '-' || r == '_' {
			b.WriteRune(r)
		} else {
			b.WriteRune('-')
		}
	}
	sanitized := strings.Trim(b.String(), "-")
	if sanitized == "" {
		sanitized = "container"
	}
	if sanitized != target {
		sum := sha256.Sum256([]byte(target))
		sanitized += "-" + hex.EncodeToString(sum[:4])
	}
	return kind + "_" + sanitized
}

// alertTransition adalah satu perubahan alert yang harus ditulis ke
// RTDB lalu diberitahukan (push/webhook). Previous menyimpan record
// aktif sebelumnya untuk transisi pulih (agar bisa dibatalkan bila
// penulisan RTDB gagal).
type alertTransition struct {
	Key      string
	Record   alertRecord
	Resolved bool
	Previous *alertRecord
}

// alertEngine menyimpan state evaluasi antar siklus. Tidak aman
// untuk goroutine bersamaan; agent menjalankannya dari satu loop.
type alertEngine struct {
	cfg      Config
	nodeName string

	cpuStreak int
	memStreak int

	prevRestart   map[string]int
	restartEvents map[string][]time.Time

	// active adalah alert yang menurut agent saat ini aktif,
	// di-seed dari RTDB saat startup agar restart agent tidak
	// mengirim push ulang untuk alert yang sudah diketahui.
	active map[string]alertRecord
	seeded bool
}

func newAlertEngine(cfg Config) *alertEngine {
	return &alertEngine{
		cfg:           cfg,
		nodeName:      cfg.NodeName,
		prevRestart:   map[string]int{},
		restartEvents: map[string][]time.Time{},
		active:        map[string]alertRecord{},
	}
}

// seed memuat alert dari RTDB sebagai state awal. Hanya yang aktif
// yang diingat; yang sudah pulih tidak memicu apa pun.
func (e *alertEngine) seed(records map[string]alertRecord) {
	e.active = map[string]alertRecord{}
	for key, rec := range records {
		if rec.Active {
			e.active[key] = rec
		}
	}
	e.seeded = true
}

func (e *alertEngine) activeCount() int { return len(e.active) }

// desiredConditions menghitung kondisi yang seharusnya aktif dari
// satu sampel, sekaligus memperbarui streak CPU/RAM dan riwayat
// restart container.
func (e *alertEngine) desiredConditions(sample Sample, now time.Time) map[string]condition {
	desired := map[string]condition{}
	node := e.nodeName

	if sample.DiskPercent >= e.cfg.AlertDiskPercent {
		c := condition{alertDisk, "",
			"Disk hampir penuh: " + node,
			fmt.Sprintf("Disk %s terpakai %.1f%% (ambang %.0f%%)", node, sample.DiskPercent, e.cfg.AlertDiskPercent)}
		desired[alertKey(c.kind, c.target)] = c
	}
	if sample.MemPercent >= e.cfg.AlertMemPercent {
		e.memStreak++
	} else {
		e.memStreak = 0
	}
	if e.memStreak >= consecutiveSamplesForAlert {
		c := condition{alertMemory, "",
			"RAM hampir penuh: " + node,
			fmt.Sprintf("RAM %s terpakai %.1f%% selama %d sampel berturut-turut (ambang %.0f%%)",
				node, sample.MemPercent, consecutiveSamplesForAlert, e.cfg.AlertMemPercent)}
		desired[alertKey(c.kind, c.target)] = c
	}
	if sample.CPUPercent >= e.cfg.AlertCPUPercent {
		e.cpuStreak++
	} else {
		e.cpuStreak = 0
	}
	if e.cpuStreak >= consecutiveSamplesForAlert {
		c := condition{alertCPU, "",
			"CPU tinggi: " + node,
			fmt.Sprintf("CPU %s terpakai %.1f%% selama %d sampel berturut-turut (ambang %.0f%%)",
				node, sample.CPUPercent, consecutiveSamplesForAlert, e.cfg.AlertCPUPercent)}
		desired[alertKey(c.kind, c.target)] = c
	}

	// Catat kenaikan restart count untuk alert restart berulang.
	for _, c := range sample.Containers {
		if prev, seen := e.prevRestart[c.Name]; seen && c.RestartCount > prev {
			delta := c.RestartCount - prev
			if delta > 20 {
				delta = 20
			}
			for i := 0; i < delta; i++ {
				e.restartEvents[c.Name] = append(e.restartEvents[c.Name], now)
			}
		}
		e.prevRestart[c.Name] = c.RestartCount
	}
	for name, events := range e.restartEvents {
		events = pruneTimes(events, now.Add(-restartWindow))
		e.restartEvents[name] = events
		if len(events) >= restartThreshold {
			c := condition{alertContainerRestart, name,
				"Container restart berulang: " + name + " di " + node,
				fmt.Sprintf("Container %s di %s restart %d kali dalam %d menit terakhir",
					name, node, len(events), int(restartWindow.Minutes()))}
			desired[alertKey(c.kind, c.target)] = c
		}
	}

	for _, c := range sample.Containers {
		if c.State == "exited" || c.State == "dead" {
			cond := condition{alertContainerExited, c.Name,
				"Container mati: " + c.Name + " di " + node,
				fmt.Sprintf("Container %s di %s berhenti (%s: %s)", c.Name, node, c.State, c.Status)}
			desired[alertKey(cond.kind, cond.target)] = cond
		}
		if c.Health == "unhealthy" {
			cond := condition{alertContainerUnhealthy, c.Name,
				"Container tidak sehat: " + c.Name + " di " + node,
				fmt.Sprintf("Container %s di %s unhealthy (%s)", c.Name, node, c.Status)}
			desired[alertKey(cond.kind, cond.target)] = cond
		}
	}
	return desired
}

// resolvedTitleMessage menyusun judul/pesan kabar pulih, sama seperti
// judul push server lama.
func (e *alertEngine) resolvedTitleMessage(rec alertRecord) (string, string) {
	node := e.nodeName
	var title string
	switch rec.Kind {
	case alertDisk:
		title = "Disk kembali normal: " + node
	case alertMemory:
		title = "RAM kembali normal: " + node
	case alertCPU:
		title = "CPU kembali normal: " + node
	case alertContainerExited:
		title = "Container jalan lagi: " + rec.Target + " di " + node
	case alertContainerUnhealthy:
		title = "Container sehat lagi: " + rec.Target + " di " + node
	case alertContainerRestart:
		title = "Container stabil lagi: " + rec.Target + " di " + node
	default:
		title = "Alert pulih: " + node
	}
	message := fmt.Sprintf("Kondisi %s sudah kembali normal.", node)
	if rec.Target != "" {
		message = fmt.Sprintf("Container %s di %s sudah pulih.", rec.Target, node)
	}
	return title, message
}

func isContainerKind(kind string) bool {
	return strings.HasPrefix(kind, "container_")
}

// evaluate membandingkan kondisi sampel ini dengan alert aktif yang
// diketahui, memperbarui state, dan mengembalikan transisinya.
// Pemanggil wajib sudah seed() dari RTDB sebelum evaluate pertama,
// agar alert lama tidak dianggap baru.
//
// Bila Docker tidak terjangkau, alert container yang aktif
// dipertahankan (tidak di-resolve hanya karena daftar container
// kosong) sampai Docker bisa dibaca lagi.
func (e *alertEngine) evaluate(sample Sample, now time.Time) []alertTransition {
	desired := e.desiredConditions(sample, now)
	if !sample.DockerAvailable {
		for key, rec := range e.active {
			if isContainerKind(rec.Kind) {
				if _, ok := desired[key]; !ok {
					desired[key] = condition{kind: rec.Kind, target: rec.Target,
						title: rec.Title, message: rec.Message}
				}
			}
		}
	}

	var transitions []alertTransition
	nowMillis := now.UnixMilli()
	// Kondisi yang hilang -> pulih. Since dan AckedAt dipertahankan.
	for key, rec := range e.active {
		if _, wanted := desired[key]; wanted {
			continue
		}
		prev := rec
		title, message := e.resolvedTitleMessage(rec)
		resolved := rec
		resolved.Title = title
		resolved.Message = message
		resolved.Active = false
		resolved.ResolvedAt = nowMillis
		delete(e.active, key)
		transitions = append(transitions, alertTransition{
			Key: key, Record: resolved, Resolved: true, Previous: &prev,
		})
	}
	// Kondisi baru -> alert aktif. Yang sudah aktif tidak ditulis
	// ulang (acked_at/since di RTDB tidak tertimpa).
	for key, cond := range desired {
		if _, already := e.active[key]; already {
			continue
		}
		rec := alertRecord{
			Kind:       cond.kind,
			Target:     cond.target,
			Title:      cond.title,
			Message:    cond.message,
			Active:     true,
			Since:      nowMillis,
			ResolvedAt: 0,
			AckedAt:    0,
		}
		e.active[key] = rec
		transitions = append(transitions, alertTransition{Key: key, Record: rec})
	}
	return transitions
}

// revert membatalkan satu transisi di state lokal, dipakai bila
// penulisan transisi itu ke RTDB gagal agar siklus berikutnya
// mencobanya lagi (dan push belum dikirim).
func (e *alertEngine) revert(tr alertTransition) {
	if tr.Resolved {
		if tr.Previous != nil {
			e.active[tr.Key] = *tr.Previous
		}
		return
	}
	delete(e.active, tr.Key)
}

func pruneTimes(times []time.Time, cutoff time.Time) []time.Time {
	out := times[:0]
	for _, t := range times {
		if t.After(cutoff) {
			out = append(out, t)
		}
	}
	return out
}
