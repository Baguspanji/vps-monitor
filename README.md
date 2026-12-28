# VPS Monitor

Monitoring VPS + Docker container dari aplikasi mobile, **tanpa server
sendiri**: agent Go kecil di tiap VPS menulis metrik ke Firebase
Realtime Database (paket Spark/gratis), aplikasi Flutter membacanya
secara real-time, dan push FCM dikirim langsung oleh agent. Tidak ada
backend, tidak ada MySQL, tidak ada Cloud Function.

Dari aplikasi bisa **restart container** (hanya restart — bukan
stop/remove/exec): perintah ditulis ke RTDB, agent mengeksekusinya
lewat unix socket Docker di VPS. Docker API tidak pernah diekspos ke
internet. Package id aplikasi final: **`com.baguspanji.monvps`**
(Android + iOS, versi 2.1.0+4).

```text
VPS (agent Go, systemd)                 Firebase (Spark)
  CPU/RAM/disk/load/network/uptime       Auth: akun owner + akun agent/VPS
  Docker: status/health/CPU/RAM   --->   RTDB: users/{uid}/nodes/{id}/
  alert dinilai lokal di agent             latest, history, alerts
  push FCM dikirim dari VPS ini            devices, commands/testPush
                                                    | listener real-time
                                          aplikasi Flutter (VPS Monitor)
                                          dashboard, grafik, alert, node
```

Batas yang disengaja demi tanpa server:

- **VPS/agent mati total = tidak ada push.** Status offline terlihat
  di aplikasi dari heartbeat (ambang 90 detik) saat aplikasi dibuka.
- **Service account key FCM tinggal di VPS** (chmod 600, di luar repo,
  proyek Firebase khusus monitoring). Detail + mitigasi di
  `docs/FIREBASE_SETUP.md`.

## Struktur

| Folder | Isi |
|---|---|
| `agent/` | Agent Go (stdlib saja). Metrik host dari `/proc`, Docker dari unix socket (baca status + restart container atas perintah owner), login Firebase Auth, tulis RTDB, nilai alert, kirim push FCM + webhook opsional. Mode `--once` dan `--demo`. |
| `mobile/` | Aplikasi Flutter "VPS Monitor" 2.1.0+4, package `com.baguspanji.monvps` (Firebase Auth + RTDB listener, Riverpod, ikon Lucide, tema slate+emerald terang/gelap, logo di `mobile/assets/logo/`). |
| `firebase/` | `database.rules.json` (Security Rules, default deny) + `firebase.json`. |
| `docs/FIREBASE_SETUP.md` | Panduan setup Spark langkah demi langkah. |
| `Makefile` | `build-agent`, `test`, `run-agent-demo`, `icons`, `zip`. |

Model data RTDB:

```text
users/{ownerUid}/
  nodes/{nodeId}/
    meta     {name, agent_uid, created_at}
    latest   {ts, hostname, cpu_percent, mem_*, disk_*, load*, uptime_seconds,
              net_rx_bps, net_tx_bps, docker_available, containers:[...]}
    history/{epochMillis}  {cpu_percent, mem_percent, disk_percent, net_rx_bps, net_tx_bps}
    alerts/{alertKey}      {kind, target, title, message, active, since, resolved_at, acked_at}
    commands/{commandId}   {action:"restart", container_id, container_name, requested_at,
                            status: pending|running|done|failed|expired, result_message, ...}
  devices/{sha256(token)}  {token, platform, updated_at}
  commands/testPush        {requested_at, requested_by}
agentAccess/{agentUid}     {owner_uid, node_id}
```

`latest` ditimpa tiap 30 detik, `history` satu titik tiap 5 menit
dengan retensi 7 hari (agent memangkas yang lama). Alert: disk di
atas ambang langsung, CPU/RAM 3 sampel berturut, container
exited/unhealthy, restart berulang — satu push per transisi
aktif/pulih, tanpa spam.

Restart container: tombol **Restart** di detail node (container
running, node online) menulis perintah ke `commands/`; agent
mem-polling tiap `COMMAND_POLL_SECONDS` (default 5), mengklaim,
memvalidasi container, lalu `POST /containers/{id}/restart` lewat
unix socket dan menulis status akhir. Perintah berumur lebih dari
`COMMAND_TTL_SECONDS` (default 120) ditandai `expired` dan **tidak**
dieksekusi. Saklar `ALLOW_CONTAINER_RESTART=false` membuat agent
read-only lagi. Detail di `agent/README.md`.

## Mulai cepat

Setup Firebase mengikuti `docs/FIREBASE_SETUP.md` (buat proyek Spark,
aktifkan Auth, buat akun owner + agent, buat RTDB, tempel rules,
daftarkan aplikasi). Ringkasnya setelah itu:

```bash
# 1. Aplikasi: pasang mobile/android/app/google-services.json, lalu
cd mobile && flutter pub get && flutter run
#    Login sebagai owner, Pengaturan > Tambah node (nama, node ID, UID agent).

# 2. Agent di VPS: isi agent/.env dari agent/.env.example
#    (FIREBASE_DATABASE_URL, FIREBASE_API_KEY, AGENT_EMAIL, AGENT_PASSWORD,
#     OWNER_UID, NODE_ID, NODE_NAME, FCM_SERVICE_ACCOUNT_FILE)
make build-agent          # binary linux amd64 + arm64 ke bin/
#    Pasang systemd mengikuti agent/README.md, lalu cek:
journalctl -u vps-monitor-agent -f
```

Demo tanpa VPS sungguhan (tetap butuh proyek Firebase + node yang
sudah ditambah dari aplikasi, karena data demo ditulis ke RTDB):

```bash
make run-agent-demo       # membaca agent/.env, 5 container palsu, 1 exited
```

Cek metrik lokal tanpa Firebase sama sekali:

```bash
cd agent && go run . --once
```

## File yang kamu edit / pasang

1. `agent/.env` di tiap VPS (dari `agent/.env.example`) — satu-satunya
   file konfigurasi agent; berisi kata sandi akun agent, jangan commit.
2. `mobile/android/app/google-services.json` dan
   `mobile/ios/Runner/GoogleService-Info.plist` dari Firebase Console.
3. Service account key di VPS di luar repo (path-nya di
   `FCM_SERVICE_ACCOUNT_FILE`), izin `chmod 600`.
4. Package id sudah final **`com.baguspanji.monvps`** — daftarkan
   persis itu di Firebase. Bila sebelumnya sudah terlanjur mendaftarkan
   app dengan package placeholder lama, daftarkan app baru dan unduh
   ulang `google-services.json`/`GoogleService-Info.plist`.

## Batas MVP

- Hanya restart container dari HP (belum stop/start/log); matikan lewat `ALLOW_CONTAINER_RESTART=false` bila tidak diinginkan.
- Offline tanpa push (lihat di atas); push alert lain dikirim agent.
- Rules belum teruji di Firebase emulator; Firebase live dan
  APK/device asli belum teruji dari mesin pengembangan ini.
- Satu akun agent per node; dashboard menarik subtree node termasuk
  history-nya (kecil pada skala pribadi, kandidat optimasi bila
  node/history membesar).
