package main

import (
	"math"
	"math/rand"
	"os"
	"time"
)

// demoSample membuat metrik + container palsu yang realistis dan
// berubah-ubah (gelombang sinus + noise), untuk mencoba RTDB dan
// aplikasi tanpa VPS sungguhan. Susunan container stabil: app, mysql,
// nginx, worker berjalan; backup exited (memicu alert container mati).
func demoSample(now time.Time) Sample {
	t := float64(now.Unix())
	wave := func(period, phase, base, amp float64) float64 {
		return base + amp*math.Sin(2*math.Pi*t/period+phase) + (rand.Float64()-0.5)*amp*0.4
	}
	hostname, _ := os.Hostname()
	if hostname == "" {
		hostname = "vps-demo"
	}
	memTotal := uint64(8) << 30
	diskTotal := uint64(80) << 30
	memPct := clampPercent(wave(600, 1.0, 55, 12))
	diskPct := clampPercent(62 + 3*math.Sin(2*math.Pi*t/86400))
	cpuPct := clampPercent(wave(300, 0, 35, 22))

	mkContainer := func(id, name, image, state, status, health string, restarts int, cpu float64, memMB uint64, limitMB uint64) Container {
		used := memMB << 20
		limit := limitMB << 20
		pct := 0.0
		if limit > 0 && state == "running" {
			pct = float64(used) / float64(limit) * 100
		}
		if state != "running" {
			cpu, used = 0, 0
		}
		return Container{
			ID: id, Name: name, Image: image, State: state, Status: status,
			Health: health, RestartCount: restarts, CPUPercent: cpu,
			MemUsedBytes: used, MemLimitBytes: limit, MemPercent: pct,
		}
	}

	return Sample{
		Hostname:        hostname,
		OS:              "Ubuntu 24.04.1 LTS (demo)",
		Kernel:          "6.8.0-demo",
		CPUPercent:      cpuPct,
		MemUsedBytes:    uint64(float64(memTotal) * memPct / 100),
		MemTotalBytes:   memTotal,
		MemPercent:      memPct,
		DiskUsedBytes:   uint64(float64(diskTotal) * diskPct / 100),
		DiskTotalBytes:  diskTotal,
		DiskPercent:     diskPct,
		Load1:           math.Max(0, wave(240, 0.5, 1.2, 0.6)),
		Load5:           math.Max(0, wave(240, 0.2, 1.0, 0.4)),
		Load15:          math.Max(0, wave(240, 0, 0.9, 0.3)),
		UptimeSeconds:   86400*12 + uint64(now.Unix()%86400),
		NetRxBps:        uint64(math.Max(0, wave(180, 2.0, 2_500_000, 1_800_000))),
		NetTxBps:        uint64(math.Max(0, wave(180, 1.0, 900_000, 600_000))),
		DockerAvailable: true,
		Containers: []Container{
			mkContainer("a1b2c3d4e5f6", "app", "ghcr.io/contoh/app:latest", "running", "Up 3 days (healthy)", "healthy", 0,
				math.Max(0, wave(200, 0, 12, 7)), 420, 1024),
			mkContainer("b2c3d4e5f6a1", "mysql", "mysql:8.4", "running", "Up 3 days (healthy)", "healthy", 1,
				math.Max(0, wave(260, 1, 9, 4)), 1150, 2048),
			mkContainer("c3d4e5f6a1b2", "nginx", "nginx:1.27-alpine", "running", "Up 3 days", "none", 0,
				math.Max(0, wave(150, 2, 2.5, 1.5)), 48, 256),
			mkContainer("d4e5f6a1b2c3", "worker", "ghcr.io/contoh/worker:latest", "running", "Up 5 hours", "none", 2,
				math.Max(0, wave(220, 3, 18, 10)), 310, 512),
			mkContainer("e5f6a1b2c3d4", "backup", "ghcr.io/contoh/backup:latest", "exited", "Exited (0) 2 hours ago", "none", 0,
				0, 0, 256),
		},
	}
}
