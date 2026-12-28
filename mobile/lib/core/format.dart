/// Helper format tampilan (Bahasa Indonesia).
library;

String _num(double value, {int decimals = 1}) {
  var text = value.toStringAsFixed(decimals);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text.replaceAll('.', ',');
}

/// 0 B, 512 B, 1,5 KB, 2,3 MB, 4 GB, 1,2 TB (basis 1024).
String formatBytes(num? bytes) {
  if (bytes == null || bytes.isNaN) return '-';
  final value = bytes.toDouble();
  if (value < 1024) return '${value.round()} B';
  const units = ['KB', 'MB', 'GB', 'TB', 'PB'];
  var size = value / 1024;
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${_num(size)} ${units[unit]}';
}

/// Kecepatan jaringan byte/detik, mis. `1,2 MB/dtk`.
String formatBps(num? bps) {
  if (bps == null || bps.isNaN) return '-';
  return '${formatBytes(bps)}/dtk';
}

/// Persentase 0-100, mis. `42,5%` / `42%`.
String formatPercent(num? percent) {
  if (percent == null || percent.isNaN) return '-';
  return '${_num(percent.toDouble())}%';
}

/// Angka desimal ringkas (load average), mis. `0,42`.
String formatDecimal(num? value, {int decimals = 2}) {
  if (value == null || value.isNaN) return '-';
  return value.toDouble().toStringAsFixed(decimals).replaceAll('.', ',');
}

/// Uptime detik -> `3 hari 4 jam`, `5 jam 12 mnt`, `12 mnt`, `45 dtk`.
String formatUptime(num? seconds) {
  if (seconds == null || seconds.isNaN) return '-';
  final total = seconds.round();
  if (total < 60) return '$total dtk';
  final minutes = total ~/ 60;
  if (minutes < 60) return '$minutes mnt';
  final hours = minutes ~/ 60;
  final restMinutes = minutes % 60;
  if (hours < 24) {
    return restMinutes == 0 ? '$hours jam' : '$hours jam $restMinutes mnt';
  }
  final days = hours ~/ 24;
  final restHours = hours % 24;
  return restHours == 0 ? '$days hari' : '$days hari $restHours jam';
}

/// Waktu relatif Bahasa Indonesia, mis. `baru saja`, `5 menit lalu`.
String relativeTime(DateTime? time, {DateTime? now}) {
  if (time == null) return 'belum pernah';
  final diff = (now ?? DateTime.now()).difference(time);
  if (diff.isNegative || diff.inSeconds < 45) return 'baru saja';
  if (diff.inMinutes < 60) return '${diff.inMinutes} menit lalu';
  if (diff.inHours < 24) return '${diff.inHours} jam lalu';
  if (diff.inDays < 30) return '${diff.inDays} hari lalu';
  final months = diff.inDays ~/ 30;
  if (months < 12) return '$months bulan lalu';
  return '${diff.inDays ~/ 365} tahun lalu';
}

/// `28/12/2026 14.05` (waktu lokal perangkat).
String formatDateTime(DateTime? time) {
  if (time == null) return '-';
  final local = time.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(local.day)}/${two(local.month)}/${local.year} '
      '${two(local.hour)}.${two(local.minute)}';
}

/// Jam singkat untuk sumbu grafik, mis. `14.05` atau `28/12 14.05`.
String formatChartTime(DateTime time, {bool withDate = false}) {
  final local = time.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final clock = '${two(local.hour)}.${two(local.minute)}';
  return withDate ? '${two(local.day)}/${two(local.month)} $clock' : clock;
}
