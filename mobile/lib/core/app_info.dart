/// Identitas aplikasi untuk tampilan (Pengaturan → Tentang).
///
/// [appVersion]/[appBuild] harus sama dengan `version:` di
/// pubspec.yaml (saat ini 2.1.0+4) — tidak ada package_info agar
/// tidak menambah dependensi hanya untuk satu baris teks.
library;

const String appName = 'VPS Monitor';
const String appVersion = '2.1.0';
const String appBuild = '4';

/// Package id final (Android applicationId + iOS bundle id).
/// Sama persis dengan pendaftaran aplikasi di Firebase Console.
const String appPackageId = 'com.baguspanji.monvps';
