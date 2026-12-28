/// Model data sesuai kontrak Firebase Realtime Database (snake_case).
///
/// Struktur RTDB:
/// ```
/// users/{ownerUid}/nodes/{nodeId}/meta    {name, agent_uid, created_at}
/// users/{ownerUid}/nodes/{nodeId}/latest  {ts, hostname, os, kernel,
///   cpu_percent, mem_*, disk_*, load1/5/15, uptime_seconds,
///   net_rx_bps, net_tx_bps, docker_available, containers:[...]}
/// users/{ownerUid}/nodes/{nodeId}/history/{epochMillis}
///   {cpu_percent, mem_percent, disk_percent, net_rx_bps, net_tx_bps}
/// users/{ownerUid}/nodes/{nodeId}/alerts/{alertKey}
///   {kind, target, title, message, active, since, resolved_at, acked_at}
/// users/{ownerUid}/nodes/{nodeId}/commands/{commandId}
///   {action, container_id, container_name, requested_at, status,
///    result_message, claimed_at, completed_at}
/// ```
/// Semua waktu epoch millis. Parsing toleran: angka boleh int/double/
/// string, bool boleh string, dan `containers` boleh List maupun Map
/// (RTDB kadang mengubah array menjadi map berkunci "0","1",...).
library;

/// Ambang node dianggap online: data `latest.ts` tidak lebih tua dari ini.
const Duration onlineThreshold = Duration(seconds: 90);

String _str(Object? v, [String fallback = '']) =>
    v == null ? fallback : v.toString();

double _double(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.replaceAll(',', '.')) ?? 0;
  return 0;
}

int _int(Object? v) {
  if (v is num) return v.round();
  if (v is String) return int.tryParse(v) ?? double.tryParse(v)?.round() ?? 0;
  return 0;
}

bool _bool(Object? v) => v == true || v == 'true' || v == 1 || v == '1';

Map<String, dynamic> asRtdbMap(Object? v) =>
    v is Map ? v.map((k, value) => MapEntry(k.toString(), value)) : const {};

/// Daftar map dari List atau Map berkunci indeks (array RTDB).
/// Urutan Map mengikuti kunci numerik bila bisa, selain itu alfabetis.
List<Map<String, dynamic>> asRtdbMapList(Object? v) {
  if (v is List) return v.map(asRtdbMap).toList();
  if (v is Map) {
    final entries = v.entries.toList()
      ..sort((a, b) {
        final ai = int.tryParse(a.key.toString());
        final bi = int.tryParse(b.key.toString());
        if (ai != null && bi != null) return ai.compareTo(bi);
        return a.key.toString().compareTo(b.key.toString());
      });
    return entries.map((e) => asRtdbMap(e.value)).toList();
  }
  return const [];
}

DateTime? millisToDateTime(int millis) =>
    millis <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(millis);

class NodeMeta {
  const NodeMeta({
    this.name = '',
    this.agentUid = '',
    this.createdAtMillis = 0,
  });

  factory NodeMeta.fromRtdb(Object? value) {
    final json = asRtdbMap(value);
    return NodeMeta(
      name: _str(json['name']),
      agentUid: _str(json['agent_uid']),
      createdAtMillis: _int(json['created_at']),
    );
  }

  final String name;
  final String agentUid;
  final int createdAtMillis;

  DateTime? get createdAt => millisToDateTime(createdAtMillis);
}

class ContainerInfo {
  const ContainerInfo({
    required this.id,
    required this.name,
    this.image = '',
    this.state = '',
    this.status = '',
    this.health = '',
    this.restartCount = 0,
    this.cpuPercent = 0,
    this.memUsedBytes = 0,
    this.memLimitBytes = 0,
    this.memPercent = 0,
  });

  factory ContainerInfo.fromRtdb(Map<String, dynamic> json) => ContainerInfo(
    id: _str(json['id']),
    name: _str(json['name'], 'Tanpa nama'),
    image: _str(json['image']),
    state: _str(json['state']),
    status: _str(json['status']),
    health: _str(json['health']),
    restartCount: _int(json['restart_count']),
    cpuPercent: _double(json['cpu_percent']),
    memUsedBytes: _int(json['mem_used_bytes']),
    memLimitBytes: _int(json['mem_limit_bytes']),
    memPercent: _double(json['mem_percent']),
  );

  final String id;
  final String name;
  final String image;
  final String state;
  final String status;
  final String health;
  final int restartCount;
  final double cpuPercent;
  final int memUsedBytes;
  final int memLimitBytes;
  final double memPercent;

  bool get isRunning => state.toLowerCase() == 'running';
}

class NodeLatest {
  const NodeLatest({
    this.tsMillis = 0,
    this.hostname = '',
    this.os = '',
    this.kernel = '',
    this.cpuPercent = 0,
    this.memUsedBytes = 0,
    this.memTotalBytes = 0,
    this.memPercent = 0,
    this.diskUsedBytes = 0,
    this.diskTotalBytes = 0,
    this.diskPercent = 0,
    this.load1 = 0,
    this.load5 = 0,
    this.load15 = 0,
    this.uptimeSeconds = 0,
    this.netRxBps = 0,
    this.netTxBps = 0,
    this.dockerAvailable = false,
    this.containers = const [],
  });

  factory NodeLatest.fromRtdb(Object? value) {
    final json = asRtdbMap(value);
    return NodeLatest(
      tsMillis: _int(json['ts']),
      hostname: _str(json['hostname']),
      os: _str(json['os']),
      kernel: _str(json['kernel']),
      cpuPercent: _double(json['cpu_percent']),
      memUsedBytes: _int(json['mem_used_bytes']),
      memTotalBytes: _int(json['mem_total_bytes']),
      memPercent: _double(json['mem_percent']),
      diskUsedBytes: _int(json['disk_used_bytes']),
      diskTotalBytes: _int(json['disk_total_bytes']),
      diskPercent: _double(json['disk_percent']),
      load1: _double(json['load1']),
      load5: _double(json['load5']),
      load15: _double(json['load15']),
      uptimeSeconds: _int(json['uptime_seconds']),
      netRxBps: _double(json['net_rx_bps']),
      netTxBps: _double(json['net_tx_bps']),
      dockerAvailable: _bool(json['docker_available']),
      containers: asRtdbMapList(json['containers'])
          .map(ContainerInfo.fromRtdb)
          .toList(),
    );
  }

  /// Epoch millis sampel terakhir dari agent.
  final int tsMillis;
  final String hostname;
  final String os;
  final String kernel;
  final double cpuPercent;
  final int memUsedBytes;
  final int memTotalBytes;
  final double memPercent;
  final int diskUsedBytes;
  final int diskTotalBytes;
  final double diskPercent;
  final double load1;
  final double load5;
  final double load15;
  final int uptimeSeconds;
  final double netRxBps;
  final double netTxBps;
  final bool dockerAvailable;
  final List<ContainerInfo> containers;

  DateTime? get timestamp => millisToDateTime(tsMillis);

  /// Online bila sampel terakhir tidak lebih tua dari [onlineThreshold]
  /// (90 detik). Sampel sedikit dari masa depan (jam VPS lebih cepat)
  /// tetap online; yang absurd jauh dianggap tidak valid.
  bool isOnlineAt(DateTime now) {
    if (tsMillis <= 0) return false;
    final age = now.millisecondsSinceEpoch - tsMillis;
    return age <= onlineThreshold.inMilliseconds &&
        age >= -onlineThreshold.inMilliseconds;
  }
}

class AlertItem {
  const AlertItem({
    required this.key,
    this.nodeId = '',
    this.nodeName = '',
    this.kind = '',
    this.target = '',
    this.title = '',
    this.message = '',
    this.active = false,
    this.sinceMillis = 0,
    this.resolvedAtMillis = 0,
    this.ackedAtMillis = 0,
  });

  factory AlertItem.fromRtdb(
    String key,
    Object? value, {
    String nodeId = '',
    String nodeName = '',
  }) {
    final json = asRtdbMap(value);
    return AlertItem(
      key: key,
      nodeId: nodeId,
      nodeName: nodeName,
      kind: _str(json['kind']),
      target: _str(json['target']),
      title: _str(json['title']),
      message: _str(json['message']),
      active: _bool(json['active']),
      sinceMillis: _int(json['since']),
      resolvedAtMillis: _int(json['resolved_at']),
      ackedAtMillis: _int(json['acked_at']),
    );
  }

  /// Kunci alert di RTDB (`alerts/{alertKey}`).
  final String key;
  final String nodeId;
  final String nodeName;
  final String kind;
  final String target;
  final String title;
  final String message;
  final bool active;

  /// Epoch millis; 0 bila belum terjadi.
  final int sinceMillis;
  final int resolvedAtMillis;
  final int ackedAtMillis;

  DateTime? get since => millisToDateTime(sinceMillis);
  DateTime? get resolvedAt => millisToDateTime(resolvedAtMillis);
  DateTime? get ackedAt => millisToDateTime(ackedAtMillis);

  bool get isAcknowledged => ackedAtMillis > 0;

  /// Judul tampil: title agent, atau message, atau kind.
  String get displayTitle {
    if (title.isNotEmpty) return title;
    if (message.isNotEmpty) return message;
    return kind.isEmpty ? 'Alert' : 'Alert $kind';
  }

  /// Offline / ambang kritis dianggap kritis untuk pewarnaan.
  bool get isCritical {
    final k = kind.toLowerCase();
    return k.contains('offline') ||
        k.contains('critical') ||
        k.contains('down');
  }
}

class VpsNode {
  const VpsNode({
    required this.id,
    this.meta = const NodeMeta(),
    this.latest,
    this.alerts = const [],
  });

  /// Parse satu subtree `nodes/{nodeId}` (meta + latest + alerts).
  /// `history` sengaja diabaikan di sini.
  factory VpsNode.fromRtdb(String id, Object? value) {
    final json = asRtdbMap(value);
    final meta = NodeMeta.fromRtdb(json['meta']);
    final name = meta.name.isNotEmpty ? meta.name : id;
    return VpsNode(
      id: id,
      meta: meta,
      latest: json['latest'] == null
          ? null
          : NodeLatest.fromRtdb(json['latest']),
      alerts: parseAlerts(json['alerts'], nodeId: id, nodeName: name),
    );
  }

  final String id;
  final NodeMeta meta;
  final NodeLatest? latest;
  final List<AlertItem> alerts;

  String get name => meta.name.isNotEmpty ? meta.name : id;
  String get agentUid => meta.agentUid;
  String get hostname => latest?.hostname ?? '';
  DateTime? get lastSeen => latest?.timestamp;

  bool isOnlineAt(DateTime now) => latest?.isOnlineAt(now) ?? false;
  bool get online => isOnlineAt(DateTime.now());

  int get containerTotal => latest?.containers.length ?? 0;
  int get containerRunning =>
      latest?.containers.where((c) => c.isRunning).length ?? 0;
  int get activeAlerts => alerts.where((a) => a.active).length;
}

/// Parse subtree `nodes` menjadi daftar node (urut nama).
List<VpsNode> parseNodes(Object? value) {
  final map = asRtdbMap(value);
  final nodes =
      map.entries.map((e) => VpsNode.fromRtdb(e.key, e.value)).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return nodes;
}

/// Parse subtree `alerts` satu node.
List<AlertItem> parseAlerts(
  Object? value, {
  String nodeId = '',
  String nodeName = '',
}) {
  final map = asRtdbMap(value);
  return map.entries
      .map(
        (e) => AlertItem.fromRtdb(
          e.key,
          e.value,
          nodeId: nodeId,
          nodeName: nodeName,
        ),
      )
      .toList();
}

/// Gabungan alert semua node, aktif dulu lalu terbaru.
List<AlertItem> allAlerts(List<VpsNode> nodes) {
  final alerts = [for (final node in nodes) ...node.alerts];
  alerts.sort((a, b) {
    if (a.active != b.active) return a.active ? -1 : 1;
    final at = a.active ? a.sinceMillis : a.resolvedAtMillis;
    final bt = b.active ? b.sinceMillis : b.resolvedAtMillis;
    return bt.compareTo(at);
  });
  return alerts;
}

class HistoryPoint {
  const HistoryPoint({
    this.tsMillis = 0,
    this.cpuPercent = 0,
    this.memPercent = 0,
    this.diskPercent = 0,
    this.netRxBps = 0,
    this.netTxBps = 0,
  });

  factory HistoryPoint.fromRtdb(int tsMillis, Object? value) {
    final json = asRtdbMap(value);
    return HistoryPoint(
      tsMillis: tsMillis,
      cpuPercent: _double(json['cpu_percent']),
      memPercent: _double(json['mem_percent']),
      diskPercent: _double(json['disk_percent']),
      netRxBps: _double(json['net_rx_bps']),
      netTxBps: _double(json['net_tx_bps']),
    );
  }

  final int tsMillis;
  final double cpuPercent;
  final double memPercent;
  final double diskPercent;
  final double netRxBps;
  final double netTxBps;

  DateTime? get timestamp => millisToDateTime(tsMillis);
}

/// Parse subtree `history` (kunci = epochMillis string) urut waktu naik.
/// Titik lebih tua dari [sinceMillis] dibuang (jaga-jaga query longgar).
List<HistoryPoint> parseHistory(Object? value, {int sinceMillis = 0}) {
  final map = asRtdbMap(value);
  final points = <HistoryPoint>[];
  for (final entry in map.entries) {
    final ts = int.tryParse(entry.key) ?? _int(asRtdbMap(entry.value)['ts']);
    if (ts <= 0 || ts < sinceMillis) continue;
    points.add(HistoryPoint.fromRtdb(ts, entry.value));
  }
  points.sort((a, b) => a.tsMillis.compareTo(b.tsMillis));
  return points;
}

/// Kurangi titik grafik agar painter ringan (sampel 7 hari bisa >20 ribu).
List<HistoryPoint> downsampleHistory(
  List<HistoryPoint> points, {
  int maxPoints = 360,
}) {
  if (points.length <= maxPoints) return points;
  final stride = (points.length / maxPoints).ceil();
  final result = <HistoryPoint>[
    for (var i = 0; i < points.length; i += stride) points[i],
  ];
  if (result.last.tsMillis != points.last.tsMillis) result.add(points.last);
  return result;
}

/// Perintah ke agent di `nodes/{nodeId}/commands/{commandId}`.
///
/// Mobile menulis `{action: "restart", container_id, container_name,
/// requested_at, status: "pending"}`; agent memperbarui `status`
/// menjadi `running` lalu `done`/`failed`/`expired` beserta
/// `result_message`, `claimed_at`, dan `completed_at`.
class ContainerCommand {
  const ContainerCommand({
    required this.id,
    this.action = '',
    this.containerId = '',
    this.containerName = '',
    this.requestedAtMillis = 0,
    this.status = '',
    this.resultMessage = '',
    this.claimedAtMillis = 0,
    this.completedAtMillis = 0,
  });

  factory ContainerCommand.fromRtdb(String id, Object? value) {
    final json = asRtdbMap(value);
    return ContainerCommand(
      id: id,
      action: _str(json['action']),
      containerId: _str(json['container_id']),
      containerName: _str(json['container_name']),
      requestedAtMillis: _int(json['requested_at']),
      status: _str(json['status']),
      resultMessage: _str(json['result_message']),
      claimedAtMillis: _int(json['claimed_at']),
      completedAtMillis: _int(json['completed_at']),
    );
  }

  final String id;
  final String action;
  final String containerId;
  final String containerName;
  final int requestedAtMillis;

  /// pending | running | done | failed | expired (dari agent).
  final String status;
  final String resultMessage;
  final int claimedAtMillis;
  final int completedAtMillis;

  bool get isPending => status == 'pending';
  bool get isRunning => status == 'running';
  bool get isDone => status == 'done';
  bool get isFailed => status == 'failed';
  bool get isExpired => status == 'expired';

  /// Masih menunggu/dijalankan agent (tombol restart nonaktif).
  bool get isActive => isPending || isRunning;

  DateTime? get requestedAt => millisToDateTime(requestedAtMillis);
  DateTime? get completedAt => millisToDateTime(completedAtMillis);

  /// Perintah aktif yang sudah terlalu lama tanpa respons agent:
  /// UI menampilkannya sebagai kedaluwarsa (agent juga menulis
  /// status `expired` sendiri; ini jaring pengaman bila agent mati).
  bool isStaleAt(DateTime now, {Duration timeout = commandTimeout}) =>
      isActive &&
      requestedAtMillis > 0 &&
      now.millisecondsSinceEpoch - requestedAtMillis > timeout.inMilliseconds;

  bool matchesContainer(ContainerInfo container) {
    if (containerId.isNotEmpty && container.id.isNotEmpty) {
      return containerId == container.id;
    }
    return containerName.isNotEmpty && containerName == container.name;
  }
}

/// Batas UI menunggu respons agent untuk satu perintah restart.
const Duration commandTimeout = Duration(minutes: 2);

/// Parse subtree `commands` satu node, terbaru dulu.
List<ContainerCommand> parseCommands(Object? value) {
  final map = asRtdbMap(value);
  final commands =
      map.entries
          .map((e) => ContainerCommand.fromRtdb(e.key, e.value))
          .where((c) => c.action.isEmpty || c.action == 'restart')
          .toList()
        ..sort((a, b) {
          final byTime = b.requestedAtMillis.compareTo(a.requestedAtMillis);
          return byTime != 0 ? byTime : b.id.compareTo(a.id);
        });
  return commands;
}

/// Perintah restart terbaru untuk satu container (null bila belum ada).
ContainerCommand? latestCommandFor(
  List<ContainerCommand> commands,
  ContainerInfo container,
) {
  for (final command in commands) {
    if (command.matchesContainer(container)) return command;
  }
  return null;
}
