# VPS Monitor (mobile)

Aplikasi Flutter untuk memantau VPS dan container Docker: dashboard node
(header ringkasan node online/total + alert aktif, CPU/RAM/Disk,
online/offline dari `latest.ts` ambang 90 detik, container jalan/total,
badge alert aktif), detail node dengan grafik riwayat 1 jam–7 hari,
daftar container, dan **restart container** dari aplikasi, alert
gabungan semua node (aktif/riwayat + tandai dibaca), notifikasi push
FCM, serta pengaturan (akun + UID owner, tema, status/toggle push +
notifikasi uji, tambah/hapus node, tentang/versi, keluar). Bahasa UI:
Bahasa Indonesia. Tema slate + emerald terang/gelap, ikon Lucide.
Versi saat ini **2.1.0+4**, package id final **`com.baguspanji.monvps`**.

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
  - `users/{ownerUid}/nodes/{nodeId}/commands/{commandId}` — perintah
    restart container: mobile menulis
    `{action: "restart", container_id, container_name, requested_at,
    status: "pending"}` (commandId unik timestamp + acak); agent
    memperbarui `status` menjadi `running` lalu
    `done`/`failed`/`expired` beserta `result_message`, `claimed_at`,
    dan `completed_at`. Status tampil inline di baris container;
    tombol nonaktif selama pending/running, node offline, atau
    container tidak berjalan. Perintah aktif tanpa respons agent
    lebih dari 2 menit ditampilkan kedaluwarsa oleh UI.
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

## Package id final: `com.baguspanji.monvps`

Package id adalah **keputusan final Keith** (bukan placeholder lagi),
sama untuk Android dan iOS:

- Android `applicationId` / `namespace`: `com.baguspanji.monvps`
  (`android/app/build.gradle.kts`, folder Kotlin
  `android/app/src/main/kotlin/com/baguspanji/monvps/`).
- iOS bundle id: `com.baguspanji.monvps` (semua konfigurasi +
  RunnerTests `com.baguspanji.monvps.RunnerTests`,
  `ios/Runner.xcodeproj/project.pbxproj`).

Nama paket ini **permanen setelah AAB pertama diunggah ke Play Console**
(tidak bisa diganti tanpa membuat listing aplikasi baru), dan
pendaftaran aplikasi Android/iOS di Firebase harus memakai id final
ini **sama persis**.

> ⚠️ **Bila sebelumnya sudah terlanjur mendaftar Firebase dengan
> package placeholder lama**, file `google-services.json` /
> `GoogleService-Info.plist` lama tidak cocok dengan package final:
> daftarkan ulang aplikasi Android/iOS di Firebase Console dengan
> `com.baguspanji.monvps`, unduh ulang kedua file itu, dan ganti file
> lama sebelum build. Tanpa itu Auth/RTDB/FCM tidak bekerja.

Label aplikasi `VPS Monitor` (AndroidManifest + Info.plist). Logo
aplikasi: monitor + denyut pulse emerald-teal di squircle slate gelap
(sumber vektor `assets/logo/logo.svg`; semua PNG launcher/adaptive/
iOS/Play Store dibuat `tools/generate_icons.py`, lihat bagian Logo).

## Konfigurasi Firebase & push (FCM)

Kode Firebase Auth/RTDB/FCM sudah lengkap, tetapi **tanpa file
konfigurasi aplikasi menampilkan layar status** (lihat di atas) dan
tidak ada file Firebase di repo ini. Mengaktifkannya adalah langkah
manual Keith:

1. Daftarkan aplikasi Android/iOS di Firebase Console dengan package id
   final `com.baguspanji.monvps` (bila sebelumnya terdaftar dengan
   package placeholder lama, daftar ulang + unduh ulang file
   konfigurasinya — lihat bagian package id di atas).
2. Aktifkan Authentication (Email/Password) dan Realtime Database.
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
    app_info.dart            # nama/versi/package id untuk tampilan
    theme.dart               # tema slate+emerald terang/gelap + token
                             # spacing/radius/tipografi
    format.dart              # bytes/bps/uptime/waktu relatif (ID)
    models.dart              # model + parsing toleran kontrak RTDB
                             # (containers list/map, online 90 dtk)
    repository.dart          # abstraksi + implementasi Firebase
                             # Auth/RTDB, slug, deviceKey, error ID
    providers.dart           # auth stream, nodes/alerts/detail/history
                             # stream, tema, tab, push controller
    push_service.dart        # PushService (FCM + notifikasi lokal)
    widgets.dart             # BrandLogo, PulseDot, FadeSlideIn,
                             # MetricBar, chip, empty/error/skeleton
  features/
    auth/login_screen.dart   # masuk/daftar + layar status konfigurasi
    dashboard/dashboard_screen.dart
    node_detail/             # detail + grafik custom painter
    alerts/alerts_screen.dart
    settings/settings_screen.dart
    nodes/add_node_dialog.dart  # tambah node + potongan agent/.env
    home/home_shell.dart     # navigasi bawah + badge alert
test/
  fakes.dart                 # fake auth/repository/push (stream,
                             # termasuk perintah restart)
  models_test.dart           # parsing RTDB, online, slug, perintah
                             # restart, helper
  format_test.dart           # format helper
  widget_test.dart           # dashboard/login/daftar/config/alert/
                             # settings + alur restart container
  push_test.dart             # status/toggle/registrasi push (fake)
assets/logo/
  logo.svg                   # sumber vektor logo
  logo.png                   # logo in-app (transparan, 1024)
tools/
  generate_icons.py          # generator semua ikon dari konsep logo
play-store/
  icon-512.png               # ikon Play Store 512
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
- Restart container hanya untuk container berjalan di node online,
  selalu lewat dialog konfirmasi (nama container + node + dampak
  berhenti sesaat). Kegagalan menulis perintah (rules/jaringan)
  ditampilkan di kartu container, bukan diam.

## Logo & ikon

Konsep: monitor dengan denyut pulse emerald-teal di squircle slate
gelap, kaki monitor berupa tiga blok container, tanpa teks. Sumber
vektor `assets/logo/logo.svg`; generator `tools/generate_icons.py`
(PIL, bisa dijalankan ulang dari folder `mobile/`:
`python3 tools/generate_icons.py`) menggambar programatis mengikuti
geometri SVG dan menghasilkan:

- `assets/logo/logo.png` (1024, transparan) — dipakai widget
  `BrandLogo` di login, header dashboard, splash, dan
  Pengaturan → Tentang.
- Android: adaptive icon (foreground transparan + background gradien
  di `drawable-*/`, XML `mipmap-anydpi-v26/ic_launcher{,_round}.xml`)
  dan mipmap legacy `ic_launcher{,_round}.png` mdpi–xxxhdpi;
  terpasang di AndroidManifest (`icon` + `roundIcon`).
- iOS: `AppIcon.appiconset` semua ukuran + `Contents.json`
  (full-bleed tanpa alpha; iOS yang memasker sudut).
- `play-store/icon-512.png` untuk Play Console.

Bila geometri logo diubah, sesuaikan SVG **dan** generatornya, lalu
jalankan ulang generator.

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
| Package id Android (final `com.baguspanji.monvps`) | `android/app/build.gradle.kts` + folder `android/app/src/main/kotlin/com/baguspanji/monvps/` |
| Bundle id iOS (final `com.baguspanji.monvps`) | `ios/Runner.xcodeproj/project.pbxproj` |
| Label aplikasi Android | `android/app/src/main/AndroidManifest.xml` |
| Label aplikasi iOS | `ios/Runner/Info.plist` |
| Warna tema + token desain | `lib/core/theme.dart` |
| Versi tampil (Tentang) | `lib/core/app_info.dart` (samakan dengan `version:` di `pubspec.yaml`) |
| Konfigurasi Firebase Android (dipasang manual, tidak ikut Git/ZIP) | `android/app/google-services.json` |
| Konfigurasi Firebase iOS (dipasang manual + tambah ke target Runner di Xcode) | `ios/Runner/GoogleService-Info.plist` |
| Capability push iOS | Xcode: Push Notifications + Background Modes (lihat bagian push) |
| Logo/ikon launcher | `assets/logo/logo.svg` + `tools/generate_icons.py` (jalankan ulang; jangan edit PNG hasil satu-satu) |

Signing rilis Android/iOS belum disiapkan; build rilis masih memakai
signing debug bawaan dan belum bisa diunggah ke Play Store.
