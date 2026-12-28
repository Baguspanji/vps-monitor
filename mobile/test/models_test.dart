import 'package:flutter_test/flutter_test.dart';
import 'package:vps_monitor/core/models.dart';
import 'package:vps_monitor/core/repository.dart';

void main() {
  group('parsing RTDB nodes', () {
    test('meta + latest + alerts sesuai kontrak snake_case', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final nodes = parseNodes({
        'vps-jakarta': {
          'meta': {
            'name': 'VPS Jakarta',
            'agent_uid': 'agent-uid-1',
            'created_at': 1735000000000,
          },
          'latest': {
            'ts': now,
            'hostname': 'jakarta-1',
            'os': 'Ubuntu 24.04',
            'kernel': '6.8.0',
            'cpu_percent': 42.5,
            'mem_used_bytes': 2147483648,
            'mem_total_bytes': 4294967296,
            'mem_percent': '50',
            'disk_used_bytes': 10737418240,
            'disk_total_bytes': 53687091200,
            'disk_percent': 20,
            'load1': 0.42,
            'load5': 0.3,
            'load15': 0.2,
            'uptime_seconds': 90061,
            'net_rx_bps': 125000,
            'net_tx_bps': 64000.0,
            'docker_available': true,
            'containers': [
              {
                'id': 'abc',
                'name': 'web',
                'image': 'nginx:1.27',
                'state': 'running',
                'status': 'Up 3 days',
                'health': 'healthy',
                'restart_count': 2,
                'cpu_percent': 3.5,
                'mem_used_bytes': 104857600,
                'mem_limit_bytes': 536870912,
                'mem_percent': 19.5,
              },
              {'id': 'def', 'name': 'job', 'state': 'exited'},
            ],
          },
          'history': {
            '$now': {'cpu_percent': 42.5},
          },
          'alerts': {
            'disk-high': {
              'kind': 'disk_high',
              'target': '/',
              'title': 'Disk hampir penuh',
              'message': 'Disk / terpakai 92%',
              'active': true,
              'since': now - 60000,
              'resolved_at': 0,
              'acked_at': 0,
            },
            'cpu-high': {
              'kind': 'cpu_high',
              'title': 'CPU tinggi',
              'active': false,
              'since': now - 3600000,
              'resolved_at': now - 1800000,
              'acked_at': now - 3000000,
            },
          },
        },
      });

      expect(nodes, hasLength(1));
      final node = nodes.single;
      expect(node.id, 'vps-jakarta');
      expect(node.name, 'VPS Jakarta');
      expect(node.agentUid, 'agent-uid-1');
      expect(node.hostname, 'jakarta-1');
      expect(node.online, isTrue);
      expect(node.latest!.cpuPercent, 42.5);
      expect(node.latest!.memPercent, 50);
      expect(node.containerRunning, 1);
      expect(node.containerTotal, 2);
      expect(node.activeAlerts, 1);
      final alert = node.alerts.firstWhere((a) => a.key == 'disk-high');
      expect(alert.nodeName, 'VPS Jakarta');
      expect(alert.displayTitle, 'Disk hampir penuh');
      expect(alert.isAcknowledged, isFalse);
      expect(alert.resolvedAt, isNull);
    });

    test('containers sebagai map RTDB (kunci indeks) tetap terparse urut', () {
      final latest = NodeLatest.fromRtdb({
        'ts': 1735000000000,
        'containers': {
          '1': {'id': 'b', 'name': 'db', 'state': 'running'},
          '0': {'id': 'a', 'name': 'web', 'state': 'running'},
          '10': {'id': 'k', 'name': 'job', 'state': 'exited'},
          '2': {'id': 'c', 'name': 'cache', 'state': 'paused'},
        },
      });
      expect(latest.containers.map((c) => c.name), [
        'web',
        'db',
        'cache',
        'job',
      ]);
    });

    test('nilai hilang/string/bool string tidak crash', () {
      final nodes = parseNodes({
        'node-a': {
          'meta': {'name': ''},
          'latest': {
            'ts': '1735000000000',
            'cpu_percent': '12,5',
            'docker_available': 'true',
            'containers': 'bukan-list',
          },
          'alerts': {
            'x': {'active': 'true', 'since': '1735000000000'},
          },
        },
        'node-b': null,
      });
      expect(nodes, hasLength(2));
      final a = nodes.firstWhere((n) => n.id == 'node-a');
      expect(a.name, 'node-a'); // fallback ke id
      expect(a.latest!.cpuPercent, 12.5);
      expect(a.latest!.dockerAvailable, isTrue);
      expect(a.latest!.containers, isEmpty);
      expect(a.activeAlerts, 1);
      final b = nodes.firstWhere((n) => n.id == 'node-b');
      expect(b.latest, isNull);
      expect(b.online, isFalse);
      expect(parseNodes(null), isEmpty);
      expect(parseNodes('sampah'), isEmpty);
    });
  });

  group('online/offline dari ts (ambang 90 detik)', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1735000000000);

    NodeLatest at(int offsetSeconds) =>
        NodeLatest(tsMillis: now.millisecondsSinceEpoch + offsetSeconds * 1000);

    test('baru, tepat ambang, lewat ambang, belum pernah', () {
      expect(at(0).isOnlineAt(now), isTrue);
      expect(at(-89).isOnlineAt(now), isTrue);
      expect(at(-90).isOnlineAt(now), isTrue);
      expect(at(-91).isOnlineAt(now), isFalse);
      expect(at(-3600).isOnlineAt(now), isFalse);
      expect(const NodeLatest().isOnlineAt(now), isFalse);
    });

    test('jam VPS sedikit lebih cepat tetap online, absurd tidak', () {
      expect(at(30).isOnlineAt(now), isTrue);
      expect(at(3600).isOnlineAt(now), isFalse);
    });
  });

  group('history', () {
    test('kunci epochMillis terparse urut dan tersaring', () {
      final points = parseHistory({
        '1735000060000': {
          'cpu_percent': 20,
          'mem_percent': 30,
          'disk_percent': 40,
          'net_rx_bps': 1000,
          'net_tx_bps': 500,
        },
        '1735000000000': {'cpu_percent': 10},
        'bukan-angka': {'cpu_percent': 99},
      }, sinceMillis: 1735000030000);
      expect(points, hasLength(1));
      expect(points.single.cpuPercent, 20);
      expect(points.single.timestamp!.millisecondsSinceEpoch, 1735000060000);
    });

    test('downsample membatasi titik dan mempertahankan titik akhir', () {
      final points = [
        for (var i = 0; i < 20000; i++)
          HistoryPoint(tsMillis: 1000 + i * 30000, cpuPercent: i % 100),
      ];
      final sampled = downsampleHistory(points);
      expect(sampled.length, lessThanOrEqualTo(361));
      expect(sampled.first.tsMillis, points.first.tsMillis);
      expect(sampled.last.tsMillis, points.last.tsMillis);
    });
  });

  group('alert gabungan', () {
    test('aktif dulu, nama node terbawa', () {
      final nodes = parseNodes({
        'a': {
          'meta': {'name': 'Node A'},
          'alerts': {
            'old': {'kind': 'cpu_high', 'active': false, 'resolved_at': 5000},
          },
        },
        'b': {
          'meta': {'name': 'Node B'},
          'alerts': {
            'live': {'kind': 'offline', 'active': true, 'since': 1000},
          },
        },
      });
      final alerts = allAlerts(nodes);
      expect(alerts.first.key, 'live');
      expect(alerts.first.nodeName, 'Node B');
      expect(alerts.first.isCritical, isTrue);
    });
  });

  group('slug nodeId', () {
    test('slugify dari nama bebas', () {
      expect(slugifyNodeId('VPS Jakarta 1'), 'vps-jakarta-1');
      expect(slugifyNodeId('  Server -- DB!! '), 'server-db');
      expect(slugifyNodeId(''), '');
    });

    test('validasi menerima slug benar, menolak yang salah', () {
      expect(validateNodeSlug('vps-jakarta'), isNull);
      expect(validateNodeSlug('a1'), isNull);
      expect(validateNodeSlug(''), isNotNull);
      expect(validateNodeSlug('a'), isNotNull);
      expect(validateNodeSlug('VPS-Jakarta'), isNotNull);
      expect(validateNodeSlug('-vps'), isNotNull);
      expect(validateNodeSlug('vps-'), isNotNull);
      expect(validateNodeSlug('vps--jakarta'), isNotNull);
      expect(validateNodeSlug('vps jakarta'), isNotNull);
      expect(validateNodeSlug('vps.jakarta'), isNotNull);
      expect(validateNodeSlug('a' * 41), isNotNull);
    });

    test('validasi UID agent', () {
      expect(validateAgentUid('xK9f8s7d6f5g4h3j2k1l'), isNull);
      expect(validateAgentUid(''), isNotNull);
      expect(validateAgentUid('ada spasi di sini'), isNotNull);
      expect(validateAgentUid('uid/dengan/slash'), isNotNull);
      expect(validateAgentUid('pendek'), isNotNull);
    });
  });

  group('helper repository', () {
    test('deviceKey adalah sha256 hex token', () {
      // sha256("abc") yang dikenal umum.
      expect(
        deviceKeyForToken('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('potongan agent/.env berisi OWNER_UID/NODE_ID/NODE_NAME', () {
      final snippet = agentEnvSnippet(
        ownerUid: 'owner123',
        nodeId: 'vps-jakarta',
        nodeName: 'VPS Jakarta',
      );
      expect(snippet, contains('OWNER_UID=owner123'));
      expect(snippet, contains('NODE_ID=vps-jakarta'));
      expect(snippet, contains('NODE_NAME="VPS Jakarta"'));
      expect(snippet, contains('FIREBASE_*'));
      expect(snippet, contains('AGENT_EMAIL'));
    });

    test('pesan error auth Bahasa Indonesia', () {
      expect(authErrorMessage('wrong-password'), contains('salah'));
      expect(authErrorMessage('user-not-found'), contains('belum terdaftar'));
      expect(
        authErrorMessage('email-already-in-use'),
        contains('sudah terdaftar'),
      );
      expect(authErrorMessage('weak-password'), contains('6 karakter'));
      expect(authErrorMessage('kode-asing'), contains('Coba lagi'));
      expect(databaseErrorMessage('permission-denied'), contains('rules'));
    });
  });
  group('perintah restart container', () {
    test('parseCommands: terbaru dulu, status agent terbaca', () {
      final commands = parseCommands({
        'cmd-1': {
          'action': 'restart',
          'container_id': 'a',
          'container_name': 'web',
          'requested_at': 1000,
          'status': 'done',
          'result_message': 'Container web di-restart.',
          'claimed_at': 1500,
          'completed_at': 4000,
        },
        'cmd-2': {
          'action': 'restart',
          'container_id': 'a',
          'container_name': 'web',
          'requested_at': 5000,
          'status': 'pending',
        },
        'cmd-3': {'action': 'lainnya', 'requested_at': 9000},
      });
      expect(commands.map((c) => c.id), ['cmd-2', 'cmd-1']);
      expect(commands.first.isPending, isTrue);
      expect(commands.first.isActive, isTrue);
      expect(commands.last.isDone, isTrue);
      expect(commands.last.resultMessage, contains('di-restart'));
    });

    test('latestCommandFor cocok lewat container_id lalu nama', () {
      const web = ContainerInfo(id: 'a', name: 'web', state: 'running');
      const commands = [
        ContainerCommand(
          id: 'cmd-2',
          action: 'restart',
          containerId: 'b',
          containerName: 'db',
          requestedAtMillis: 2000,
          status: 'failed',
        ),
        ContainerCommand(
          id: 'cmd-1',
          action: 'restart',
          containerId: 'a',
          containerName: 'web',
          requestedAtMillis: 1000,
          status: 'done',
        ),
      ];
      expect(latestCommandFor(commands, web)?.id, 'cmd-1');
      const renamed = ContainerInfo(id: '', name: 'db', state: 'running');
      expect(latestCommandFor(commands, renamed)?.id, 'cmd-2');
    });

    test('perintah aktif lama dianggap kedaluwarsa oleh UI', () {
      final now = DateTime.fromMillisecondsSinceEpoch(1000000);
      const pending = ContainerCommand(
        id: 'cmd-1',
        action: 'restart',
        requestedAtMillis: 1000000 - 3 * 60 * 1000,
        status: 'pending',
      );
      expect(pending.isStaleAt(now), isTrue);
      const fresh = ContainerCommand(
        id: 'cmd-2',
        action: 'restart',
        requestedAtMillis: 1000000 - 30 * 1000,
        status: 'running',
      );
      expect(fresh.isStaleAt(now), isFalse);
      const done = ContainerCommand(
        id: 'cmd-3',
        action: 'restart',
        requestedAtMillis: 1,
        status: 'done',
      );
      expect(done.isStaleAt(now), isFalse);
    });

    test('newCommandId unik dan aman sebagai kunci RTDB', () {
      final a = newCommandId();
      final b = newCommandId();
      expect(a, isNot(b));
      expect(a, matches(RegExp(r'^cmd-\d+-[0-9a-f]{8}$')));
    });
  });
}
