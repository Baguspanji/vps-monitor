package main

import (
	"os"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// cpuTimes adalah total dan idle jiffies dari baris "cpu" /proc/stat.
type cpuTimes struct {
	total uint64
	idle  uint64
}

// parseProcStat mengambil baris agregat "cpu" (bukan cpu0, cpu1, ...).
// idle dihitung idle + iowait.
func parseProcStat(content string) (cpuTimes, bool) {
	for _, line := range strings.Split(content, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 5 || fields[0] != "cpu" {
			continue
		}
		var t cpuTimes
		for i, f := range fields[1:] {
			v, err := strconv.ParseUint(f, 10, 64)
			if err != nil {
				return cpuTimes{}, false
			}
			t.total += v
			// Indeks 3 = idle, 4 = iowait (0-based setelah nama "cpu").
			if i == 3 || i == 4 {
				t.idle += v
			}
		}
		return t, true
	}
	return cpuTimes{}, false
}

// cpuPercentBetween menghitung persen CPU terpakai di antara dua sampel.
func cpuPercentBetween(prev, cur cpuTimes) float64 {
	totalDelta := float64(cur.total) - float64(prev.total)
	idleDelta := float64(cur.idle) - float64(prev.idle)
	if totalDelta <= 0 {
		return 0
	}
	pct := (1 - idleDelta/totalDelta) * 100
	return clampPercent(pct)
}

// parseMeminfo mengembalikan (terpakai, total) dalam byte.
// Terpakai = MemTotal - MemAvailable (pendekatan yang dipakai `free`).
func parseMeminfo(content string) (used, total uint64) {
	var available uint64
	for _, line := range strings.Split(content, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		v, err := strconv.ParseUint(fields[1], 10, 64)
		if err != nil {
			continue
		}
		switch fields[0] {
		case "MemTotal:":
			total = v * 1024
		case "MemAvailable:":
			available = v * 1024
		}
	}
	if total > available {
		used = total - available
	}
	return used, total
}

// parseLoadavg mem-parsing /proc/loadavg: "0.52 0.58 0.59 1/234 5678".
func parseLoadavg(content string) (l1, l5, l15 float64) {
	fields := strings.Fields(content)
	if len(fields) < 3 {
		return 0, 0, 0
	}
	l1, _ = strconv.ParseFloat(fields[0], 64)
	l5, _ = strconv.ParseFloat(fields[1], 64)
	l15, _ = strconv.ParseFloat(fields[2], 64)
	return l1, l5, l15
}

// parseUptime mem-parsing /proc/uptime: "12345.67 89012.34".
func parseUptime(content string) uint64 {
	fields := strings.Fields(content)
	if len(fields) < 1 {
		return 0
	}
	secs, err := strconv.ParseFloat(fields[0], 64)
	if err != nil || secs < 0 {
		return 0
	}
	return uint64(secs)
}

// parseNetDev menjumlahkan byte rx/tx semua interface selain loopback (lo)
// dari /proc/net/dev. Kolom: rx bytes adalah kolom ke-1 setelah nama,
// tx bytes kolom ke-9.
func parseNetDev(content string) (rx, tx uint64) {
	for _, line := range strings.Split(content, "\n") {
		name, rest, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		name = strings.TrimSpace(name)
		if name == "" || name == "lo" {
			continue
		}
		fields := strings.Fields(rest)
		if len(fields) < 16 {
			continue
		}
		r, err1 := strconv.ParseUint(fields[0], 10, 64)
		t, err2 := strconv.ParseUint(fields[8], 10, 64)
		if err1 != nil || err2 != nil {
			continue
		}
		rx += r
		tx += t
	}
	return rx, tx
}

// parseOSRelease mengambil PRETTY_NAME dari /etc/os-release.
func parseOSRelease(content string) string {
	for _, line := range strings.Split(content, "\n") {
		if strings.HasPrefix(line, "PRETTY_NAME=") {
			v := strings.TrimPrefix(line, "PRETTY_NAME=")
			return strings.Trim(strings.TrimSpace(v), `"'`)
		}
	}
	return ""
}

func readFileTrim(path string) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}

func clampPercent(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 100 {
		return 100
	}
	return v
}

func percentOf(used, total uint64) float64 {
	if total == 0 {
		return 0
	}
	return clampPercent(float64(used) / float64(total) * 100)
}

// collector menyimpan sampel sebelumnya untuk menghitung delta CPU dan
// laju jaringan antar pengiriman.
type collector struct {
	cfg      Config
	prevCPU  cpuTimes
	hasCPU   bool
	prevRx   uint64
	prevTx   uint64
	prevTime time.Time
	hasNet   bool
}

func newCollector(cfg Config) *collector {
	return &collector{cfg: cfg}
}

func readCPUTimes() (cpuTimes, bool) {
	data, err := os.ReadFile("/proc/stat")
	if err != nil {
		return cpuTimes{}, false
	}
	return parseProcStat(string(data))
}

func readNetTotals() (rx, tx uint64) {
	data, err := os.ReadFile("/proc/net/dev")
	if err != nil {
		return 0, 0
	}
	return parseNetDev(string(data))
}

// collect mengambil satu sampel metrik host. Pada sampel pertama (belum
// ada pembanding), ia menunggu sebentar lalu membaca ulang agar CPU%
// dan laju jaringan tetap bermakna, termasuk untuk mode --once.
func (c *collector) collect(now time.Time) Sample {
	if !c.hasCPU || !c.hasNet {
		if t, ok := readCPUTimes(); ok {
			c.prevCPU, c.hasCPU = t, true
		}
		c.prevRx, c.prevTx = readNetTotals()
		c.prevTime, c.hasNet = now, true
		time.Sleep(250 * time.Millisecond)
		now = time.Now()
	}

	p := Sample{
		Containers: []Container{},
	}
	p.Hostname, _ = os.Hostname()
	if data, err := os.ReadFile("/etc/os-release"); err == nil {
		p.OS = parseOSRelease(string(data))
	}
	p.Kernel = readFileTrim("/proc/sys/kernel/osrelease")

	if cur, ok := readCPUTimes(); ok {
		p.CPUPercent = cpuPercentBetween(c.prevCPU, cur)
		c.prevCPU = cur
	}
	if data, err := os.ReadFile("/proc/meminfo"); err == nil {
		p.MemUsedBytes, p.MemTotalBytes = parseMeminfo(string(data))
		p.MemPercent = percentOf(p.MemUsedBytes, p.MemTotalBytes)
	}
	// Disk filesystem tempat DISK_PATH berada (default "/").
	var st syscall.Statfs_t
	if err := syscall.Statfs(c.cfg.DiskPath, &st); err == nil {
		blockSize := uint64(st.Bsize)
		p.DiskTotalBytes = st.Blocks * blockSize
		// Bavail = blok bebas untuk user non-root; dipakai agar persen
		// selaras dengan yang dilihat `df`.
		free := st.Bavail * blockSize
		if p.DiskTotalBytes > free {
			p.DiskUsedBytes = p.DiskTotalBytes - free
		}
		p.DiskPercent = percentOf(p.DiskUsedBytes, p.DiskTotalBytes)
	}
	if data, err := os.ReadFile("/proc/loadavg"); err == nil {
		p.Load1, p.Load5, p.Load15 = parseLoadavg(string(data))
	}
	if data, err := os.ReadFile("/proc/uptime"); err == nil {
		p.UptimeSeconds = parseUptime(string(data))
	}
	rx, tx := readNetTotals()
	elapsed := now.Sub(c.prevTime).Seconds()
	if elapsed > 0 {
		if rx >= c.prevRx {
			p.NetRxBps = uint64(float64(rx-c.prevRx) / elapsed)
		}
		if tx >= c.prevTx {
			p.NetTxBps = uint64(float64(tx-c.prevTx) / elapsed)
		}
	}
	c.prevRx, c.prevTx, c.prevTime = rx, tx, now
	return p
}
