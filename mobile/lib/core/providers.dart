import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'push_service.dart';
import 'repository.dart';

/// True bila Firebase berhasil diinisialisasi di `main` (file
/// google-services.json / GoogleService-Info.plist ada dan valid).
/// Di-override di main dan di test.
final firebaseConfiguredProvider = Provider<bool>((ref) => false);

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => FirebaseAuthRepository(),
);

final vpsRepositoryProvider = Provider<VpsRepository>(
  (ref) => FirebaseVpsRepository(),
);

/// Sesi login Firebase Auth (null = belum login).
/// retry dimatikan pada stream provider: error harus tampil ke UI
/// (dengan tombol coba lagi), bukan ditelan retry otomatis Riverpod.
final authStateProvider = StreamProvider<AppUser?>((ref) {
  if (!ref.watch(firebaseConfiguredProvider)) {
    return Stream.value(null);
  }
  return ref.watch(authRepositoryProvider).authStateChanges();
}, retry: (_, _) => null);

final currentUserProvider = Provider<AppUser?>(
  (ref) => ref.watch(authStateProvider).value,
);

// ---------------------------------------------------------------------------
// Tema
// ---------------------------------------------------------------------------

class ThemeModeController extends Notifier<ThemeMode> {
  static const _key = 'vps_theme_mode';

  @override
  ThemeMode build() {
    Future.microtask(_load);
    return ThemeMode.system;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted) return;
      state = switch (prefs.getString(_key)) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (_) {
      // Preferensi gagal dibaca: tetap ikuti sistem.
    }
  }

  Future<void> set(ThemeMode mode) async {
    state = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, mode.name);
    } catch (_) {
      // Pilihan tetap berlaku selama sesi ini.
    }
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

// ---------------------------------------------------------------------------
// Data node / alert / detail / history (stream RTDB)
// ---------------------------------------------------------------------------

/// Semua node owner dari stream `users/{uid}/nodes`.
/// Retry dari UI cukup `ref.invalidate(nodesProvider)`.
final nodesProvider = StreamProvider<List<VpsNode>>((ref) {
  final user = ref.watch(currentUserProvider);
  if (user == null) return Stream.value(const []);
  return ref.watch(vpsRepositoryProvider).watchNodes(user.uid);
}, retry: (_, _) => null);

/// Alert gabungan semua node (turunan stream nodes yang sama).
final alertsProvider = Provider<List<AlertItem>>((ref) {
  final nodes = ref.watch(nodesProvider).value ?? const <VpsNode>[];
  return allAlerts(nodes);
});

final activeAlertCountProvider = Provider<int>(
  (ref) => ref.watch(alertsProvider).where((a) => a.active).length,
);

/// Satu node untuk layar detail (null = node tidak ada/dihapus).
final nodeDetailProvider = StreamProvider.autoDispose.family<VpsNode?, String>((
  ref,
  nodeId,
) {
  final user = ref.watch(currentUserProvider);
  if (user == null) return Stream.value(null);
  return ref.watch(vpsRepositoryProvider).watchNode(user.uid, nodeId);
}, retry: (_, _) => null);

/// Perintah restart satu node (stream `nodes/{nodeId}/commands`),
/// terbaru dulu. Status inline di baris container mengikuti stream ini.
final nodeCommandsProvider = StreamProvider.autoDispose
    .family<List<ContainerCommand>, String>((ref, nodeId) {
      final user = ref.watch(currentUserProvider);
      if (user == null) return Stream.value(const []);
      return ref.watch(vpsRepositoryProvider).watchCommands(user.uid, nodeId);
    }, retry: (_, _) => null);

typedef HistoryArgs = ({String nodeId, String range});

Duration historyRangeDuration(String range) => switch (range) {
  '6h' => const Duration(hours: 6),
  '24h' => const Duration(hours: 24),
  '7d' => const Duration(days: 7),
  _ => const Duration(hours: 1),
};

final historyProvider = StreamProvider.autoDispose
    .family<List<HistoryPoint>, HistoryArgs>((ref, args) {
      final user = ref.watch(currentUserProvider);
      if (user == null) return Stream.value(const []);
      return ref
          .watch(vpsRepositoryProvider)
          .watchHistory(
            user.uid,
            args.nodeId,
            historyRangeDuration(args.range),
          );
    }, retry: (_, _) => null);

// ---------------------------------------------------------------------------
// Navigasi bawah
// ---------------------------------------------------------------------------

class HomeTabController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) => state = index;
}

final homeTabProvider = NotifierProvider<HomeTabController, int>(
  HomeTabController.new,
);

// ---------------------------------------------------------------------------
// Push FCM
// ---------------------------------------------------------------------------

final pushServiceProvider = Provider<PushService>(
  (ref) => FirebasePushService(),
);

/// Platform untuk registrasi device; provider terpisah agar bisa
/// di-override di test.
final pushPlatformProvider = Provider<String?>(
  (ref) => pushPlatformName(defaultTargetPlatform),
);

class PushState {
  const PushState({
    this.enabled = true,
    this.configured = false,
    this.permission = PushPermission.unknown,
    this.registered = false,
    this.token,
    this.busy = false,
    this.errorMessage,
    this.testBusy = false,
    this.testMessage,
  });

  /// Toggle pengguna (tersimpan di SharedPreferences).
  final bool enabled;

  /// Firebase terkonfigurasi di build ini.
  final bool configured;
  final PushPermission permission;

  /// Token perangkat ini sudah ditulis ke `devices/{sha256(token)}`.
  final bool registered;
  final String? token;
  final bool busy;
  final String? errorMessage;
  final bool testBusy;

  /// Hasil permintaan notifikasi uji (sukses/gagal), siap tampil.
  final String? testMessage;

  PushDisplayStatus get displayStatus => resolvePushDisplayStatus(
    configured: configured,
    enabled: enabled,
    permission: permission,
    registered: registered,
  );

  PushState copyWith({
    bool? enabled,
    bool? configured,
    PushPermission? permission,
    bool? registered,
    String? token,
    bool clearToken = false,
    bool? busy,
    String? errorMessage,
    bool clearError = false,
    bool? testBusy,
    String? testMessage,
    bool clearTest = false,
  }) => PushState(
    enabled: enabled ?? this.enabled,
    configured: configured ?? this.configured,
    permission: permission ?? this.permission,
    registered: registered ?? this.registered,
    token: clearToken ? null : (token ?? this.token),
    busy: busy ?? this.busy,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    testBusy: testBusy ?? this.testBusy,
    testMessage: clearTest ? null : (testMessage ?? this.testMessage),
  );
}

class PushController extends Notifier<PushState> {
  static const _enabledKey = 'vps_push_enabled';

  StreamSubscription<String>? _tokenRefreshSub;
  bool _syncing = false;
  String? _registeredToken;
  String? _registeredUid;

  @override
  PushState build() {
    final service = ref.watch(pushServiceProvider);
    _tokenRefreshSub?.cancel();
    _tokenRefreshSub = service.tokenRefresh.listen(_onTokenRefresh);
    ref.onDispose(() => _tokenRefreshSub?.cancel());
    Future.microtask(() async {
      await _loadEnabled();
      if (ref.mounted && ref.read(currentUserProvider) != null) {
        await syncAfterLogin();
      }
    });
    return PushState(configured: service.isConfigured);
  }

  Future<void> _loadEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted) return;
      state = state.copyWith(
        enabled: prefs.getBool(_enabledKey) ?? true,
        configured: ref.read(pushServiceProvider).isConfigured,
      );
    } catch (_) {
      // Default aktif.
    }
  }

  String? get _uid => ref.read(currentUserProvider)?.uid;

  /// Dipanggil setelah login (termasuk auto-login): minta izin,
  /// ambil token, tulis ke `users/{uid}/devices/{sha256(token)}`.
  Future<void> syncAfterLogin() async {
    if (_syncing) return;
    _syncing = true;
    try {
      final service = ref.read(pushServiceProvider);
      state = state.copyWith(
        configured: service.isConfigured,
        clearError: true,
      );
      if (!service.isConfigured || !state.enabled || _uid == null) return;
      state = state.copyWith(busy: true);
      final permission = await service.requestPermission();
      if (!ref.mounted) return;
      state = state.copyWith(permission: permission);
      if (!permission.allowsNotifications) {
        state = state.copyWith(registered: false, busy: false);
        return;
      }
      final token = await service.token();
      if (!ref.mounted) return;
      if (token == null) {
        state = state.copyWith(registered: false, busy: false);
        return;
      }
      await _register(token);
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          registered: false,
          errorMessage: e is AppException
              ? e.message
              : 'Gagal mendaftarkan notifikasi push.',
        );
      }
    } finally {
      _syncing = false;
      if (ref.mounted) state = state.copyWith(busy: false);
    }
  }

  Future<void> _register(String token) async {
    final uid = _uid;
    final platform = ref.read(pushPlatformProvider);
    if (uid == null || platform == null) {
      state = state.copyWith(registered: false, token: token);
      return;
    }
    if (_registeredToken == token && _registeredUid == uid) {
      // Sudah terdaftar (auto-sync + sync eksplisit bisa tumpang tindih).
      if (ref.mounted) {
        state = state.copyWith(
          registered: true,
          token: token,
          clearError: true,
        );
      }
      return;
    }
    // Token berganti: cabut entri lama agar tidak menumpuk.
    final oldToken = _registeredToken;
    if (oldToken != null && oldToken != token && _registeredUid == uid) {
      try {
        await ref
            .read(vpsRepositoryProvider)
            .unregisterDevice(ownerUid: uid, token: oldToken);
      } catch (_) {
        // Best-effort; entri lama akan kedaluwarsa sendiri di agent.
      }
    }
    await ref
        .read(vpsRepositoryProvider)
        .registerDevice(ownerUid: uid, token: token, platform: platform);
    _registeredToken = token;
    _registeredUid = uid;
    if (ref.mounted) {
      state = state.copyWith(registered: true, token: token, clearError: true);
    }
  }

  void _onTokenRefresh(String token) {
    if (!state.enabled || _uid == null) return;
    unawaited(
      _register(token).catchError((Object e) {
        if (ref.mounted) {
          state = state.copyWith(
            registered: false,
            errorMessage: e is AppException
                ? e.message
                : 'Gagal memperbarui token notifikasi.',
          );
        }
      }),
    );
  }

  Future<void> _unregister() async {
    final uid = _registeredUid ?? _uid;
    var token = _registeredToken ?? state.token;
    token ??= await ref.read(pushServiceProvider).token();
    if (uid != null && token != null) {
      await ref
          .read(vpsRepositoryProvider)
          .unregisterDevice(ownerUid: uid, token: token);
    }
    _registeredToken = null;
    _registeredUid = null;
    if (ref.mounted) state = state.copyWith(registered: false);
  }

  /// Toggle terima notifikasi; pilihan tersimpan. Mematikan mencabut
  /// perangkat ini dari RTDB, menyalakan mendaftar ulang.
  Future<void> setEnabled(bool enabled) async {
    state = state.copyWith(enabled: enabled, busy: true, clearError: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, enabled);
    } catch (_) {
      // Pilihan tetap berlaku selama sesi ini.
    }
    try {
      if (enabled) {
        await syncAfterLogin();
      } else {
        await _unregister();
      }
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          errorMessage: e is AppException
              ? e.message
              : 'Gagal mengubah pengaturan notifikasi.',
        );
      }
    } finally {
      if (ref.mounted) state = state.copyWith(busy: false);
    }
  }

  /// Cabut device sebelum logout (selagi sesi masih berlaku).
  Future<void> unregisterForLogout() async {
    try {
      await _unregister();
    } catch (_) {
      // Best-effort: logout tidak boleh tertahan.
    }
    if (ref.mounted) {
      state = state.copyWith(registered: false, clearToken: true);
    }
  }

  /// Tulis `commands/testPush`; agent online mengirim push uji
  /// maksimal sekitar satu interval agent (~30 detik).
  Future<void> sendTest() async {
    final uid = _uid;
    if (uid == null || state.testBusy) return;
    state = state.copyWith(testBusy: true, clearTest: true);
    try {
      await ref.read(vpsRepositoryProvider).requestTestPush(uid);
      if (ref.mounted) {
        state = state.copyWith(
          testMessage:
              'Permintaan terkirim. Notifikasi uji tiba maksimal '
              '~30 detik bila ada agent online dan FCM terkonfigurasi '
              'di VPS.',
        );
      }
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          testMessage: e is AppException
              ? e.message
              : 'Gagal mengirim permintaan notifikasi uji.',
        );
      }
    } finally {
      if (ref.mounted) state = state.copyWith(testBusy: false);
    }
  }
}

final pushProvider = NotifierProvider<PushController, PushState>(
  PushController.new,
);
