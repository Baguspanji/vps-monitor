import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vps_monitor/core/providers.dart';
import 'package:vps_monitor/core/repository.dart';
import 'package:vps_monitor/core/theme.dart';
import 'package:vps_monitor/features/alerts/alerts_screen.dart';
import 'package:vps_monitor/features/auth/login_screen.dart';
import 'package:vps_monitor/features/dashboard/dashboard_screen.dart';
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
    await tester.pumpAndSettle();

    expect(find.text('Dashboard'), findsOneWidget);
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
    expect(find.text('Keluar'), findsOneWidget);
  });
}
