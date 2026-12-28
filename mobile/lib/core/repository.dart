/// Lapisan data: abstraksi repository (seam untuk test dengan fake)
/// dan implementasi Firebase Auth + Realtime Database.
///
/// Aplikasi tidak lagi bicara ke server sendiri: mobile langsung
/// Firebase Auth + listener RTDB. Kontrak path persis:
/// ```
/// users/{ownerUid}/nodes/{nodeId}/meta|latest|history|alerts|commands
/// users/{ownerUid}/devices/{sha256(token)} {token, platform, updated_at}
/// users/{ownerUid}/commands/testPush {requested_at, requested_by}
/// agentAccess/{agentUid} {owner_uid, node_id}
/// ```
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import 'models.dart';

/// Error siap tampil ke pengguna (Bahasa Indonesia).
class AppException implements Exception {
  const AppException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Pengguna owner yang sedang login.
class AppUser {
  const AppUser({required this.uid, this.email = ''});

  final String uid;
  final String email;
}

abstract interface class AuthRepository {
  Stream<AppUser?> authStateChanges();
  AppUser? get currentUser;
  Future<void> signIn({required String email, required String password});
  Future<void> register({required String email, required String password});
  Future<void> signOut();
}

abstract interface class VpsRepository {
  /// Stream `users/{ownerUid}/nodes` (meta+latest+alerts semua node).
  Stream<List<VpsNode>> watchNodes(String ownerUid);

  /// Stream satu node dari listener meta/latest/alerts terpisah
  /// (tidak menarik subtree history). Null bila node tidak ada.
  Stream<VpsNode?> watchNode(String ownerUid, String nodeId);

  /// Stream history rentang [range] ke belakang dari sekarang,
  /// query `orderByKey().startAt(epochMillisString)`.
  Stream<List<HistoryPoint>> watchHistory(
    String ownerUid,
    String nodeId,
    Duration range,
  );

  /// Tulis `acked_at` = server timestamp pada alert.
  Future<void> ackAlert(String ownerUid, String nodeId, String alertKey);

  /// Tulis meta node + `agentAccess/{agentUid}` dalam satu update.
  Future<void> createNode({
    required String ownerUid,
    required String nodeId,
    required String name,
    required String agentUid,
  });

  /// Hapus subtree node + `agentAccess/{agentUid}` bila diketahui.
  Future<void> deleteNode({
    required String ownerUid,
    required String nodeId,
    String agentUid = '',
  });

  /// Daftarkan token FCM di `devices/{sha256(token)}`.
  Future<void> registerDevice({
    required String ownerUid,
    required String token,
    required String platform,
  });

  /// Cabut token FCM perangkat ini dari `devices/...`.
  Future<void> unregisterDevice({
    required String ownerUid,
    required String token,
  });

  /// Minta agent mengirim notifikasi uji lewat `commands/testPush`.
  Future<void> requestTestPush(String ownerUid);

  /// Stream perintah restart satu node
  /// (`nodes/{nodeId}/commands`), terbaru dulu.
  Stream<List<ContainerCommand>> watchCommands(String ownerUid, String nodeId);

  /// Tulis perintah restart container ke
  /// `nodes/{nodeId}/commands/{commandId}` dengan status `pending`;
  /// agent yang menjalankannya. Mengembalikan commandId yang ditulis.
  /// Error (rules menolak/jaringan) dilempar sebagai [AppException].
  Future<String> requestContainerRestart({
    required String ownerUid,
    required String nodeId,
    required ContainerInfo container,
  });
}

// ---------------------------------------------------------------------------
// Helper murni (diuji tanpa Firebase)
// ---------------------------------------------------------------------------

/// deviceKey = sha256 hex dari token FCM.
String deviceKeyForToken(String token) =>
    sha256.convert(utf8.encode(token)).toString();

final _commandRandom = Random.secure();

/// commandId unik perintah restart: timestamp + acak, mis.
/// `cmd-1767000000000-a1b2c3d4`. Aman sebagai kunci RTDB.
String newCommandId({DateTime? now, Random? random}) {
  final millis = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final rng = random ?? _commandRandom;
  final suffix = List.generate(
    8,
    (_) => rng.nextInt(16).toRadixString(16),
  ).join();
  return 'cmd-$millis-$suffix';
}

/// Slug nodeId dari nama bebas, mis. "VPS Jakarta 1" -> "vps-jakarta-1".
String slugifyNodeId(String name) {
  final slug = name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '')
      .replaceAll(RegExp(r'-{2,}'), '-');
  return slug.length > 40
      ? slug.substring(0, 40).replaceAll(RegExp(r'-+$'), '')
      : slug;
}

final _nodeSlugPattern = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?$');

/// Validasi nodeId slug; null = valid, selain itu pesan error Indonesia.
/// Aturan: 2–40 karakter, huruf kecil/angka/tanda hubung, tidak diawali
/// atau diakhiri tanda hubung (aman sebagai kunci RTDB).
String? validateNodeSlug(String value) {
  final slug = value.trim();
  if (slug.isEmpty) return 'Node ID wajib diisi.';
  if (slug.length < 2) return 'Node ID minimal 2 karakter.';
  if (slug.length > 40) return 'Node ID maksimal 40 karakter.';
  if (!_nodeSlugPattern.hasMatch(slug)) {
    return 'Node ID hanya huruf kecil, angka, dan tanda hubung '
        '(tidak diawali/diakhiri tanda hubung).';
  }
  if (slug.contains('--')) return 'Node ID tidak boleh berisi "--".';
  return null;
}

/// Validasi UID agent (UID Firebase Auth akun agent).
String? validateAgentUid(String value) {
  final uid = value.trim();
  if (uid.isEmpty) return 'UID agent wajib diisi.';
  if (RegExp(r'[\s./$#\[\]]').hasMatch(uid)) {
    return 'UID agent mengandung karakter tidak valid.';
  }
  if (uid.length < 8) return 'UID agent terlihat terlalu pendek.';
  return null;
}

/// Potongan `agent/.env` siap salin setelah node dibuat.
String agentEnvSnippet({
  required String ownerUid,
  required String nodeId,
  required String nodeName,
}) {
  final safeName = nodeName.replaceAll('"', "'");
  return 'OWNER_UID=$ownerUid\n'
      'NODE_ID=$nodeId\n'
      'NODE_NAME="$safeName"\n'
      '# Lengkapi juga FIREBASE_* dan AGENT_EMAIL / AGENT_PASSWORD\n'
      '# di agent/.env sesuai panduan pemasangan agent.';
}

/// Petakan kode error Firebase Auth ke pesan Indonesia ringkas.
String authErrorMessage(String code) => switch (code) {
  'invalid-email' => 'Format email tidak valid.',
  'user-disabled' => 'Akun ini dinonaktifkan.',
  'user-not-found' =>
    'Email belum terdaftar. Daftar dulu bila belum punya akun.',
  'wrong-password' ||
  'invalid-credential' ||
  'invalid-login-credentials' => 'Email atau kata sandi salah.',
  'email-already-in-use' => 'Email sudah terdaftar. Silakan masuk.',
  'weak-password' => 'Kata sandi terlalu lemah (minimal 6 karakter).',
  'operation-not-allowed' =>
    'Login email/kata sandi belum diaktifkan di Firebase Console.',
  'too-many-requests' => 'Terlalu banyak percobaan. Coba lagi nanti.',
  'network-request-failed' =>
    'Tidak ada koneksi internet. Periksa jaringan Anda.',
  'requires-recent-login' => 'Sesi sudah lama. Masuk ulang untuk melanjutkan.',
  _ => 'Terjadi kesalahan. Coba lagi.',
};

/// Petakan error RTDB/Firebase umum ke pesan Indonesia ringkas.
String databaseErrorMessage(String code) => switch (code) {
  'permission-denied' =>
    'Akses ditolak. Periksa rules Realtime Database dan akun yang dipakai.',
  'unavailable' || 'network-error' =>
    'Tidak terhubung ke Firebase. Periksa koneksi internet Anda.',
  'disconnected' => 'Koneksi ke Firebase terputus. Mencoba menyambung lagi…',
  _ => 'Gagal mengakses data Firebase. Coba lagi.',
};

AppException _mapFirebaseError(Object error) {
  if (error is fb_auth.FirebaseAuthException) {
    return AppException(authErrorMessage(error.code));
  }
  if (error is FirebaseException) {
    return AppException(databaseErrorMessage(error.code));
  }
  return const AppException('Terjadi kesalahan. Coba lagi.');
}

// ---------------------------------------------------------------------------
// Implementasi Firebase
// ---------------------------------------------------------------------------

class FirebaseAuthRepository implements AuthRepository {
  FirebaseAuthRepository([fb_auth.FirebaseAuth? auth])
    : _auth = auth ?? fb_auth.FirebaseAuth.instance;

  final fb_auth.FirebaseAuth _auth;

  AppUser? _map(fb_auth.User? user) =>
      user == null ? null : AppUser(uid: user.uid, email: user.email ?? '');

  @override
  Stream<AppUser?> authStateChanges() =>
      _auth.authStateChanges().map(_map).handleError((Object e) {
        throw _mapFirebaseError(e);
      });

  @override
  AppUser? get currentUser => _map(_auth.currentUser);

  @override
  Future<void> signIn({required String email, required String password}) async {
    try {
      await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
    } catch (e) {
      throw _mapFirebaseError(e);
    }
  }

  @override
  Future<void> register({
    required String email,
    required String password,
  }) async {
    try {
      await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
    } catch (e) {
      throw _mapFirebaseError(e);
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _auth.signOut();
    } catch (e) {
      throw _mapFirebaseError(e);
    }
  }
}

class FirebaseVpsRepository implements VpsRepository {
  FirebaseVpsRepository([FirebaseDatabase? database])
    : _db = database ?? FirebaseDatabase.instance;

  final FirebaseDatabase _db;

  DatabaseReference get _root => _db.ref();
  DatabaseReference _userRef(String ownerUid) => _root.child('users/$ownerUid');
  DatabaseReference _nodesRef(String ownerUid) =>
      _userRef(ownerUid).child('nodes');
  DatabaseReference _nodeRef(String ownerUid, String nodeId) =>
      _nodesRef(ownerUid).child(nodeId);

  Stream<T> _guardStream<T>(Stream<T> stream) =>
      stream.handleError((Object e) => throw _mapFirebaseError(e));

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      throw _mapFirebaseError(e);
    }
  }

  @override
  Stream<List<VpsNode>> watchNodes(String ownerUid) => _guardStream(
    _nodesRef(ownerUid).onValue
        .map((event) => parseNodes(event.snapshot.value)),
  );

  @override
  Stream<VpsNode?> watchNode(String ownerUid, String nodeId) {
    final nodeRef = _nodeRef(ownerUid, nodeId);
    late StreamController<VpsNode?> controller;
    final subs = <StreamSubscription<dynamic>>[];
    Object? meta;
    Object? latest;
    Object? alerts;
    var received = 0;

    void emit() {
      if (controller.isClosed) return;
      if (meta == null && latest == null && alerts == null) {
        controller.add(null);
        return;
      }
      final metaModel = NodeMeta.fromRtdb(meta);
      final name = metaModel.name.isNotEmpty ? metaModel.name : nodeId;
      controller.add(
        VpsNode(
          id: nodeId,
          meta: metaModel,
          latest: latest == null ? null : NodeLatest.fromRtdb(latest),
          alerts: parseAlerts(alerts, nodeId: nodeId, nodeName: name),
        ),
      );
    }

    controller = StreamController<VpsNode?>(
      onListen: () {
        void listen(String child, void Function(Object?) assign) {
          subs.add(
            nodeRef
                .child(child)
                .onValue
                .listen(
                  (event) {
                    assign(event.snapshot.value);
                    received++;
                    // Tunggu ketiganya sekali agar tidak berkedip
                    // "node tidak ada" sebelum meta tiba.
                    if (received >= 3) emit();
                  },
                  onError: (Object e) {
                    if (!controller.isClosed) {
                      controller.addError(_mapFirebaseError(e));
                    }
                  },
                ),
          );
        }

        listen('meta', (v) => meta = v);
        listen('latest', (v) => latest = v);
        listen('alerts', (v) => alerts = v);
      },
      onCancel: () async {
        for (final sub in subs) {
          await sub.cancel();
        }
      },
    );
    return controller.stream;
  }

  @override
  Stream<List<HistoryPoint>> watchHistory(
    String ownerUid,
    String nodeId,
    Duration range,
  ) {
    final sinceMillis = DateTime.now().subtract(range).millisecondsSinceEpoch;
    final query = _nodeRef(
      ownerUid,
      nodeId,
    ).child('history').orderByKey().startAt('$sinceMillis');
    return _guardStream(
      query.onValue.map(
        (event) => downsampleHistory(
          parseHistory(event.snapshot.value, sinceMillis: sinceMillis),
        ),
      ),
    );
  }

  @override
  Future<void> ackAlert(String ownerUid, String nodeId, String alertKey) =>
      _guard(
        () => _nodeRef(
          ownerUid,
          nodeId,
        ).child('alerts/$alertKey/acked_at').set(ServerValue.timestamp),
      );

  @override
  Future<void> createNode({
    required String ownerUid,
    required String nodeId,
    required String name,
    required String agentUid,
  }) => _guard(
    () => _root.update({
      'users/$ownerUid/nodes/$nodeId/meta': {
        'name': name,
        'agent_uid': agentUid,
        'created_at': ServerValue.timestamp,
      },
      'agentAccess/$agentUid': {'owner_uid': ownerUid, 'node_id': nodeId},
    }),
  );

  @override
  Future<void> deleteNode({
    required String ownerUid,
    required String nodeId,
    String agentUid = '',
  }) => _guard(
    () => _root.update({
      'users/$ownerUid/nodes/$nodeId': null,
      if (agentUid.isNotEmpty) 'agentAccess/$agentUid': null,
    }),
  );

  @override
  Future<void> registerDevice({
    required String ownerUid,
    required String token,
    required String platform,
  }) => _guard(
    () => _userRef(ownerUid).child('devices/${deviceKeyForToken(token)}').set({
      'token': token,
      'platform': platform,
      'updated_at': ServerValue.timestamp,
    }),
  );

  @override
  Future<void> unregisterDevice({
    required String ownerUid,
    required String token,
  }) => _guard(
    () =>
        _userRef(ownerUid)
            .child('devices/${deviceKeyForToken(token)}')
            .remove(),
  );

  @override
  Future<void> requestTestPush(String ownerUid) => _guard(
    () => _userRef(ownerUid)
        .child('commands/testPush')
        .set({'requested_at': ServerValue.timestamp, 'requested_by': ownerUid}),
  );

  @override
  Stream<List<ContainerCommand>> watchCommands(
    String ownerUid,
    String nodeId,
  ) => _guardStream(
    _nodeRef(ownerUid, nodeId)
        .child('commands')
        .onValue
        .map((event) => parseCommands(event.snapshot.value)),
  );

  @override
  Future<String> requestContainerRestart({
    required String ownerUid,
    required String nodeId,
    required ContainerInfo container,
  }) async {
    final commandId = newCommandId();
    await _guard(
      () => _nodeRef(ownerUid, nodeId).child('commands/$commandId').set({
        'action': 'restart',
        'container_id': container.id,
        'container_name': container.name,
        'requested_at': ServerValue.timestamp,
        'status': 'pending',
      }),
    );
    return commandId;
  }
}
