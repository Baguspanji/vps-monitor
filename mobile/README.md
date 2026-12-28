# VPS Monitor (mobile)

Aplikasi Flutter untuk memantau VPS dan container Docker: dashboard node
(CPU/RAM/Disk, online/offline dari `latest.ts` ambang 90 detik, container
jalan/total, badge alert aktif), detail node dengan grafik riwayat
1 jam–7 hari dan daftar container, alert gabungan semua node
(aktif/riwayat + tandai dibaca), notifikasi push FCM, serta pengaturan
(akun + UID owner, tema, status/toggle push + notifikasi uji,
tambah/hapus node, keluar). Bahasa UI: Bahasa Indonesia. Tema
slate + emerald terang/gelap, ikon Lucide.

## Arsitektur: Firebase, tanpa server sendiri

Mobile **tidak lagi bicara ke API server Go** (tidak ada `API_BASE_URL`).
Backend-nya Firebase Spark:

- **Firebase Auth** — login/daftar akun owner email + kata sandi.
  Agent di tiap VPS memakai akun agent tersendiri.
- **Realtime Database** — mobile memasang listener langsung:
  - `users/{ownerUid}/nodes/{nodeId}/meta` `{name, agent_uid, created_at}`
  - `users/{ownerUid}/nodes/{nodeId}/latest` metrik terakhir agent
    (`ts` epoch millis, hostname/os/kernel, CPU/RAM/Disk, load, uptime,
    net rx/tx, `docker_available`, `containers[...]`)
  - `users/{ownerUid}/nodes/{nodeId}/history/{epochMillis}` sampel
    grafik (query `orderByKey().startAt(...)` untuk 1h/6h/24h/7d)
  - `users/{ownerUid}/nodes/{nodeId}/alerts/{alertKey}`
    `{kind, target, title, message, active, since, resolved_at, acked_at}`;
    tombol "Tandai dibaca" menulis `acked_at` (server timestamp)
  - `users/{ownerUid}/devices/{sha256(token)}` `{token, platform, updated_at}`
  - `users/{ownerUid}/commands/testPush` `{requested_at, requested_by}` —
    tombol notifikasi uji menulis ini; agent online mengirim push uji
    maksimal ~1 interval agent (30 detik), dan hanya bila FCM
    terkonfigurasi di VPS tersebut
  - `agentAccess/{agentUid}` `{owner_uid, node_id}` — ditulis saat
    tambah node (bersama `meta`), dihapus saat node dihapus
- **FCM** — agent mengirim push alert langsung; foreground ditampilkan
  sebagai notifikasi lokal, ketukan membuka tab Alert lalu detail node
  (`data.node_id`/`data.kind`).

Tanpa Cloud Function dan tanpa server monitoring sendiri.

**Tanpa konfigurasi Firebase** (`google-services.json` /
`GoogleService-Info.plist` absen) aplikasi tidak crash: ia menampilkan
layar status "Firebase belum terkonfigurasi" berisi langkah pemasangan.

## Menjalankan

Prasyarat: Flutter 3.50.4 (Dart 3.14.4) dan proyek Firebase dengan
Authentication (Email/Password), Realtime Database, dan Cloud Messaging
aktif, plus rules RTDB sesuai panduan proyek.

```bash
cd mobile
flutter pub get
flutter run
```

Tidak ada dart-define yang dibutuhkan. Setelah masuk, UID owner di tab
Pengaturan adalah `OWNER_UID` untuk `agent/.env`; dialog Tambah node
menampilkan potongan `agent/.env` siap salin
(`OWNER_UID`, `NODE_ID`, `NODE_NAME`) — lengkapi `FIREBASE_*` dan
`AGENT_EMAIL`/`AGENT_PASSWORD` sesuai panduan pemasangan agent.

Catatan jaringan: semua koneksi Firebase lewat https/wss, jadi
cleartext Android dan `NSAllowsArbitraryLoads` iOS sudah dicabut.

## ⚠️ Placeholder package id — keputusan Keith sebelum daftar Firebase

Package id saat ini adalah **contoh/placeholder**, bukan keputusan final:

- Android `applicationId` / `namespace`: `id.keith.vps_monitor`
  (`android/app/build.gradle.kts`, juga folder Kotlin `MainActivity`).
- iOS bundle id: `id.keith.vpsMonitor`
  (`ios/Runner.xcodeproj/project.pbxproj`).

Nama paket ini **permanen setelah AAB pertama diunggah ke Play Console**
(tidak bisa diganti tanpa membuat listing aplikasi baru).

> ⚠️ **Putuskan package id final DULU, baru daftar Firebase.**
> Pendaftaran aplikasi Android/iOS di Firebase harus memakai package id /
> bundle id final yang **sama persis** dengan yang dipakai aplikasi
> (`id.keith.vps_monitor` / `id.keith.vpsMonitor` saat ini masih
> placeholder, belum keputusan Keith). Bila package id diganti setelah
> `google-services.json` dibuat, file itu tidak cocok dan
> Auth/RTDB/FCM tidak bekerja — harus daftar ulang aplikasi di Firebase
> dan mengunduh file baru. Jadi urutannya: (1) Keith memutuskan package
> id final, (2) ganti di proyek bila perlu, (3) baru daftarkan ke
> Firebase dengan id tersebut.

Keith perlu memutuskan sebelum unggah pertama dan sebelum pendaftaran
Firebase: tetap memakai `id.keith.vps_monitor` atau mengganti mengikuti
domain perusahaan. Jangan menganggap placeholder ini sudah final.

Label aplikasi sudah `VPS Monitor` (AndroidManifest + Info.plist).

## Konfigurasi Firebase & push (FCM)

Kode Firebase Auth/RTDB/FCM sudah lengkap, tetapi **tanpa file
konfigurasi aplikasi menampilkan layar status** (lihat di atas) dan
tidak ada file Firebase di repo ini. Mengaktifkannya adalah langkah
manual Keith (lihat peringatan package id di atas dulu):

1. Putuskan package id final (lihat di atas).
2. Daftarkan aplikasi Android/iOS di Firebase Console dengan package id /
   bundle id final tersebut; aktifkan Authentication (Email/Password)
   dan Realtime Database.
3. Letakkan file unduhan di tempatnya (keduanya sudah di-`.gitignore`,
   tidak ikut Git/ZIP):
   - Android: `android/app/google-services.json`
   - iOS: `ios/Runner/GoogleService-Info.plist` (tambahkan juga ke target
     Runner di Xcode agar ikut ter-bundle)
4. Build ulang. Plugin Gradle `google-services` (4.5.0) diterapkan
   otomatis hanya bila `google-services.json` ada — tanpa file itu build
   tetap jalan (layar status konfigurasi); memasang file langsung
   mengaktifkan tanpa edit Gradle manual.
5. iOS tambahan (di Xcode, belum disiapkan di proyek ini): aktifkan
   capability **Push Notifications** dan **Background Modes →
   Remote notifications** pada target Runner, lalu unggah APNs Auth Key
   (`.p8`) ke Firebase Console (Project settings → Cloud Messaging).
   `UIBackgroundModes: remote-notification` sudah ada di
   `ios/Runner/Info.plist`, tetapi capability + provisioning profile
   tetap harus diatur di Xcode dengan akun Apple Developer Keith.

Perilaku push di aplikasi:

- Setelah login aplikasi meminta izin notifikasi (Android 13+/iOS),
  mengambil token FCM, dan menulisnya ke
  `users/{uid}/devices/{sha256(token)}`; token yang di-refresh Firebase
  didaftarkan ulang otomatis (entri lama dicabut).
- Alert baru tampil sebagai notifikasi channel `alerts` ("Alert VPS"),
  termasuk saat aplikasi background/terminated. Mengetuk notifikasi
  membuka tab Alert dan, bila ada `node_id`, lanjut ke detail node.
- Pengaturan → Notifikasi push: status (belum dikonfigurasi / izin
  ditolak / dimatikan / terdaftar / menyiapkan), toggle terima
  notifikasi (mematikan menghapus entri device ini dari RTDB dan tidak
  mendaftar ulang sampai dinyalakan lagi; pilihan tersimpan), serta
  tombol "Kirim notifikasi uji" yang menulis `commands/testPush`
  (tiba maksimal ~30 detik, butuh agent online + FCM di VPS).
- Logout menghapus entri device perangkat ini dulu (best-effort)
  sebelum sesi Firebase diakhiri.

## Struktur

Feature-first secukupnya, state dengan Riverpod. Widget/provider tidak
memanggil Firebase langsung: semuanya lewat abstraksi repository
(`AuthRepository`/`VpsRepository`) sehingga test memakai fake stream.

```
lib/
  main.dart                  # init Firebase best-effort, routing
                             # config/login/shell, tap push
  core/
    theme.dart               # tema slate+emerald terang/gelap
    format.dart              # bytes/bps/uptime/waktu relatif (ID)
    models.dart              # model + parsing toleran kontrak RTDB
                             # (containers list/map, online 90 dtk)
    repository.dart          # abstraksi + implementasi Firebase
                             # Auth/RTDB, slug, deviceKey, error ID
    providers.dart           # auth stream, nodes/alerts/detail/history
                             # stream, tema, tab, push controller
    push_service.dart        # PushService (FCM + notifikasi lokal)
    widgets.dart             # MetricBar, chip, empty/error/skeleton
  features/
    auth/login_screen.dart   # masuk/daftar + layar status konfigurasi
    dashboard/dashboard_screen.dart
    node_detail/             # detail + grafik custom painter
    alerts/alerts_screen.dart
    settings/settings_screen.dart
    nodes/add_node_dialog.dart  # tambah node + potongan agent/.env
    home/home_shell.dart     # navigasi bawah + badge alert
test/
  fakes.dart                 # fake auth/repository/push (stream)
  models_test.dart           # parsing RTDB, online, slug, helper
  format_test.dart           # format helper
  widget_test.dart           # dashboard/login/daftar/config/alert/settings
  push_test.dart             # status/toggle/registrasi push (fake)
```

Paket: `flutter_riverpod`, `shared_preferences` (tema + toggle push),
`lucide_icons_flutter` (ikon Lucide), `firebase_core` +
`firebase_auth` + `firebase_database` + `firebase_messaging` +
`flutter_local_notifications`, `crypto` (sha256 deviceKey). Grafik
digambar dengan `CustomPainter` sendiri, tanpa chart library.

Perilaku penting:

- Dashboard, detail, history, dan alert adalah stream RTDB (mutakhir
  tanpa polling); timer 30 detik hanya menyegarkan penilaian
  online/offline dari `ts`. Pull-to-refresh memasang ulang listener.
- Node online bila `latest.ts` tidak lebih tua dari 90 detik; kartu
  menampilkan "Terakhir terlihat …".
- Tambah node menolak nodeId yang sudah ada; hapus node menghapus
  subtree node + `agentAccess/{agent_uid}` terkait.
- Error Firebase Auth/RTDB dipetakan ke pesan Bahasa Indonesia ringkas
  (salah kata sandi, email belum terdaftar, rules menolak, dll).

## Verifikasi

```bash
flutter pub get
dart format lib test
flutter analyze
flutter test
```

Firebase live (login, listener RTDB, push nyata) dan build APK/AAB
belum teruji dari lingkungan pengembangan ini; keduanya menunggu
proyek Firebase Keith dan perangkat asli.

## File yang mungkin diedit manual

| Kebutuhan | File |
|---|---|
| Package id Android (placeholder, lihat di atas) | `android/app/build.gradle.kts` + folder `android/app/src/main/kotlin/...` |
| Bundle id iOS (placeholder) | `ios/Runner.xcodeproj/project.pbxproj` |
| Label aplikasi Android | `android/app/src/main/AndroidManifest.xml` |
| Label aplikasi iOS | `ios/Runner/Info.plist` |
| Warna tema | `lib/core/theme.dart` |
| Konfigurasi Firebase Android (dipasang manual, tidak ikut Git/ZIP) | `android/app/google-services.json` |
| Konfigurasi Firebase iOS (dipasang manual + tambah ke target Runner di Xcode) | `ios/Runner/GoogleService-Info.plist` |
| Capability push iOS | Xcode: Push Notifications + Background Modes (lihat bagian push) |
| Ikon launcher | `android/app/src/main/res/mipmap-*`, `ios/Runner/Assets.xcassets/AppIcon.appiconset` (masih ikon bawaan Flutter) |

Signing rilis Android/iOS belum disiapkan; build rilis masih memakai
signing debug bawaan dan belum bisa diunggah ke Play Store.
