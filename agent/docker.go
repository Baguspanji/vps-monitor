package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Klien Docker Engine API lewat unix socket. Untuk metrik hanya
// memakai GET: daftar container, inspect (health + restart count),
// dan stats (CPU/RAM) untuk container yang berjalan. Satu-satunya
// operasi tulis adalah POST restart container atas perintah owner
// dari aplikasi (lihat commands.go); agent tidak pernah stop,
// remove, atau exec container.
type dockerClient struct {
	http *http.Client
}

func newDockerClient(socketPath string) *dockerClient {
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "unix", socketPath)
		},
	}
	return &dockerClient{http: &http.Client{Transport: transport}}
}

func (d *dockerClient) getJSON(ctx context.Context, path string, out any) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://docker"+path, nil)
	if err != nil {
		return err
	}
	resp, err := d.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return readDockerError(resp, path)
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(out)
}

// dockerAPIError adalah respons error Docker Engine API. Message
// diambil dari body {"message": "..."} bila ada; tidak memuat secret.
type dockerAPIError struct {
	Status  int
	Path    string
	Message string
}

func (e *dockerAPIError) Error() string {
	if e.Message != "" {
		return fmt.Sprintf("docker API %s membalas status %d: %s", e.Path, e.Status, e.Message)
	}
	return fmt.Sprintf("docker API %s membalas status %d", e.Path, e.Status)
}

// errContainerNotFound menandai inspect/restart container yang tidak
// ada di Docker (HTTP 404), agar pemanggil bisa memberi pesan jelas.
var errContainerNotFound = errors.New("container tidak ditemukan di Docker")

func readDockerError(resp *http.Response, path string) error {
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	var parsed struct {
		Message string `json:"message"`
	}
	_ = json.Unmarshal(body, &parsed)
	message := strings.TrimSpace(parsed.Message)
	if len(message) > 300 {
		message = message[:300]
	}
	apiErr := &dockerAPIError{Status: resp.StatusCode, Path: path, Message: message}
	if resp.StatusCode == http.StatusNotFound {
		return fmt.Errorf("%w (%s)", errContainerNotFound, apiErr)
	}
	return apiErr
}

type dockerListItem struct {
	ID     string   `json:"Id"`
	Names  []string `json:"Names"`
	Image  string   `json:"Image"`
	State  string   `json:"State"`
	Status string   `json:"Status"`
}

type dockerInspect struct {
	ID           string `json:"Id"`
	Name         string `json:"Name"`
	RestartCount int    `json:"RestartCount"`
	State        struct {
		Status string `json:"Status"`
		Health *struct {
			Status string `json:"Status"`
		} `json:"Health"`
	} `json:"State"`
}

type dockerStats struct {
	CPUStats    dockerCPUStats `json:"cpu_stats"`
	PreCPUStats dockerCPUStats `json:"precpu_stats"`
	MemoryStats struct {
		Usage uint64 `json:"usage"`
		Limit uint64 `json:"limit"`
	} `json:"memory_stats"`
}

type dockerCPUStats struct {
	CPUUsage struct {
		TotalUsage  uint64   `json:"total_usage"`
		PercpuUsage []uint64 `json:"percpu_usage"`
	} `json:"cpu_usage"`
	SystemCPUUsage uint64 `json:"system_cpu_usage"`
	OnlineCPUs     int    `json:"online_cpus"`
}

// dockerCPUPercent menghitung persen CPU container seperti `docker stats`:
// (delta CPU container / delta CPU sistem) * jumlah CPU online * 100.
// Hasil bisa di atas 100% pada host multi-core. Pembagi nol menghasilkan 0.
func dockerCPUPercent(stats dockerStats) float64 {
	cpuDelta := float64(stats.CPUStats.CPUUsage.TotalUsage) -
		float64(stats.PreCPUStats.CPUUsage.TotalUsage)
	systemDelta := float64(stats.CPUStats.SystemCPUUsage) -
		float64(stats.PreCPUStats.SystemCPUUsage)
	if cpuDelta <= 0 || systemDelta <= 0 {
		return 0
	}
	online := stats.CPUStats.OnlineCPUs
	if online == 0 {
		online = len(stats.CPUStats.CPUUsage.PercpuUsage)
	}
	if online == 0 {
		online = 1
	}
	return cpuDelta / systemDelta * float64(online) * 100
}

// listContainers mengambil semua container beserta health/restart/stats.
// Bila Docker tidak terjangkau, mengembalikan error; pemanggil tetap
// mengirim metrik host dengan docker_available=false.
func (d *dockerClient) listContainers(ctx context.Context, hostMemTotal uint64) ([]Container, error) {
	var items []dockerListItem
	if err := d.getJSON(ctx, "/containers/json?all=1", &items); err != nil {
		return nil, err
	}
	containers := make([]Container, len(items))
	sem := make(chan struct{}, 4) // konkurensi terbatas: maks 4 request sekaligus
	var wg sync.WaitGroup
	for i, item := range items {
		wg.Add(1)
		go func(i int, item dockerListItem) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			containers[i] = d.enrich(ctx, item, hostMemTotal)
		}(i, item)
	}
	wg.Wait()
	return containers, nil
}

func (d *dockerClient) enrich(ctx context.Context, item dockerListItem, hostMemTotal uint64) Container {
	name := ""
	if len(item.Names) > 0 {
		name = strings.TrimPrefix(item.Names[0], "/")
	}
	id := item.ID
	if len(id) > 12 {
		id = id[:12]
	}
	c := Container{
		ID:     id,
		Name:   name,
		Image:  item.Image,
		State:  item.State,
		Status: item.Status,
		Health: "none",
	}
	// Inspect untuk health dan restart count. Kegagalan di sini tidak
	// menggagalkan seluruh daftar; field terkait dibiarkan default.
	var inspect dockerInspect
	if err := d.getJSON(ctx, "/containers/"+item.ID+"/json", &inspect); err == nil {
		c.RestartCount = inspect.RestartCount
		if inspect.State.Health != nil && inspect.State.Health.Status != "" {
			c.Health = inspect.State.Health.Status
		}
		if inspect.State.Status != "" {
			c.State = inspect.State.Status
		}
	}
	// Stats hanya bermakna untuk container yang berjalan.
	if c.State == "running" {
		var stats dockerStats
		if err := d.getJSON(ctx, "/containers/"+item.ID+"/stats?stream=false", &stats); err == nil {
			c.CPUPercent = dockerCPUPercent(stats)
			c.MemUsedBytes = stats.MemoryStats.Usage
			c.MemLimitBytes = stats.MemoryStats.Limit
			if c.MemLimitBytes == 0 {
				c.MemLimitBytes = hostMemTotal
			}
			if c.MemLimitBytes > 0 {
				c.MemPercent = float64(c.MemUsedBytes) / float64(c.MemLimitBytes) * 100
			}
		}
	}
	return c
}

// inspectContainer mengambil GET /containers/{id}/json. id boleh
// prefix id penuh atau nama container (perilaku Docker); pemanggil
// wajib mencocokkan Id/Name hasil inspect sebelum bertindak.
// Container tidak ada menghasilkan errContainerNotFound.
func (d *dockerClient) inspectContainer(ctx context.Context, id string) (dockerInspect, error) {
	var inspect dockerInspect
	path := "/containers/" + url.PathEscape(id) + "/json"
	if err := d.getJSON(ctx, path, &inspect); err != nil {
		return dockerInspect{}, err
	}
	return inspect, nil
}

// restartContainer menjalankan POST /containers/{id}/restart?t=N:
// Docker mengirim SIGTERM, menunggu N detik, lalu SIGKILL dan
// menyalakan ulang container. Sukses adalah HTTP 204. Batas waktu
// request dibuat lebih longgar dari t agar Docker sempat selesai
// menghentikan + menyalakan container sebelum agent menyerah.
func (d *dockerClient) restartContainer(ctx context.Context, id string, timeoutSeconds int) error {
	if timeoutSeconds < 0 {
		timeoutSeconds = 0
	}
	ctx, cancel := context.WithTimeout(ctx,
		time.Duration(timeoutSeconds)*time.Second+30*time.Second)
	defer cancel()
	path := "/containers/" + url.PathEscape(id) + "/restart?t=" +
		strconv.Itoa(timeoutSeconds)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://docker"+path, nil)
	if err != nil {
		return err
	}
	resp, err := d.http.Do(req)
	if err != nil {
		return fmt.Errorf("menghubungi Docker untuk restart container: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		return readDockerError(resp, path)
	}
	io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	return nil
}
