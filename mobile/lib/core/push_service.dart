import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Channel notifikasi Android untuk alert VPS. Id ini harus sama dengan
/// `android_channel_id` yang dikirim agent dan meta-data
/// `com.google.firebase.messaging.default_notification_channel_id`
/// di AndroidManifest.
const String pushChannelId = 'alerts';
const String pushChannelName = 'Alert VPS';
const String pushChannelDescription =
    'Alert VPS offline, disk/RAM/CPU tinggi, dan container bermasalah.';

/// Izin notifikasi perangkat, disederhanakan dari status FCM.
enum PushPermission { granted, provisional, denied, notDetermined, unknown }

extension PushPermissionX on PushPermission {
  bool get allowsNotifications =>
      this == PushPermission.granted || this == PushPermission.provisional;
}

/// Satu pesan push alert dari agent.
///
/// Payload data agent: `type=alert`, `node_id`, `kind` (alert_id opsional).
/// Judul/isi diambil dari payload `notification` bila ada, atau dari
/// `data.title`/`data.body` untuk pesan data-only.
class PushMessage {
  const PushMessage({
    this.title = '',
    this.body = '',
    this.type = '',
    this.alertId,
    this.nodeId,
    this.kind = '',
  });

  factory PushMessage.fromData(
    Map<String, String> data, {
    String? notificationTitle,
    String? notificationBody,
  }) => PushMessage(
    title: notificationTitle ?? data['title'] ?? '',
    body: notificationBody ?? data['body'] ?? '',
    type: data['type'] ?? '',
    alertId: _emptyToNull(data['alert_id']),
    nodeId: _emptyToNull(data['node_id']),
    kind: data['kind'] ?? '',
  );

  /// Payload notifikasi lokal (JSON) saat notifikasi foreground diketuk.
  factory PushMessage.fromPayload(Map<String, String> payload) =>
      PushMessage.fromData(payload);

  final String title;
  final String body;
  final String type;
  final String? alertId;
  final String? nodeId;
  final String kind;

  bool get isAlert => type == 'alert' || alertId != null || nodeId != null;

  Map<String, String> toPayload() => {
    'title': title,
    'body': body,
    'type': type,
    'alert_id': ?alertId,
    'node_id': ?nodeId,
    'kind': kind,
  };
}

String? _emptyToNull(String? value) =>
    (value == null || value.trim().isEmpty) ? null : value.trim();

/// Platform yang ditulis ke `devices/{key}.platform`; null di platform
/// lain (mis. desktop/web) sehingga registrasi dilewati.
String? pushPlatformName(TargetPlatform platform) => switch (platform) {
  TargetPlatform.android => 'android',
  TargetPlatform.iOS => 'ios',
  _ => null,
};

/// Status push siap tampil di Pengaturan.
enum PushDisplayStatus {
  /// Firebase belum dikonfigurasi di build ini (file konfigurasi absen).
  notConfigured,

  /// Pengguna mematikan toggle push.
  disabledByUser,

  /// Izin notifikasi ditolak perangkat.
  permissionDenied,

  /// Perangkat terdaftar di RTDB `devices/{sha256(token)}`.
  registered,

  /// Sedang menyiapkan / belum terdaftar (mis. token belum didapat).
  preparing,
}

/// Tentukan status tampil dari keadaan push saat ini. Fungsi murni
/// agar mudah diuji tanpa Firebase.
PushDisplayStatus resolvePushDisplayStatus({
  required bool configured,
  required bool enabled,
  required PushPermission permission,
  required bool registered,
}) {
  if (!configured) return PushDisplayStatus.notConfigured;
  if (!enabled) return PushDisplayStatus.disabledByUser;
  if (permission == PushPermission.denied) {
    return PushDisplayStatus.permissionDenied;
  }
  if (registered) return PushDisplayStatus.registered;
  return PushDisplayStatus.preparing;
}

/// Kontrak layanan push agar mudah diganti fake di test.
///
/// Semua metode aman dipanggil walau Firebase belum dikonfigurasi:
/// [initialize] mengembalikan false dan metode lain no-op/null.
abstract interface class PushService {
  /// True bila Firebase berhasil diinisialisasi (file konfigurasi ada).
  bool get isConfigured;

  /// Inisialisasi best-effort; false bila konfigurasi Firebase absen.
  Future<bool> initialize();

  /// Minta izin notifikasi (Android 13+ / iOS).
  Future<PushPermission> requestPermission();

  /// Status izin saat ini tanpa memunculkan prompt.
  Future<PushPermission> permissionStatus();

  /// Token FCM perangkat ini; null bila belum dikonfigurasi/gagal.
  Future<String?> token();

  /// Token baru setiap FCM me-refresh token perangkat.
  Stream<String> get tokenRefresh;

  /// Pesan yang tiba saat aplikasi di foreground (sudah ditampilkan
  /// sebagai notifikasi lokal oleh implementasi).
  Stream<PushMessage> get foregroundMessages;

  /// Notifikasi yang diketuk saat aplikasi background/foreground.
  Stream<PushMessage> get openedMessages;

  /// Notifikasi yang membuka aplikasi dari keadaan terminated.
  Future<PushMessage?> initialMessage();
}

PushMessage _messageFromRemote(RemoteMessage message) => PushMessage.fromData(
  message.data.map((key, value) => MapEntry(key, value?.toString() ?? '')),
  notificationTitle: message.notification?.title,
  notificationBody: message.notification?.body,
);

Future<void> _showLocalNotification(
  FlutterLocalNotificationsPlugin local,
  PushMessage message,
) async {
  await local.show(
    id:
        Object.hash(message.alertId, message.nodeId, message.title) &
        0x7fffffff,
    title: message.title.isEmpty ? pushChannelName : message.title,
    body: message.body,
    notificationDetails: const NotificationDetails(
      android: AndroidNotificationDetails(
        pushChannelId,
        pushChannelName,
        channelDescription: pushChannelDescription,
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      ),
    ),
    payload: jsonEncode(message.toPayload()),
  );
}

const _localInitSettings = InitializationSettings(
  android: AndroidInitializationSettings('@mipmap/ic_launcher'),
  iOS: DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  ),
);

/// Handler push saat aplikasi background/terminated.
///
/// Wajib top-level dan didaftarkan sedini mungkin di `main`. Pesan
/// dengan payload `notification` ditampilkan sistem sendiri di Android,
/// jadi handler ini hanya menampilkan notifikasi lokal untuk pesan
/// data-only yang membawa title/body di `data`, agar tidak dobel.
/// Semua dibungkus try/catch: tanpa konfigurasi Firebase handler diam.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundMessageHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {
    return;
  }
  if (message.notification != null) return;
  final push = _messageFromRemote(message);
  if (push.title.isEmpty && push.body.isEmpty) return;
  try {
    final local = FlutterLocalNotificationsPlugin();
    await local.initialize(settings: _localInitSettings);
    await _showLocalNotification(local, push);
  } catch (_) {
    // Background isolate: kegagalan menampilkan tidak boleh crash.
  }
}

/// Daftarkan [firebaseBackgroundMessageHandler]. Aman dipanggil sebelum
/// Firebase terkonfigurasi; handler-nya sendiri yang menjaga diri.
void registerPushBackgroundHandler() {
  try {
    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundMessageHandler);
  } catch (_) {
    // Plugin belum siap di platform ini; fitur lain tidak terpengaruh.
  }
}

/// Implementasi [PushService] berbasis Firebase Cloud Messaging +
/// flutter_local_notifications untuk tampilan foreground.
///
/// Tanpa `google-services.json` / `GoogleService-Info.plist`,
/// [initialize] mengembalikan false dan semua metode lain no-op,
/// sehingga aplikasi tetap berjalan normal dan push berstatus
/// "belum dikonfigurasi".
class FirebasePushService implements PushService {
  FirebasePushService({FlutterLocalNotificationsPlugin? localNotifications})
    : _local = localNotifications ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _local;
  final _foreground = StreamController<PushMessage>.broadcast();
  final _opened = StreamController<PushMessage>.broadcast();
  final _tokenRefresh = StreamController<String>.broadcast();

  bool _configured = false;
  bool _localReady = false;
  bool _listenersReady = false;
  Future<bool>? _initializing;

  @override
  bool get isConfigured => _configured;

  FirebaseMessaging? get _messaging =>
      _configured ? FirebaseMessaging.instance : null;

  @override
  Future<bool> initialize() {
    if (_configured) return Future.value(true);
    return _initializing ??= _doInitialize().whenComplete(() {
      _initializing = null;
    });
  }

  Future<bool> _doInitialize() async {
    await _initLocalNotifications();
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      _configured = true;
    } catch (_) {
      // Belum ada konfigurasi Firebase di build ini. Bukan error bagi
      // pengguna; status push ditampilkan "belum dikonfigurasi".
      _configured = false;
      return false;
    }
    try {
      // Foreground ditampilkan sendiri via notifikasi lokal agar
      // perilaku Android/iOS sama dan tidak dobel.
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
            alert: false,
            badge: false,
            sound: false,
          );
    } catch (_) {
      // Opsi presentasi gagal diatur; push tetap bisa diterima.
    }
    _initListeners();
    return true;
  }

  void _initListeners() {
    if (_listenersReady) return;
    _listenersReady = true;
    FirebaseMessaging.onMessage.listen((message) async {
      final push = _messageFromRemote(message);
      _foreground.add(push);
      if (push.title.isEmpty && push.body.isEmpty) return;
      try {
        await _showLocalNotification(_local, push);
      } catch (_) {
        // Gagal menampilkan notifikasi lokal tidak boleh mengganggu app.
      }
    });
    FirebaseMessaging.onMessageOpenedApp.listen((message) {
      _opened.add(_messageFromRemote(message));
    });
    // Lewat controller sendiri agar subscriber yang datang sebelum
    // Firebase terkonfigurasi tetap menerima token refresh berikutnya.
    // Agent mengharapkan token FCM klasik; registrasi FID
    // (register/onRegistered) sengaja tidak diaktifkan.
    // ignore: deprecated_member_use
    FirebaseMessaging.instance.onTokenRefresh.listen(_tokenRefresh.add);
  }

  Future<void> _initLocalNotifications() async {
    if (_localReady) return;
    try {
      await _local.initialize(
        settings: _localInitSettings,
        onDidReceiveNotificationResponse: (response) {
          final payload = response.payload;
          if (payload == null || payload.isEmpty) return;
          try {
            final decoded = jsonDecode(payload);
            if (decoded is Map) {
              _opened.add(
                PushMessage.fromPayload(
                  decoded.map(
                    (key, value) =>
                        MapEntry(key.toString(), value?.toString() ?? ''),
                  ),
                ),
              );
            }
          } catch (_) {
            // Payload rusak: abaikan ketukan ini.
          }
        },
      );
      final android = _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await android?.createNotificationChannel(
        const AndroidNotificationChannel(
          pushChannelId,
          pushChannelName,
          description: pushChannelDescription,
          importance: Importance.high,
        ),
      );
      _localReady = true;
    } catch (_) {
      _localReady = false;
    }
  }

  PushPermission _mapStatus(AuthorizationStatus status) => switch (status) {
    AuthorizationStatus.authorized => PushPermission.granted,
    AuthorizationStatus.provisional => PushPermission.provisional,
    AuthorizationStatus.denied ||
    AuthorizationStatus.deniedPermanently => PushPermission.denied,
    AuthorizationStatus.notDetermined => PushPermission.notDetermined,
  };

  @override
  Future<PushPermission> permissionStatus() async {
    final messaging = _messaging;
    if (messaging == null) return PushPermission.unknown;
    try {
      final settings = await messaging.getNotificationSettings();
      return _mapStatus(settings.authorizationStatus);
    } catch (_) {
      return PushPermission.unknown;
    }
  }

  @override
  Future<PushPermission> requestPermission() async {
    final messaging = _messaging;
    if (messaging == null) return PushPermission.unknown;
    try {
      // Android 13+: izin POST_NOTIFICATIONS diminta eksplisit.
      final android = _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await android?.requestNotificationsPermission();
      final settings = await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      return _mapStatus(settings.authorizationStatus);
    } catch (_) {
      return PushPermission.unknown;
    }
  }

  @override
  Future<String?> token() async {
    final messaging = _messaging;
    if (messaging == null) return null;
    try {
      // Token FCM klasik untuk didaftarkan ke RTDB (bukan FID).
      // ignore: deprecated_member_use
      final token = await messaging.getToken();
      return (token == null || token.isEmpty) ? null : token;
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<String> get tokenRefresh => _tokenRefresh.stream;

  @override
  Stream<PushMessage> get foregroundMessages => _foreground.stream;

  @override
  Stream<PushMessage> get openedMessages => _opened.stream;

  @override
  Future<PushMessage?> initialMessage() async {
    final messaging = _messaging;
    if (messaging == null) return null;
    try {
      final message = await messaging.getInitialMessage();
      return message == null ? null : _messageFromRemote(message);
    } catch (_) {
      return null;
    }
  }
}
