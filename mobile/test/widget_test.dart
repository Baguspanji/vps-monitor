import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vps_monitor/core/models.dart';
import 'package:vps_monitor/core/providers.dart';
import 'package:vps_monitor/core/repository.dart';
import 'package:vps_monitor/core/theme.dart';
import 'package:vps_monitor/core/widgets.dart';
import 'package:vps_monitor/features/alerts/alerts_screen.dart';
import 'package:vps_monitor/features/auth/login_screen.dart';
import 'package:vps_monitor/features/dashboard/dashboard_screen.dart';
import 'package:vps_monitor/features/node_detail/node_detail_screen.dart';
import 'package:vps_monitor/features/settings/settings_screen.dart';

import 'fakes.dart';

const _owner = AppUser(uid: 'owner-uid-123', email: 'keith@contoh.id');

Widget _app({
  required Widget home,
  FakeAuthRepository? auth,
  FakeVpsRepository? repo,
  bool configured = true,
}) {
  return ProviderScope(
    overrides: [
      firebaseConfiguredProvider.overrideWithValue(configured),
      authRepositoryProvider.overrideWithValue(
        auth ?? FakeAuthRepository(_owner),
      ),
      vpsRepositoryProvider.overrideWithValue(repo ?? FakeVpsRepository()),
      pushServiceProvider.overrideWithValue(FakePushService()),
      pushPlatformProvider.overrideWithValue('android'),
    ],
    child: MaterialApp(theme: AppTheme.light(), home: home),
  );
}

/// Pompa beberapa frame; dipakai layar dengan titik online berdenyut
/// (animasi tak berujung membuat pumpAndSettle tidak pernah selesai).
Future<void> _pumpFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('dashboard menampilkan kartu node dari stream palsu', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        home: const DashboardScreen(active: false),
        repo: FakeVpsRepository([sampleNode()]),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byType(BrandLogo), findsOneWidget);
    expect(find.text('VPS Monitor'), findsOneWidget);
    expect(find.text('RINGKASAN'), findsOneWidget);
    expect(find.text('1 dari 1 node online'), findsOneWidget);
    expect(find.text('VPS Jakarta'), findsOneWidget);
    expect(find.text('jakarta-1'), findsOneWidget);
    expect(find.text('Online'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('3/4 container'), findsOneWidget);
    expect(find.text('1 alert aktif'), findsOneWidget);
    expect(find.textContaining('Terakhir terlihat'), findsOneWidget);
  });

  testWidgets('dashboard kosong mengarahkan ke Pengaturan', (tester) async {
    await tester.pumpWidget(_app(home: const DashboardScreen(active: false)));
    await tester.pumpAndSettle();

    expect(find.text('Belum ada node'), findsOneWidget);
    expect(find.textContaining('di tab Pengaturan'), findsOneWidget);
    expect(find.text('Ke Pengaturan'), findsOneWidget);
  });

  testWidgets('dashboard error menampilkan tombol coba lagi', (tester) async {
    final repo = FakeVpsRepository()
      ..nodesError = const AppException('Akses ditolak. Periksa rules.');
    await tester.pumpWidget(
      _app(home: const DashboardScreen(active: false), repo: repo),
    );
    await tester.pumpAndSettle();

    expect(find.text('Gagal memuat data'), findsOneWidget);
    expect(find.text('Coba lagi'), findsOneWidget);
  });

  testWidgets('login email/kata sandi dan mode daftar', (tester) async {
    final auth = FakeAuthRepository();
    await tester.pumpWidget(_app(home: const LoginScreen(), auth: auth));
    await tester.pumpAndSettle();

    expect(find.byType(BrandLogo), findsOneWidget);
    expect(find.text('VPS Monitor'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Masuk'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Email'),
      'keith@contoh.id',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Kata sandi'),
      'rahasia123',
    );
    await tester.tap(find.text('Masuk'));
    await tester.pumpAndSettle();
    expect(auth.lastSignInEmail, 'keith@contoh.id');

    // Mode daftar menampilkan konfirmasi kata sandi.
    await tester.tap(find.text('Belum punya akun? Daftar'));
    await tester.pumpAndSettle();
    expect(find.text('Ulangi kata sandi'), findsOneWidget);
    expect(find.text('Daftar akun'), findsOneWidget);
  });

  testWidgets('login salah menampilkan error Bahasa Indonesia', (tester) async {
    final auth = FakeAuthRepository()
      ..signInError = const AppException('Email atau kata sandi salah.');
    await tester.pumpWidget(_app(home: const LoginScreen(), auth: auth));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Email'),
      'keith@contoh.id',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Kata sandi'),
      'salah',
    );
    await tester.tap(find.text('Masuk'));
    await tester.pumpAndSettle();
    expect(find.text('Email atau kata sandi salah.'), findsOneWidget);
  });

  testWidgets('layar status bila Firebase belum terkonfigurasi', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(home: const FirebaseNotConfiguredScreen(), configured: false),
    );
    await tester.pumpAndSettle();

    expect(find.text('Firebase belum terkonfigurasi'), findsOneWidget);
    expect(find.textContaining('google-services.json'), findsWidgets);
    expect(find.textContaining('com.baguspanji.monvps'), findsOneWidget);
  });

  testWidgets('alert aktif tampil dengan nama node dan bisa di-ack', (
    tester,
  ) async {
    final repo = FakeVpsRepository([sampleNode()]);
    await tester.pumpWidget(
      _app(home: const AlertsScreen(active: false), repo: repo),
    );
    await tester.pumpAndSettle();

    expect(find.text('Disk hampir penuh'), findsOneWidget);
    expect(find.text('0 kritis'), findsOneWidget);
    expect(find.text('1 peringatan'), findsOneWidget);
    expect(find.textContaining('VPS Jakarta'), findsOneWidget);
    await tester.tap(find.text('Tandai dibaca'));
    await tester.pumpAndSettle();
    expect(repo.acked, ['vps-jakarta/disk-high']);
  });

  testWidgets('pengaturan menampilkan email, UID owner, dan node', (
    tester,
  ) async {
    // Layar tinggi agar seluruh daftar pengaturan ter-build.
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        home: const SettingsScreen(),
        repo: FakeVpsRepository([sampleNode()]),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('keith@contoh.id'), findsOneWidget);
    expect(find.text('owner-uid-123'), findsOneWidget);
    expect(find.text('VPS Jakarta'), findsOneWidget);
    expect(find.text('Tentang'), findsOneWidget);
    expect(find.byType(BrandLogo), findsOneWidget);
    expect(find.text('Versi 2.1.0 (4)'), findsOneWidget);
    expect(find.text('com.baguspanji.monvps'), findsOneWidget);
    expect(find.text('Keluar'), findsOneWidget);
  });
  group('detail node + restart container', () {
    Future<void> pumpDetail(
      WidgetTester tester,
      FakeVpsRepository repo, {
      String nodeName = 'VPS Jakarta',
    }) async {
      tester.view.physicalSize = const Size(900, 3400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(
          home: NodeDetailScreen(nodeId: 'vps-jakarta', nodeName: nodeName),
          repo: repo,
        ),
      );
      await _pumpFrames(tester);
    }

    Finder restartButtons() => find.widgetWithText(OutlinedButton, 'Restart');

    testWidgets('dialog konfirmasi, pending, lalu berhasil', (tester) async {
      final repo = FakeVpsRepository([sampleNode()]);
      await pumpDetail(tester, repo);

      expect(find.text('web'), findsOneWidget);
      expect(find.text('Sehat'), findsOneWidget);
      // Container exited: tombol nonaktif + alasan.
      expect(
        find.text('Container berhenti, tidak perlu di-restart.'),
        findsOneWidget,
      );
      expect(
        tester.widget<OutlinedButton>(restartButtons().last).onPressed,
        isNull,
      );

      // Batal: tidak ada perintah terkirim.
      await tester.tap(restartButtons().first);
      await _pumpFrames(tester);
      expect(find.text('Restart container?'), findsOneWidget);
      expect(find.textContaining('"web"'), findsOneWidget);
      expect(find.textContaining('"VPS Jakarta"'), findsOneWidget);
      expect(find.textContaining('dihentikan sesaat'), findsOneWidget);
      await tester.tap(find.text('Batal'));
      await _pumpFrames(tester);
      expect(repo.restartRequests, isEmpty);

      // Konfirmasi: perintah terkirim, status pending inline,
      // tombol nonaktif selama pending.
      await tester.tap(restartButtons().first);
      await _pumpFrames(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await _pumpFrames(tester);
      expect(repo.restartRequests, ['vps-jakarta/a/web']);
      expect(find.text('Menunggu agent…'), findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(restartButtons().first).onPressed,
        isNull,
      );

      // Agent menjalankan lalu selesai.
      final now = DateTime.now().millisecondsSinceEpoch;
      repo.emitCommands('vps-jakarta', [
        ContainerCommand(
          id: 'cmd-fake-1',
          action: 'restart',
          containerId: 'a',
          containerName: 'web',
          requestedAtMillis: now,
          status: 'running',
        ),
      ]);
      await _pumpFrames(tester);
      expect(find.text('Me-restart container…'), findsOneWidget);

      repo.emitCommands('vps-jakarta', [
        ContainerCommand(
          id: 'cmd-fake-1',
          action: 'restart',
          containerId: 'a',
          containerName: 'web',
          requestedAtMillis: now,
          status: 'done',
          completedAtMillis: now,
        ),
      ]);
      await _pumpFrames(tester);
      expect(find.text('Restart berhasil.'), findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(restartButtons().first).onPressed,
        isNotNull,
      );
    });

    testWidgets('status gagal dari agent tampil inline', (tester) async {
      final repo = FakeVpsRepository([sampleNode()]);
      final now = DateTime.now().millisecondsSinceEpoch;
      repo.emitCommands('vps-jakarta', [
        ContainerCommand(
          id: 'cmd-1',
          action: 'restart',
          containerId: 'a',
          containerName: 'web',
          requestedAtMillis: now,
          status: 'failed',
          resultMessage: 'container tidak ditemukan di Docker',
          completedAtMillis: now,
        ),
      ]);
      await pumpDetail(tester, repo);
      expect(
        find.text('Gagal: container tidak ditemukan di Docker'),
        findsOneWidget,
      );
    });

    testWidgets('pending tanpa respons >2 menit tampil kedaluwarsa', (
      tester,
    ) async {
      final repo = FakeVpsRepository([sampleNode()]);
      repo.emitCommands('vps-jakarta', [
        ContainerCommand(
          id: 'cmd-1',
          action: 'restart',
          containerId: 'a',
          containerName: 'web',
          requestedAtMillis:
              DateTime.now().millisecondsSinceEpoch - 5 * 60 * 1000,
          status: 'pending',
        ),
      ]);
      await pumpDetail(tester, repo);
      expect(
        find.text('Agent tidak merespons — perintah kedaluwarsa. Coba lagi.'),
        findsOneWidget,
      );
      // Boleh mencoba lagi setelah timeout UI.
      expect(
        tester.widget<OutlinedButton>(restartButtons().first).onPressed,
        isNotNull,
      );
    });

    testWidgets('node offline: tombol nonaktif + penjelasan', (tester) async {
      final repo = FakeVpsRepository([offlineNode()]);
      await pumpDetail(tester, repo);
      expect(find.textContaining('Node offline'), findsWidgets);
      expect(find.text('Node offline, restart tidak tersedia.'), findsWidgets);
      for (final button in tester.widgetList<OutlinedButton>(
        restartButtons(),
      )) {
        expect(button.onPressed, isNull);
      }
    });

    testWidgets('gagal menulis perintah tampil jelas di kartu', (tester) async {
      final repo = FakeVpsRepository([sampleNode()])
        ..restartError = const AppException(
          'Akses ditolak. Periksa rules Realtime Database.',
        );
      await pumpDetail(tester, repo);
      await tester.tap(restartButtons().first);
      await _pumpFrames(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await _pumpFrames(tester);
      expect(
        find.textContaining('Gagal mengirim perintah restart'),
        findsWidgets,
      );
      expect(find.textContaining('Akses ditolak'), findsWidgets);
      expect(repo.restartRequests, isEmpty);
    });
  });
}
