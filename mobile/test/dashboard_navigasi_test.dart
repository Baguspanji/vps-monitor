import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vps_monitor/core/models.dart';
import 'package:vps_monitor/core/providers.dart';
import 'package:vps_monitor/core/repository.dart';
import 'package:vps_monitor/features/home/home_shell.dart';
import 'package:vps_monitor/features/node_detail/node_detail_screen.dart';

import 'fakes.dart';

const _owner = AppUser(uid: 'owner-uid-123', email: 'keith@contoh.id');

VpsNode _node(String id, String name, {bool online = true}) {
  final ts = online
      ? DateTime.now().millisecondsSinceEpoch
      : DateTime.now()
            .subtract(const Duration(minutes: 10))
            .millisecondsSinceEpoch;
  return VpsNode(
    id: id,
    meta: NodeMeta(name: name, agentUid: 'agent-$id', createdAtMillis: 1),
    latest: NodeLatest(
      tsMillis: ts,
      hostname: id,
      cpuPercent: 10,
      memPercent: 20,
      diskPercent: 30,
      containers: const [
        ContainerInfo(id: 'a', name: 'web', state: 'running'),
      ],
    ),
  );
}

Widget _app(FakeVpsRepository repo) {
  return ProviderScope(
    overrides: [
      firebaseConfiguredProvider.overrideWithValue(true),
      authRepositoryProvider.overrideWithValue(FakeAuthRepository(_owner)),
      vpsRepositoryProvider.overrideWithValue(repo),
      pushServiceProvider.overrideWithValue(FakePushService()),
      pushPlatformProvider.overrideWithValue('android'),
    ],
    child: const MaterialApp(home: HomeShell()),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Regresi: membuka detail node bersamaan dengan live update RTDB yang
  // mengubah urutan daftar tidak boleh merusak konsistensi pohon elemen
  // (`_elements.contains(element)`).
  testWidgets('navigasi node + re-sort live update tetap stabil', (
    tester,
  ) async {
    final repo = FakeVpsRepository([
      _node('n-alpha', 'Alpha'),
      _node('n-beta', 'Beta'),
    ]);
    await tester.pumpWidget(_app(repo));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Buka detail node -> rute di-push (transisi dimulai).
    await tester.tap(find.text('Alpha'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    // Saat transisi masih berjalan, agent melaporkan Alpha offline:
    // daftar re-sort sehingga urutan kartu berubah.
    repo.emitNodes([
      _node('n-beta', 'Beta'),
      _node('n-alpha', 'Alpha', online: false),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Layar detail node terbuka tanpa exception.
    expect(find.byType(NodeDetailScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}