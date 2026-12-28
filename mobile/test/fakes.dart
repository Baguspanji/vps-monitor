import 'dart:async';

import 'package:vps_monitor/core/models.dart';
import 'package:vps_monitor/core/push_service.dart';
import 'package:vps_monitor/core/repository.dart';

/// AuthRepository palsu (tanpa Firebase).
class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository([this.user]);

  AppUser? user;
  final _controller = StreamController<AppUser?>.broadcast();
  String? lastSignInEmail;
  String? lastRegisterEmail;
  bool signedOut = false;
  Object? signInError;

  @override
  Stream<AppUser?> authStateChanges() async* {
    yield user;
    yield* _controller.stream;
  }

  @override
  AppUser? get currentUser => user;

  void emit(AppUser? next) {
    user = next;
    _controller.add(next);
  }

  @override
  Future<void> signIn({required String email, required String password}) async {
    if (signInError != null) throw signInError!;
    lastSignInEmail = email;
    emit(AppUser(uid: 'owner-uid-123', email: email));
  }

  @override
  Future<void> register({
    required String email,
    required String password,
  }) async {
    lastRegisterEmail = email;
    emit(AppUser(uid: 'owner-uid-123', email: email));
  }

  @override
  Future<void> signOut() async {
    signedOut = true;
    emit(null);
  }
}

/// VpsRepository palsu berbasis stream (tanpa Firebase).
class FakeVpsRepository implements VpsRepository {
  FakeVpsRepository([List<VpsNode> nodes = const []]) : _nodes = nodes;

  List<VpsNode> _nodes;
  final _nodesController = StreamController<List<VpsNode>>.broadcast();

  final acked = <String>[];
  final created = <String>[];
  final deleted = <String>[];
  final registeredDevices = <String>[];
  final unregisteredDevices = <String>[];
  int testPushCount = 0;
  Object? nodesError;

  /// Perintah restart per nodeId (stream `commands`).
  final _commands = <String, List<ContainerCommand>>{};
  final _commandsController =
      StreamController<Map<String, List<ContainerCommand>>>.broadcast();
  final restartRequests = <String>[];
  Object? restartError;
  int _commandSeq = 0;

  void emitCommands(String nodeId, List<ContainerCommand> commands) {
    _commands[nodeId] = commands;
    _commandsController.add(Map.of(_commands));
  }

  void emitNodes(List<VpsNode> nodes) {
    _nodes = nodes;
    _nodesController.add(nodes);
  }

  @override
  Stream<List<VpsNode>> watchNodes(String ownerUid) async* {
    if (nodesError != null) throw nodesError!;
    yield _nodes;
    yield* _nodesController.stream;
  }

  @override
  Stream<VpsNode?> watchNode(String ownerUid, String nodeId) async* {
    VpsNode? find() {
      for (final node in _nodes) {
        if (node.id == nodeId) return node;
      }
      return null;
    }

    yield find();
    await for (final _ in _nodesController.stream) {
      yield find();
    }
  }

  @override
  Stream<List<HistoryPoint>> watchHistory(
    String ownerUid,
    String nodeId,
    Duration range,
  ) => Stream.value(const [
    HistoryPoint(tsMillis: 1000, cpuPercent: 10, memPercent: 20),
    HistoryPoint(tsMillis: 2000, cpuPercent: 30, memPercent: 25),
  ]);

  @override
  Future<void> ackAlert(String ownerUid, String nodeId, String alertKey) async {
    acked.add('$nodeId/$alertKey');
  }

  @override
  Future<void> createNode({
    required String ownerUid,
    required String nodeId,
    required String name,
    required String agentUid,
  }) async {
    created.add('$ownerUid/$nodeId/$name/$agentUid');
  }

  @override
  Future<void> deleteNode({
    required String ownerUid,
    required String nodeId,
    String agentUid = '',
  }) async {
    deleted.add('$nodeId/$agentUid');
  }

  @override
  Future<void> registerDevice({
    required String ownerUid,
    required String token,
    required String platform,
  }) async {
    registeredDevices.add('$ownerUid/$platform/$token');
  }

  @override
  Future<void> unregisterDevice({
    required String ownerUid,
    required String token,
  }) async {
    unregisteredDevices.add('$ownerUid/$token');
  }

  @override
  Future<void> requestTestPush(String ownerUid) async {
    testPushCount++;
  }

  @override
  Stream<List<ContainerCommand>> watchCommands(
    String ownerUid,
    String nodeId,
  ) async* {
    yield _commands[nodeId] ?? const [];
    await for (final all in _commandsController.stream) {
      yield all[nodeId] ?? const [];
    }
  }

  @override
  Future<String> requestContainerRestart({
    required String ownerUid,
    required String nodeId,
    required ContainerInfo container,
  }) async {
    if (restartError != null) throw restartError!;
    restartRequests.add('$nodeId/${container.id}/${container.name}');
    final commandId = 'cmd-fake-${++_commandSeq}';
    final command = ContainerCommand(
      id: commandId,
      action: 'restart',
      containerId: container.id,
      containerName: container.name,
      requestedAtMillis: DateTime.now().millisecondsSinceEpoch,
      status: 'pending',
    );
    emitCommands(nodeId, [command, ...?_commands[nodeId]]);
    return commandId;
  }
}

/// PushService palsu (tanpa Firebase).
class FakePushService implements PushService {
  FakePushService({
    this.configured = true,
    this.permission = PushPermission.granted,
    this.tokenValue = 'token-fcm-palsu',
  });

  bool configured;
  PushPermission permission;
  String? tokenValue;
  int permissionRequests = 0;
  final _tokenRefresh = StreamController<String>.broadcast();
  final _foreground = StreamController<PushMessage>.broadcast();
  final _opened = StreamController<PushMessage>.broadcast();

  void emitTokenRefresh(String token) => _tokenRefresh.add(token);

  @override
  bool get isConfigured => configured;

  @override
  Future<bool> initialize() async => configured;

  @override
  Future<PushPermission> requestPermission() async {
    permissionRequests++;
    return permission;
  }

  @override
  Future<PushPermission> permissionStatus() async => permission;

  @override
  Future<String?> token() async => configured ? tokenValue : null;

  @override
  Stream<String> get tokenRefresh => _tokenRefresh.stream;

  @override
  Stream<PushMessage> get foregroundMessages => _foreground.stream;

  @override
  Stream<PushMessage> get openedMessages => _opened.stream;

  @override
  Future<PushMessage?> initialMessage() async => null;
}

/// Node contoh online dengan 1 alert aktif.
VpsNode sampleNode({DateTime? now}) {
  final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
  return VpsNode(
    id: 'vps-jakarta',
    meta: const NodeMeta(
      name: 'VPS Jakarta',
      agentUid: 'agent-uid-123456',
      createdAtMillis: 1000,
    ),
    latest: NodeLatest(
      tsMillis: ts,
      hostname: 'jakarta-1',
      os: 'Ubuntu 24.04',
      cpuPercent: 42,
      memUsedBytes: 2147483648,
      memTotalBytes: 4294967296,
      memPercent: 50,
      diskUsedBytes: 10737418240,
      diskTotalBytes: 53687091200,
      diskPercent: 20,
      dockerAvailable: true,
      containers: const [
        ContainerInfo(
          id: 'a',
          name: 'web',
          image: 'nginx:1.27',
          state: 'running',
          status: 'Up 3 days',
          health: 'healthy',
        ),
        ContainerInfo(id: 'b', name: 'db', state: 'running'),
        ContainerInfo(id: 'c', name: 'cache', state: 'running'),
        ContainerInfo(id: 'd', name: 'job', state: 'exited'),
      ],
    ),
    alerts: const [
      AlertItem(
        key: 'disk-high',
        nodeId: 'vps-jakarta',
        nodeName: 'VPS Jakarta',
        kind: 'disk_high',
        title: 'Disk hampir penuh',
        active: true,
        sinceMillis: 2000,
      ),
    ],
  );
}

/// Node contoh offline (sampel terakhir 10 menit lalu).
VpsNode offlineNode() {
  final node = sampleNode(
    now: DateTime.now().subtract(const Duration(minutes: 10)),
  );
  return node;
}
