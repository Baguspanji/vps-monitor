import 'package:flutter_test/flutter_test.dart';
import 'package:vps_monitor/core/format.dart';

void main() {
  group('formatBytes', () {
    test('satuan dasar sampai TB', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1024), '1 KB');
      expect(formatBytes(1536), '1,5 KB');
      expect(formatBytes(5 * 1024 * 1024), '5 MB');
      expect(formatBytes(2.5 * 1024 * 1024 * 1024), '2,5 GB');
      expect(formatBytes(3 * 1024 * 1024 * 1024 * 1024), '3 TB');
      expect(formatBytes(null), '-');
    });
  });

  group('formatBps & persen', () {
    test('bps memakai satuan byte per detik', () {
      expect(formatBps(125000), '122,1 KB/dtk');
      expect(formatBps(0), '0 B/dtk');
      expect(formatBps(null), '-');
    });

    test('persen desimal koma', () {
      expect(formatPercent(42.5), '42,5%');
      expect(formatPercent(42), '42%');
      expect(formatPercent(null), '-');
      expect(formatDecimal(0.42), '0,42');
    });
  });

  group('formatUptime', () {
    test('hari, jam, menit, detik', () {
      expect(formatUptime(45), '45 dtk');
      expect(formatUptime(12 * 60), '12 mnt');
      expect(formatUptime(5 * 3600 + 12 * 60), '5 jam 12 mnt');
      expect(formatUptime(3 * 86400 + 4 * 3600), '3 hari 4 jam');
      expect(formatUptime(2 * 86400), '2 hari');
      expect(formatUptime(null), '-');
    });
  });

  group('relativeTime', () {
    final now = DateTime(2026, 12, 28, 14, 0);

    test('bahasa Indonesia', () {
      expect(relativeTime(null, now: now), 'belum pernah');
      expect(
        relativeTime(now.subtract(const Duration(seconds: 20)), now: now),
        'baru saja',
      );
      expect(
        relativeTime(now.subtract(const Duration(minutes: 5)), now: now),
        '5 menit lalu',
      );
      expect(
        relativeTime(now.subtract(const Duration(hours: 3)), now: now),
        '3 jam lalu',
      );
      expect(
        relativeTime(now.subtract(const Duration(days: 2)), now: now),
        '2 hari lalu',
      );
    });
  });
}
