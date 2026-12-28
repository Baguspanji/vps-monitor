# Agent Monitoring VPS + Docker

Agent kecil (Go, hanya standard library) yang berjalan di tiap VPS.
Tidak ada server monitoring sendiri dan tidak ada Cloud Function:
agent login ke **Firebase Auth** sebagai akun khusus agent, menulis
metrik ke **Firebase Realtime Database**, mengevaluasi alert secara
lokal, mengirim **push FCM langsung dari VPS** (service account
tinggal di VPS), dan menjalankan **perintah restart container** dari
aplikasi (hanya restart — bukan stop/remove/exec; bisa dimatikan
dengan `ALLOW_CONTAINER_RESTART=false`).

Konsekuensi arsitektur ini: **bila VPS mati total, tidak ada push
offline** — tidak ada pihak lain yang bisa mengirimnya. Aplikasi
menampilkan node basi/offline dari `ts` pada `latest` terakhir.

## Yang dilakukan agent tiap siklus

1. Mengambil metrik host dari `/proc` (CPU%, RAM, disk via `statfs`
   pada `DISK_PATH`, load average, uptime, laju jaringan rx/tx
   tanpa loopback, hostname, OS, kernel) dan daftar container dari
   Docker Engine API lewat unix socket (state, status, health,
   restart count, CPU%/RAM stats) memakai GET. Satu-satunya operasi
   tulis ke Docker adalah restart container atas perintah owner
   (lihat "Restart container dari aplikasi" di bawah). Bila Docker
   tidak terjangkau, metrik host tetap ditulis dengan
   `docker_available=false`.
2. Login/refresh token Firebase Auth bila perlu (idToken di-refresh
   sebelum kedaluwarsa; RTDB 401 memicu satu kali refresh + retry).
3. Menulis `users/{OWNER_UID}/nodes/{NODE_ID}/latest` (ditimpa,
   `ts` = server timestamp) dan memastikan `meta` mutakhir
   (`created_at` yang sudah ada dipertahankan).
4. Menulis titik `history/{epochMillis}` tiap
   `HISTORY_INTERVAL_SECONDS`.
5. Mengevaluasi alert lokal (di bawah), menulis transisi ke
   `alerts/{alertKey}`, lalu mengirim push FCM ke semua
   `users/{OWNER_UID}/devices` dan/atau webhook — tepat satu kali
   per transisi aktif/pulih.
6. Memeriksa `users/{OWNER_UID}/commands/testPush` (perintah
   notifikasi uji dari aplikasi). Perintah diklaim dengan DELETE
   bersyarat ETag sebelum push dikirim, jadi bila beberapa agent
   node berjalan untuk owner yang sama hanya satu yang mengirim.
   Perintah yang lebih tua dari 10 menit dibuang tanpa push.
7. Pruning berkala: history dan alert pulih yang melewati
   `HISTORY_RETENTION_DAYS` dihapus (multi-path PATCH berisi null,
   maks. 500 penghapusan per siklus).

Di luar siklus metrik, goroutine terpisah mem-polling perintah
restart container tiap `COMMAND_POLL_SECONDS` (default 5 detik),
jadi restart yang lambat tidak menunda penulisan `latest`; restart
yang selesai justru memicu satu siklus metrik segera agar aplikasi
cepat melihat keadaan terbaru.

Saat startup agent membaca `alerts` yang ada sebagai state awal,
sehingga restart agent tidak mengirim push ulang untuk alert yang
sudah aktif. `acked_at`/`since` yang ditulis aplikasi dipertahankan
saat alert pulih. Kegagalan satu langkah (jaringan, rules, FCM)
dicatat di log dan tidak menghentikan siklus berikutnya.

## Aturan alert

Dinilai lokal di agent tiap siklus:

| Kondisi | Aturan |
| --- | --- |
| Disk ≥ `ALERT_DISK_PERCENT` (85) | langsung alert |
| RAM ≥ `ALERT_MEM_PERCENT` (90) | 3 sampel berturut-turut |
| CPU ≥ `ALERT_CPU_PERCENT` (90) | 3 sampel berturut-turut |
| Container `exited`/`dead` | langsung alert |
| Container health `unhealthy` | langsung alert |
| Restart container naik ≥ 3× | dalam 10 menit |

`alertKey` deterministik dari kind + target tersanitasi, mis.
`disk`, `container_exited_app`. Bila Docker tidak terjangkau, alert
container yang aktif dipertahankan (tidak di-resolve hanya karena
daftar container kosong).

## Restart container dari aplikasi

Owner yang login di aplikasi menulis perintah ke
`users/{OWNER_UID}/nodes/{NODE_ID}/commands/{commandId}`:

```json
{"action": "restart", "container_id": "a1b2c3d4e5f6",
 "container_name": "app", "requested_at": 1735689600000,
 "status": "pending"}
```

(`requested_at` = server timestamp milidetik.) Security rules hanya
mengizinkan owner terautentikasi menulis perintah di pohonnya
sendiri; agent node terkait hanya boleh membaca perintah node-nya
dan memperbarui field `status`, `claimed_at`, `result_message`, dan
`completed_at` (plus menghapus riwayat yang sudah selesai).

Alur di agent, tiap `COMMAND_POLL_SECONDS`:

1. Perintah `pending` yang berumur lebih dari `COMMAND_TTL_SECONDS`
   (default 120 detik, mis. agent sempat offline) ditandai
   `expired` + `result_message` + `completed_at` dan **tidak**
   dieksekusi.
2. Aksi selain `restart`, `container_id` kosong, atau
   `ALLOW_CONTAINER_RESTART=false` (agent read-only) ditolak
   `failed` dengan pesan jelas. Perintah dobel untuk container yang
   sama selagi perintah sebelumnya masih `pending`/`running`
   digabung: yang belakangan ditandai `failed` dan tidak dieksekusi
   dua kali. Satu perintah berjalan pada satu waktu per agent.
3. Perintah yang akan jalan ditandai `running` + `claimed_at`
   (server timestamp) sebelum eksekusi. Container di-inspect dulu
   (`GET /containers/{id}/json`) dan Id (prefix boleh) serta nama
   dicocokkan dengan perintah, agar tidak me-restart container
   sembarangan; tidak ditemukan/tidak cocok = `failed`.
4. Eksekusi hanya `POST /containers/{id}/restart?t=RESTART_TIMEOUT_SECONDS`
   (default 10) lewat unix socket yang sama. Sukses (204) =
   `done`; error Docker = `failed` berisi pesan Docker. Keduanya
   menulis `result_message` + `completed_at` (server timestamp),
   dan `done` memicu pengiriman `latest` segera.
5. Riwayat perintah selesai dipangkas agent: simpan 20 terakhir
   dan maks 7 hari. `pending`/`running` tidak pernah dipangkas.
   Perintah `running` yang ditinggal agent yang berhenti di tengah
   jalan ditandai `failed` (hasilnya tidak diketahui, tidak
   dieksekusi ulang).

Mode `--demo`: perintah restart disimulasikan terhadap container
demo dan selesai `done` dengan `result_message` yang menyebut demo;
tidak ada Docker sungguhan yang disentuh.

## Push FCM

- `FCM_SERVICE_ACCOUNT_FILE` kosong = push nonaktif; agent tetap
  menulis RTDB dan webhook, log startup menyatakan statusnya.
- File rusak/tidak terbaca = log `ERROR`, push nonaktif, agent
  tetap jalan. Perbaiki file lalu restart agent.
- Device token yang dinyatakan FCM `UNREGISTERED` dihapus agent
  dari `users/{OWNER_UID}/devices`.
- `PUSH_ON_RESOLVE=false` mematikan push kabar pulih (record alert
  dan webhook tetap jalan).

## Konfigurasi

Lewat environment atau file `.env` di direktori kerja (environment
asli menang atas `.env`). Daftar lengkap + contoh ada di
`.env.example` — itu satu-satunya file placeholder agent; salin ke
`.env` dan ganti semua nilai `GANTI_*`. Agent menolak start bila
nilai wajib kosong/masih placeholder, dengan pesan Bahasa Indonesia
tanpa membocorkan secret.

| Variabel | Default | Keterangan |
| --- | --- | --- |
| `FIREBASE_DATABASE_URL` | — (wajib) | URL Realtime Database |
| `FIREBASE_API_KEY` | — (wajib) | Web API key proyek Firebase |
| `AGENT_EMAIL` | — (wajib) | Email akun Firebase Auth khusus agent ini |
| `AGENT_PASSWORD` | — (wajib) | Password akun agent |
| `OWNER_UID` | — (wajib) | UID akun owner di aplikasi |
| `NODE_ID` | — (wajib) | ID node di database, mis. `vps-utama` |
| `NODE_NAME` | hostname | Nama node yang tampil |
| `INTERVAL_SECONDS` | `30` | Jeda siklus, minimum 5 |
| `HISTORY_INTERVAL_SECONDS` | `300` | Jeda titik history |
| `HISTORY_RETENTION_DAYS` | `7` | Retensi history + alert pulih |
| `ALERT_DISK_PERCENT` | `85` | Ambang alert disk |
| `ALERT_MEM_PERCENT` | `90` | Ambang alert RAM |
| `ALERT_CPU_PERCENT` | `90` | Ambang alert CPU |
| `FCM_SERVICE_ACCOUNT_FILE` | kosong | Path service account untuk push |
| `PUSH_ON_RESOLVE` | `true` | Push juga saat alert pulih |
| `ALERT_WEBHOOK_URL` | kosong | Webhook transisi alert |
| `DOCKER_SOCKET` | `/var/run/docker.sock` | Socket Docker |
| `DISK_PATH` | `/` | Filesystem yang dipantau disk-nya |
| `ALLOW_CONTAINER_RESTART` | `true` | Izinkan perintah restart container; `false` = agent read-only |
| `COMMAND_POLL_SECONDS` | `5` | Jeda polling perintah restart |
| `COMMAND_TTL_SECONDS` | `120` | Umur maks perintah sebelum `expired` |
| `RESTART_TIMEOUT_SECONDS` | `10` | Timeout stop (parameter `t`) saat restart |

Satu akun agent per VPS/node: security rules
(`../firebase/database.rules.json`) hanya mengizinkan agent menulis
node yang cocok dengan pemetaan `agentAccess/{uidAgent}` →
`{owner_uid, node_id}` yang dibuat owner dari aplikasi. Agent tidak
bisa membaca node lain, menulis devices (hanya menghapus token
mati), atau mengubah pemetaannya sendiri. Perintah restart hanya
bisa ditulis owner terautentikasi di pohonnya; agent hanya boleh
memperbarui field status/hasil perintah node-nya sendiri, dan rules
menolak aksi selain `restart`, status di luar enum
`pending/running/done/failed/expired`, field tambahan, serta
transisi status mundur.

## Menjalankan

```sh
go build -o vps-monitor-agent .
cp .env.example .env   # lalu isi semua GANTI_*
./vps-monitor-agent
```

Mode lain:

```sh
./vps-monitor-agent --once          # cetak JSON metrik (bentuk latest), lalu keluar; tanpa Firebase
./vps-monitor-agent --once --demo   # cetak JSON demo
./vps-monitor-agent --demo          # tulis metrik palsu ke RTDB; satu container exited memicu alert, restart disimulasikan
```

Shutdown rapi via SIGINT/SIGTERM.

## Deployment

- **systemd**: contoh unit di `systemd/vps-monitor-agent.service`
  (binary + `.env` + file service account di
  `/opt/vps-monitor-agent/`, izin file secret 600).
- **Docker**: `Dockerfile` + `docker-compose.example.yml` (socket
  Docker ter-mount read-only — perlu dicatat mount `:ro` **tidak**
  membuat API Docker read-only, restart container tetap berjalan
  lewat socket itu; matikan dengan `ALLOW_CONTAINER_RESTART=false`
  bila tidak diinginkan — root host read-only di `/host`,
  `DISK_PATH=/host`, service account ter-mount read-only opsional).
  Perhatikan catatan izin socket: user non-root biasanya perlu
  `group_add` GID grup `docker` host atau berjalan sebagai root.
  Akses socket Docker pada praktiknya setara root di host.

## Batasan

- Tidak ada push bila VPS mati total / agent berhenti (lihat atas).
- Push dikirim sinkron di dalam siklus (batas 30 detik per
  kejadian); kegagalan push tidak di-retry pada siklus berikutnya
  agar tidak dobel, tetapi record alert tetap ada di RTDB.
- Kunci `history` memakai jam lokal VPS (epoch millis), sedangkan
  `latest.ts` memakai server timestamp. Jam VPS yang meleset jauh
  membuat titik history bergeser; pastikan NTP aktif.
- Streak CPU/RAM dan riwayat restart container adalah state lokal:
  restart agent mengulang hitungan 3 sampel/10 menit dari awal.
