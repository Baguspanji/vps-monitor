# Panduan Setup Firebase (Spark, tanpa server sendiri)

Arsitektur VPS Monitor sekarang hanya dua bagian yang kamu jalankan —
**agent Go di tiap VPS** dan **aplikasi Flutter** — dengan Firebase
sebagai perantara: Realtime Database (RTDB) menyimpan metrik, Firebase
Auth untuk login, FCM untuk push. Tidak ada server/backend sendiri,
tidak ada MySQL, dan **tidak ada Cloud Function**: paket **Spark
(gratis)** cukup, tanpa kartu pembayaran.

Dua konsekuensi yang harus dipahami sebelum mulai:

1. **Tidak ada push bila VPS/agent mati total.** Push dikirim agent
   dari VPS itu sendiri, jadi VPS yang mati tidak bisa melapor.
   Status offline tetap terlihat di aplikasi (dihitung dari heartbeat
   `latest.ts`, ambang 90 detik) saat aplikasi dibuka.
2. **Service account key FCM tinggal di VPS.** Siapa pun yang menguasai
   VPS bisa menyalahgunakan key itu terhadap proyek Firebase ini.
   Mitigasinya: pakai **proyek Firebase khusus monitoring** (jangan
   campur dengan aplikasi lain), simpan key di luar repo dengan izin
   `chmod 600`, dan rotasi key bila VPS dicurigai bocor.

Biaya Spark: RTDB gratis 1 GB tersimpan + 10 GB download/bulan.
Data monitoring kecil (riwayat 7 hari per VPS hanya ratusan KB),
jadi pemakaian pribadi praktis $0. Yang paling menguras kuota adalah
interval agent terlalu kecil dan aplikasi dibiarkan terbuka terus;
default 30 detik sudah aman.

## Langkah 1 — Package id final: `com.baguspanji.monvps`

Package id aplikasi sudah diputuskan: **`com.baguspanji.monvps`**
untuk Android (`applicationId`/`namespace`) dan iOS (bundle ID).
Pendaftaran Firebase di langkah 5 harus memakai persis itu, karena
package id permanen setelah upload Play Store pertama.

> Bila sebelumnya kamu sudah mendaftarkan app Firebase dengan package
> placeholder lama, daftarkan **app baru** dengan
> `com.baguspanji.monvps`, unduh ulang `google-services.json` /
> `GoogleService-Info.plist`, dan ganti file lama di `mobile/`.
> File konfigurasi package lama tidak akan cocok dengan aplikasi
> sekarang.

## Langkah 2 — Buat proyek Firebase

1. Buka [Firebase Console](https://console.firebase.google.com),
   **Add project**, beri nama mis. `vps-monitor`. Google Analytics
   boleh dimatikan.
2. Tetap di paket **Spark** (jangan upgrade Blaze — tidak perlu).

## Langkah 3 — Aktifkan Authentication dan buat akun

1. Menu **Build > Authentication > Get started**, aktifkan provider
   **Email/Password**.
2. Di tab **Users**, buat dua akun (atau daftar akun owner dari
   aplikasi nanti, tapi akun agent wajib dibuat di sini):
   - **Owner**: email kamu, kata sandi kuat. Ini yang login di aplikasi.
   - **Agent per VPS**: mis. `agent-vps-utama@contoh.id`, kata sandi
     acak panjang. Satu akun agent per VPS/node, jangan dipakai login
     di aplikasi.
3. Catat **User UID** kedua akun dari kolom di tab Users. UID owner
   menjadi `OWNER_UID` di agent, UID agent dimasukkan saat tambah
   node di aplikasi.

## Langkah 4 — Buat Realtime Database + pasang Security Rules

1. Menu **Build > Realtime Database > Create database**. Pilih region
   terdekat (mis. `asia-southeast1` bila tersedia). Mulai dalam mode
   terkunci (*locked mode*) — rules kita yang akan mengatur.
2. Catat URL database, bentuknya
   `https://<proyek>-default-rtdb.asia-southeast1.firebasedatabase.app`
   (atau `...firebaseio.com`). Ini `FIREBASE_DATABASE_URL` agent.
3. Tab **Rules**: hapus isi bawaan, tempel seluruh isi
   `firebase/database.rules.json` dari proyek ini, lalu **Publish**.
   (Alternatif untuk yang memakai Firebase CLI: `cd firebase &&
   firebase deploy --only database`.)
4. Ambil **Web API key**: ikon gerigi **Project settings > General >
   Web API Key**. Ini `FIREBASE_API_KEY` agent. API key ini bukan
   secret — keamanan dijaga Security Rules + Auth.

Ringkasan hak akses dari rules tersebut (default: semua ditolak):

| Path | Owner (login aplikasi) | Agent (sesuai `agentAccess`) | Lainnya |
|---|---|---|---|
| `users/{uid}` seluruh pohon | baca/tulis penuh | — | — |
| `nodes/{nodeId}/meta` | penuh | baca; tulis terbatas (tidak bisa hapus, `agent_uid` harus dirinya, `created_at` tidak berubah) | — |
| `nodes/{nodeId}/latest` | penuh | tulis saja | — |
| `nodes/{nodeId}/history` | penuh | baca (pruning); tulis/hapus per titik | — |
| `nodes/{nodeId}/alerts` | penuh | baca; tulis/hapus per alert | — |
| `devices` | penuh | baca daftar; hanya boleh menghapus (token mati) | — |
| `commands/testPush` | penuh | baca + tulis/hapus (klaim perintah) | — |
| `nodes/{nodeId}/commands/{commandId}` (restart) | penuh (menulis perintah `pending`) | baca; hanya mengubah `status`/`result_message`/`claimed_at`/`completed_at` (transisi maju saja) dan menghapus riwayat selesai | — |
| `agentAccess/{agentUid}` | buat/ubah/hapus hanya miliknya; baca miliknya | baca pemetaan dirinya saja | — |

Catatan jujur: rules ini sudah diperiksa manual dan JSON-nya valid,
tetapi **belum teruji di Firebase emulator**. Uji pertama di proyek
asli: agent harus bisa menulis `latest`, dan akun lain yang tidak
berhak tidak boleh bisa membaca `users/{uid}` kamu.

## Langkah 5 — Daftarkan aplikasi Android/iOS

1. **Project settings > Add app > Android**: package name
   `com.baguspanji.monvps` (langkah 1). Unduh `google-services.json`, letakkan di
   `mobile/android/app/google-services.json`. Plugin Gradle
   google-services aktif otomatis hanya bila file ini ada.
2. iOS (bila dipakai): **Add app > iOS**, bundle ID
   `com.baguspanji.monvps`, unduh
   `GoogleService-Info.plist` ke `mobile/ios/Runner/`, aktifkan
   capability Push Notifications + Background Modes (remote
   notifications) di Xcode, dan unggah kunci APNs `.p8` di
   **Project settings > Cloud Messaging**.
3. Build ulang aplikasi: `cd mobile && flutter pub get && flutter run`.

## Langkah 6 — Service account key untuk push (di VPS)

1. **Project settings > Service accounts > Generate new private key**.
   File JSON terunduh — ini secret.
2. Salin ke VPS **di luar folder repo**, mis.
   `/opt/vps-monitor-agent/fcm-service-account.json`, lalu
   `chmod 600` dan pastikan hanya user agent yang bisa membaca.
3. **Jangan** commit file ini, jangan kirim lewat chat. Bila bocor:
   hapus key di Google Cloud Console > IAM > Service Accounts dan
   buat baru.
4. Tanpa key ini agent tetap jalan (metrik + alert di aplikasi +
   webhook), hanya push yang nonaktif.

## Langkah 7 — Tambah node dari aplikasi

1. Login di aplikasi sebagai owner.
2. Tab **Pengaturan > Tambah node**: isi nama node, node ID (slug,
   mis. `vps-utama`), dan **UID akun agent** dari langkah 3.
   Aplikasi menulis `meta` node + pemetaan `agentAccess/{uidAgent}`
   dan menampilkan potongan `agent/.env` siap salin.
3. Di Pengaturan juga terlihat **OWNER_UID** kamu dengan tombol salin.

## Langkah 8 — Jalankan agent di VPS

Isi `agent/.env` (salin dari `agent/.env.example`). Nilai wajib:

```ini
FIREBASE_DATABASE_URL=https://<proyek>-default-rtdb.asia-southeast1.firebasedatabase.app
FIREBASE_API_KEY=<Web API key>
AGENT_EMAIL=agent-vps-utama@contoh.id
AGENT_PASSWORD=<kata sandi akun agent>
OWNER_UID=<UID owner>
NODE_ID=vps-utama
NODE_NAME=VPS Utama
FCM_SERVICE_ACCOUNT_FILE=/opt/vps-monitor-agent/fcm-service-account.json
# Opsional restart container (default: diizinkan, polling 5 dtk, TTL 120 dtk):
# ALLOW_CONTAINER_RESTART=true
# COMMAND_POLL_SECONDS=5
# COMMAND_TTL_SECONDS=120
# RESTART_TIMEOUT_SECONDS=10
```

Build dan pasang sebagai systemd (detail di `agent/README.md`):

```bash
make build-agent
sudo install -m 755 bin/vps-monitor-agent-linux-amd64 /usr/local/bin/vps-monitor-agent
sudo install -d /opt/vps-monitor-agent
sudo install -m 600 agent/.env /opt/vps-monitor-agent/.env
sudo cp agent/systemd/vps-monitor-agent.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now vps-monitor-agent
journalctl -u vps-monitor-agent -f
```

Log sehat menunjukkan agent login ke Firebase dan menulis `latest`
tiap interval. Urutan penting: rules terpasang dan node ditambah dari
aplikasi **sebelum** agent dijalankan, kalau tidak tulisan agent
ditolak rules.

## Langkah 9 — Verifikasi

1. Dashboard aplikasi menampilkan node **online** dengan CPU/RAM/Disk
   dan daftar container. Grafik terisi setelah ada ≥2 titik history
   (default tiap 5 menit).
2. Tab **Pengaturan**: pastikan status push terdaftar, lalu tekan
   **Kirim notifikasi uji**. Perintah ditulis ke RTDB dan dieksekusi
   agent pada siklus berikutnya, jadi push tiba **maksimal ~30 detik**
   (satu interval), selama agent online dan service account terpasang.
3. Uji alert sungguhan: matikan satu container uji
   (`docker stop <container>`) dan tunggu push "Container mati: ..."
   plus alert aktif di tab Alert; nyalakan lagi untuk kabar pulih.
4. Uji restart container: di detail node, ketuk **Restart** pada
   container uji yang running, konfirmasi, dan perhatikan status
   inline berubah Menunggu agent → Me-restart → Berhasil (agent
   mem-polling perintah tiap `COMMAND_POLL_SECONDS`, default 5
   detik). Perintah yang tidak dieksekusi dalam
   `COMMAND_TTL_SECONDS` (default 120) kedaluwarsa dan tidak
   dijalankan. Matikan fitur ini per VPS dengan
   `ALLOW_CONTAINER_RESTART=false` di `agent/.env`.
5. Uji offline: hentikan agent (`sudo systemctl stop
   vps-monitor-agent`), tunggu >90 detik, buka aplikasi — node tampil
   offline dengan "terakhir terlihat ...". Ingat: **tidak ada push**
   untuk kejadian ini, sesuai batas arsitektur Spark tanpa server.

## Troubleshooting

- **Aplikasi menampilkan "Firebase belum terkonfigurasi"** —
  `google-services.json`/`GoogleService-Info.plist` belum terpasang
  atau aplikasi belum di-build ulang setelah memasangnya.
- **Agent log `PERMISSION_DENIED`** — rules belum terpasang, atau
  `OWNER_UID`/`NODE_ID` di `.env` tidak cocok dengan pemetaan
  `agentAccess` (cek UID agent yang dimasukkan saat tambah node).
- **Agent gagal login** — provider Email/Password belum aktif, atau
  `FIREBASE_API_KEY`/email/kata sandi agent salah.
- **Restart container gagal / perintah ditolak rules** — rules di
  Firebase Console harus versi terbaru dari repo (path
  `nodes/{nodeId}/commands`); tempel ulang
  `firebase/database.rules.json` lalu Publish. Cek juga
  `ALLOW_CONTAINER_RESTART` di `agent/.env` dan log `[command]`
  agent.
- **Push tidak tiba tapi alert tampil di aplikasi** — service account
  belum terpasang di VPS, izin notifikasi aplikasi ditolak, atau
  toggle push di Pengaturan mati. Cek log agent untuk baris push.
- **Node selalu offline padahal agent jalan** — jam VPS meleset jauh
  (aktifkan NTP) atau `FIREBASE_DATABASE_URL` salah region/proyek.
