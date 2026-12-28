package main

// Tipe data agent. Bentuk JSON mengikuti kontrak data Firebase
// Realtime Database (snake_case):
//
//	users/{ownerUid}/nodes/{nodeId}/meta    -> nodeMeta
//	users/{ownerUid}/nodes/{nodeId}/latest  -> latestPayload
//	users/{ownerUid}/nodes/{nodeId}/history/{epochMillis} -> historyPoint
//	users/{ownerUid}/nodes/{nodeId}/alerts/{alertKey}     -> alertRecord
//	users/{ownerUid}/devices/{deviceKey}    -> deviceRecord (ditulis mobile)
//	users/{ownerUid}/commands/testPush      -> testPushCommand (ditulis mobile)
//	users/{ownerUid}/nodes/{nodeId}/commands/{commandId}
//	                                        -> containerCommand (ditulis mobile,
//	                                           status diperbarui agent)
//	agentAccess/{agentUid}                  -> ditulis mobile, dibaca rules

// Container adalah snapshot satu container Docker pada saat sampel diambil.
type Container struct {
	ID            string  `json:"id"`
	Name          string  `json:"name"`
	Image         string  `json:"image"`
	State         string  `json:"state"`
	Status        string  `json:"status"`
	Health        string  `json:"health"`
	RestartCount  int     `json:"restart_count"`
	CPUPercent    float64 `json:"cpu_percent"`
	MemUsedBytes  uint64  `json:"mem_used_bytes"`
	MemLimitBytes uint64  `json:"mem_limit_bytes"`
	MemPercent    float64 `json:"mem_percent"`
}

// Sample adalah satu sampel metrik host + container, bentuk internal
// sebelum ditulis ke RTDB sebagai latestPayload.
type Sample struct {
	Hostname        string
	OS              string
	Kernel          string
	CPUPercent      float64
	MemUsedBytes    uint64
	MemTotalBytes   uint64
	MemPercent      float64
	DiskUsedBytes   uint64
	DiskTotalBytes  uint64
	DiskPercent     float64
	Load1           float64
	Load5           float64
	Load15          float64
	UptimeSeconds   uint64
	NetRxBps        uint64
	NetTxBps        uint64
	DockerAvailable bool
	Containers      []Container
}

// latestPayload adalah isi users/{ownerUid}/nodes/{nodeId}/latest,
// ditimpa tiap siklus. TS saat menulis ke RTDB berupa server timestamp
// ({".sv":"timestamp"}); saat dicetak --once berupa epoch millis lokal.
type latestPayload struct {
	TS              any         `json:"ts"`
	Hostname        string      `json:"hostname"`
	OS              string      `json:"os"`
	Kernel          string      `json:"kernel"`
	CPUPercent      float64     `json:"cpu_percent"`
	MemUsedBytes    uint64      `json:"mem_used_bytes"`
	MemTotalBytes   uint64      `json:"mem_total_bytes"`
	MemPercent      float64     `json:"mem_percent"`
	DiskUsedBytes   uint64      `json:"disk_used_bytes"`
	DiskTotalBytes  uint64      `json:"disk_total_bytes"`
	DiskPercent     float64     `json:"disk_percent"`
	Load1           float64     `json:"load1"`
	Load5           float64     `json:"load5"`
	Load15          float64     `json:"load15"`
	UptimeSeconds   uint64      `json:"uptime_seconds"`
	NetRxBps        uint64      `json:"net_rx_bps"`
	NetTxBps        uint64      `json:"net_tx_bps"`
	DockerAvailable bool        `json:"docker_available"`
	Containers      []Container `json:"containers"`
}

func (s Sample) latest(ts any) latestPayload {
	containers := s.Containers
	if containers == nil {
		containers = []Container{}
	}
	return latestPayload{
		TS:              ts,
		Hostname:        s.Hostname,
		OS:              s.OS,
		Kernel:          s.Kernel,
		CPUPercent:      s.CPUPercent,
		MemUsedBytes:    s.MemUsedBytes,
		MemTotalBytes:   s.MemTotalBytes,
		MemPercent:      s.MemPercent,
		DiskUsedBytes:   s.DiskUsedBytes,
		DiskTotalBytes:  s.DiskTotalBytes,
		DiskPercent:     s.DiskPercent,
		Load1:           s.Load1,
		Load5:           s.Load5,
		Load15:          s.Load15,
		UptimeSeconds:   s.UptimeSeconds,
		NetRxBps:        s.NetRxBps,
		NetTxBps:        s.NetTxBps,
		DockerAvailable: s.DockerAvailable,
		Containers:      containers,
	}
}

// historyPoint adalah satu titik users/{ownerUid}/nodes/{nodeId}/
// history/{epochMillis} untuk grafik di aplikasi.
type historyPoint struct {
	CPUPercent  float64 `json:"cpu_percent"`
	MemPercent  float64 `json:"mem_percent"`
	DiskPercent float64 `json:"disk_percent"`
	NetRxBps    uint64  `json:"net_rx_bps"`
	NetTxBps    uint64  `json:"net_tx_bps"`
}

func (s Sample) history() historyPoint {
	return historyPoint{
		CPUPercent:  s.CPUPercent,
		MemPercent:  s.MemPercent,
		DiskPercent: s.DiskPercent,
		NetRxBps:    s.NetRxBps,
		NetTxBps:    s.NetTxBps,
	}
}

// nodeMeta adalah isi users/{ownerUid}/nodes/{nodeId}/meta.
// CreatedAt epoch millis; agent mempertahankannya bila sudah ada.
type nodeMeta struct {
	Name      string `json:"name"`
	AgentUID  string `json:"agent_uid"`
	CreatedAt int64  `json:"created_at"`
}

// alertRecord adalah isi users/{ownerUid}/nodes/{nodeId}/
// alerts/{alertKey}. Waktu epoch millis; 0 berarti belum terjadi.
// AckedAt ditulis mobile saat alert diakui; agent mempertahankannya.
type alertRecord struct {
	Kind       string `json:"kind"`
	Target     string `json:"target"`
	Title      string `json:"title"`
	Message    string `json:"message"`
	Active     bool   `json:"active"`
	Since      int64  `json:"since"`
	ResolvedAt int64  `json:"resolved_at"`
	AckedAt    int64  `json:"acked_at"`
}

// deviceRecord adalah isi users/{ownerUid}/devices/{deviceKey}.
// Ditulis mobile (deviceKey = hash token); agent hanya membaca untuk
// push dan menghapus token yang dinyatakan FCM tidak terdaftar lagi.
// Token tidak pernah ditulis ke log.
type deviceRecord struct {
	Token     string `json:"token"`
	Platform  string `json:"platform"`
	UpdatedAt int64  `json:"updated_at"`
}

// testPushCommand adalah isi users/{ownerUid}/commands/testPush,
// ditulis mobile untuk meminta notifikasi uji. Agent yang pertama
// mengklaim (menghapus) perintah yang mengirim push uji.
type testPushCommand struct {
	RequestedAt int64  `json:"requested_at"`
	RequestedBy string `json:"requested_by"`
}

// containerCommand adalah isi users/{ownerUid}/nodes/{nodeId}/
// commands/{commandId}: perintah restart container dari aplikasi.
// Mobile (owner terautentikasi) menulis action/container_id/
// container_name/requested_at/status="pending"; agent node ini
// memperbarui status (pending -> running -> done/failed, atau
// pending -> expired/failed) beserta claimed_at, result_message,
// dan completed_at. Semua waktu epoch millis (server timestamp).
type containerCommand struct {
	Action        string `json:"action"`
	ContainerID   string `json:"container_id"`
	ContainerName string `json:"container_name,omitempty"`
	RequestedAt   int64  `json:"requested_at"`
	Status        string `json:"status"`
	ClaimedAt     int64  `json:"claimed_at,omitempty"`
	ResultMessage string `json:"result_message,omitempty"`
	CompletedAt   int64  `json:"completed_at,omitempty"`
}
