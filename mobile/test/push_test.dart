import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vps_monitor/core/providers.dart';
import 'package:vps_monitor/core/push_service.dart';
import 'package:vps_monitor/core/repository.dart';

import 'fakes.dart';

const _owner = AppUser(uid: 'owner-uid-123', email: 'keith@contoh.id');

ProviderContainer _container({
  FakePushService? push,
  FakeVpsRepository? repo,
  FakeAuthRepository? auth,
}) {
  final container = ProviderContainer(
    overrides: [
      firebaseConfiguredProvider.overrideWithValue(true),
      authRepositoryProvider.overrideWithValue(
        auth ?? FakeAuthRepository(_owner),
      ),
      vpsRepositoryProvider.overrideWithValue(repo ?? FakeVpsRepository()),
      pushServiceProvider.overrideWithValue(push ?? FakePushService()),
      pushPlatformProvider.overrideWithValue('android'),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Tunggu auth stream + microtask controller push selesai.
Future<void> _settle(ProviderContainer container) async {
  // StreamProvider auto-dispose: pasang listener agar tetap hidup
  // selama test (di aplikasi, app root yang mendengarkannya).
  final sub = container.listen(authStateProvider, (_, _) {});
  addTearDown(sub.close);
  await container.read(authStateProvider.future);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('resolvePushDisplayStatus', () {
    test('belum dikonfigurasi menang atas semua keadaan lain', () {
      expect(
        resolvePushDisplayStatus(
          configured: false,
          enabled: true,
          permission: PushPermission.granted,
          registered: true,
        ),
        PushDisplayStatus.notConfigured,
      );
    });

    test('toggle mati, izin ditolak, terdaftar, menyiapkan', () {
      expect(
        resolvePushDisplayStatus(
          configured: true,
          enabled: false,
          permission: PushPermission.granted,
          registered: true,
        ),
        PushDisplayStatus.disabledByUser,
      );
      expect(
        resolvePushDisplayStatus(
          configured: true,
          enabled: true,
          permission: PushPermission.denied,
          registered: false,
        ),
        PushDisplayStatus.permissionDenied,
      );
      expect(
        resolvePushDisplayStatus(
          configured: true,
          enabled: true,
          permission: PushPermission.granted,
          registered: true,
        ),
        PushDisplayStatus.registered,
      );
      expect(
        resolvePushDisplayStatus(
          configured: true,
          enabled: true,
          permission: PushPermission.unknown,
          registered: false,
        ),
        PushDisplayStatus.preparing,
      );
    });
  });

  group('PushMessage', () {
    test('payload data alert terparse (node_id/kind)', () {
      final message = PushMessage.fromData(
        {'type': 'alert', 'node_id': 'vps-jakarta', 'kind': 'disk_high'},
        notificationTitle: 'Disk hampir penuh',
        notificationBody: 'Disk / terpakai 92%',
      );
      expect(message.nodeId, 'vps-jakarta');
      expect(message.kind, 'disk_high');
      expect(message.title, 'Disk hampir penuh');
      expect(message.isAlert, isTrue);
    });

    test('payload notifikasi lokal bolak-balik', () {
      const original = PushMessage(
        title: 'VPS offline',
        body: 'Tidak ada data 5 menit',
        type: 'alert',
        nodeId: 'vps-jakarta',
        kind: 'offline',
      );
      final restored = PushMessage.fromPayload(original.toPayload());
      expect(restored.title, original.title);
      expect(restored.nodeId, original.nodeId);
      expect(restored.kind, original.kind);
    });
  });

  group('PushController', () {
    test('tanpa Firebase: status belum dikonfigurasi, tidak daftar', () async {
      final repo = FakeVpsRepository();
      final container = _container(
        push: FakePushService(configured: false),
        repo: repo,
      );
      container.read(pushProvider);
      await _settle(container);
      await container.read(pushProvider.notifier).syncAfterLogin();

      final state = container.read(pushProvider);
      expect(state.displayStatus, PushDisplayStatus.notConfigured);
      expect(repo.registeredDevices, isEmpty);
    });

    test('setelah login: izin diminta dan token terdaftar ke RTDB', () async {
      final repo = FakeVpsRepository();
      final push = FakePushService();
      final container = _container(push: push, repo: repo);
      container.read(pushProvider);
      await _settle(container);
      await container.read(pushProvider.notifier).syncAfterLogin();

      expect(push.permissionRequests, greaterThan(0));
      expect(repo.registeredDevices, ['owner-uid-123/android/token-fcm-palsu']);
      expect(container.read(pushProvider).registered, isTrue);
      expect(
        container.read(pushProvider).displayStatus,
        PushDisplayStatus.registered,
      );
    });

    test('izin ditolak: tidak mendaftar token', () async {
      final repo = FakeVpsRepository();
      final container = _container(
        push: FakePushService(permission: PushPermission.denied),
        repo: repo,
      );
      container.read(pushProvider);
      await _settle(container);
      await container.read(pushProvider.notifier).syncAfterLogin();

      expect(repo.registeredDevices, isEmpty);
      expect(
        container.read(pushProvider).displayStatus,
        PushDisplayStatus.permissionDenied,
      );
    });

    test('token refresh daftar ulang dan mencabut token lama', () async {
      final repo = FakeVpsRepository();
      final push = FakePushService();
      final container = _container(push: push, repo: repo);
      container.read(pushProvider);
      await _settle(container);
      await container.read(pushProvider.notifier).syncAfterLogin();

      push.emitTokenRefresh('token-baru');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(repo.unregisteredDevices, ['owner-uid-123/token-fcm-palsu']);
      expect(repo.registeredDevices.last, 'owner-uid-123/android/token-baru');
    });

    test(
      'toggle mati mencabut device dan tersimpan; nyala daftar lagi',
      () async {
        final repo = FakeVpsRepository();
        final container = _container(repo: repo);
        container.read(pushProvider);
        await _settle(container);
        await container.read(pushProvider.notifier).syncAfterLogin();

        await container.read(pushProvider.notifier).setEnabled(false);
        expect(repo.unregisteredDevices, ['owner-uid-123/token-fcm-palsu']);
        expect(container.read(pushProvider).enabled, isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('vps_push_enabled'), isFalse);

        await container.read(pushProvider.notifier).setEnabled(true);
        expect(repo.registeredDevices, hasLength(2));
        expect(container.read(pushProvider).registered, isTrue);
      },
    );

    test('toggle mati tersimpan dihormati saat mulai', () async {
      SharedPreferences.setMockInitialValues({'vps_push_enabled': false});
      final repo = FakeVpsRepository();
      final container = _container(repo: repo);
      container.read(pushProvider);
      await _settle(container);
      await container.read(pushProvider.notifier).syncAfterLogin();

      expect(container.read(pushProvider).enabled, isFalse);
      expect(repo.registeredDevices, isEmpty);
    });

    test('logout mencabut device', () async {
      final repo = FakeVpsRepository();
      final container = _container(repo: repo);
      container.read(pushProvider);
      await _settle(container);
      await container.read(pushProvider.notifier).syncAfterLogin();

      await container.read(pushProvider.notifier).unregisterForLogout();
      expect(repo.unregisteredDevices, ['owner-uid-123/token-fcm-palsu']);
      expect(container.read(pushProvider).registered, isFalse);
    });

    test('notifikasi uji menulis commands/testPush lewat repository', () async {
      final repo = FakeVpsRepository();
      final container = _container(repo: repo);
      container.read(pushProvider);
      await _settle(container);

      await container.read(pushProvider.notifier).sendTest();
      expect(repo.testPushCount, 1);
      expect(
        container.read(pushProvider).testMessage,
        contains('maksimal ~30 detik'),
      );
    });
  });
}
