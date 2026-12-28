import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/providers.dart';
import 'core/push_service.dart';
import 'core/theme.dart';
import 'core/widgets.dart';
import 'features/auth/login_screen.dart';
import 'features/home/home_shell.dart';
import 'features/node_detail/node_detail_screen.dart';

/// Navigator root, dipakai membuka detail node dari ketukan notifikasi.
final rootNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerPushBackgroundHandler();
  // Tanpa google-services.json / GoogleService-Info.plist inisialisasi
  // gagal: aplikasi menampilkan layar status konfigurasi, tidak crash.
  var firebaseConfigured = false;
  try {
    await Firebase.initializeApp().timeout(const Duration(seconds: 8));
    firebaseConfigured = Firebase.apps.isNotEmpty;
  } catch (_) {
    firebaseConfigured = false;
  }
  final pushService = FirebasePushService();
  try {
    await pushService.initialize().timeout(const Duration(seconds: 5));
  } catch (_) {
    // Push best-effort; jangan tahan splash.
  }
  runApp(
    ProviderScope(
      overrides: [
        firebaseConfiguredProvider.overrideWithValue(firebaseConfigured),
        pushServiceProvider.overrideWithValue(pushService),
      ],
      child: const VpsMonitorApp(),
    ),
  );
}

class VpsMonitorApp extends ConsumerStatefulWidget {
  const VpsMonitorApp({super.key});

  @override
  ConsumerState<VpsMonitorApp> createState() => _VpsMonitorAppState();
}

class _VpsMonitorAppState extends ConsumerState<VpsMonitorApp> {
  StreamSubscription<PushMessage>? _openedSub;

  /// Notifikasi yang diketuk sebelum login selesai (mis. dari
  /// terminated); dibuka begitu sesi aktif.
  PushMessage? _pendingPush;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Aktifkan controller push agar ia mendengar perubahan login.
      ref.read(pushProvider);
      final service = ref.read(pushServiceProvider);
      _openedSub = service.openedMessages.listen(_handleOpenedPush);
      unawaited(_checkInitialPush(service));
    });
  }

  Future<void> _checkInitialPush(PushService service) async {
    final message = await service.initialMessage();
    if (message != null && mounted) _handleOpenedPush(message);
  }

  bool get _isLoggedIn => ref.read(currentUserProvider) != null;

  void _handleOpenedPush(PushMessage message) {
    if (!_isLoggedIn) {
      _pendingPush = message;
      return;
    }
    _openPush(message);
  }

  void _openPush(PushMessage message) {
    // Selalu mendarat di tab Alert; bila node_id ada, lanjut ke
    // detail node di atasnya. Data alert/node tiba lewat stream RTDB.
    //
    // Seluruh mutasi state (pindah tab) dan navigasi ditunda ke akhir
    // frame: callback ini bisa terpanggil saat build/transisi rute
    // sedang berjalan, dan memindah tab atau mendorong rute di tengah
    // frame dapat merusak konsistensi pohon elemen (assertion
    // `_elements.contains(element)` di framework.dart).
    final nodeId = message.nodeId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(homeTabProvider.notifier).select(1);
      if (nodeId != null && nodeId.isNotEmpty) {
        rootNavigatorKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                NodeDetailScreen(nodeId: nodeId, nodeName: 'Detail node'),
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _openedSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeModeProvider);
    final configured = ref.watch(firebaseConfiguredProvider);
    final authAsync = ref.watch(authStateProvider);
    ref.listen(currentUserProvider, (previous, next) {
      if (next != null && previous == null) {
        // Baru login (termasuk auto-login): minta izin notifikasi
        // dan daftarkan token push ke RTDB.
        unawaited(ref.read(pushProvider.notifier).syncAfterLogin());
        if (_pendingPush != null) {
          final pending = _pendingPush!;
          _pendingPush = null;
          _openPush(pending);
        }
      } else if (next == null && previous != null) {
        // Logout: kosongkan rute yang masih tertumpuk (mis. detail
        // node) agar tidak tersisa di atas layar login yang baru, dan
        // hindari `home` berganti di bawah rute yang sedang aktif.
        _pendingPush = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          rootNavigatorKey.currentState?.popUntil((route) => route.isFirst);
        });
      }
    });
    return MaterialApp(
      title: 'VPS Monitor',
      debugShowCheckedModeBanner: false,
      navigatorKey: rootNavigatorKey,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      home: !configured
          ? const FirebaseNotConfiguredScreen()
          : authAsync.when(
              loading: () => const _SplashScreen(),
              error: (error, _) => Scaffold(
                body: ErrorRetry(
                  error: error,
                  onRetry: () => ref.invalidate(authStateProvider),
                ),
              ),
              data: (user) =>
                  user == null ? const LoginScreen() : const HomeShell(),
            ),
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandLogo(size: 84),
            const SizedBox(height: 20),
            const Text(
              'VPS Monitor',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 20),
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
          ],
        ),
      ),
    );
  }
}
