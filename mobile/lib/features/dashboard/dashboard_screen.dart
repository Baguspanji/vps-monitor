import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../node_detail/node_detail_screen.dart';
import '../nodes/add_node_dialog.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key, this.active = true});

  /// false saat tab lain aktif: timer penilaian online dimatikan.
  final bool active;

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.active) _startTimer();
  }

  @override
  void didUpdateWidget(DashboardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _startTimer();
    } else if (!widget.active && oldWidget.active) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _startTimer() {
    _timer?.cancel();
    // Data tiba lewat stream RTDB; timer hanya menyegarkan penilaian
    // online/offline dari ts dan teks "terakhir terlihat".
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _pullRefresh() async {
    // Stream RTDB selalu mutakhir; pull-to-refresh memasang ulang
    // listener (berguna setelah error koneksi/rules).
    ref.invalidate(nodesProvider);
    try {
      await ref.read(nodesProvider.future);
    } catch (_) {
      // Error ditampilkan state stream.
    }
  }

  @override
  Widget build(BuildContext context) {
    final nodesAsync = ref.watch(nodesProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            BrandLogo(size: 32),
            SizedBox(width: 10),
            Text('VPS Monitor'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showAddNodeDialog(context),
        backgroundColor: Theme.of(context).colorScheme.primary,
        foregroundColor: Theme.of(context).colorScheme.onPrimary,
        icon: const Icon(LucideIcons.plus, size: 20),
        label: const Text('Tambah node'),
      ),
      body: nodesAsync.when(
        loading: () => const SkeletonList(),
        error: (error, _) => ErrorRetry(
          error: error,
          onRetry: () => ref.invalidate(nodesProvider),
        ),
        data: (nodes) {
          if (nodes.isEmpty) {
            return RefreshIndicator(
              onRefresh: _pullRefresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SizedBox(
                    height: MediaQuery.sizeOf(context).height * 0.62,
                    child: EmptyState(
                      icon: LucideIcons.server,
                      title: 'Belum ada node',
                      message:
                          'Tambahkan VPS pertama Anda di tab Pengaturan, '
                          'lalu pasang agent di VPS tersebut.',
                      actionLabel: 'Ke Pengaturan',
                      actionIcon: LucideIcons.settings,
                      onAction: () =>
                          ref.read(homeTabProvider.notifier).select(2),
                    ),
                  ),
                ],
              ),
            );
          }
          final sorted = [...nodes]
            ..sort((a, b) {
              final ao = a.online, bo = b.online;
              if (ao != bo) return ao ? -1 : 1;
              return a.name.toLowerCase().compareTo(b.name.toLowerCase());
            });
          return RefreshIndicator(
            onRefresh: _pullRefresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                FadeSlideIn(child: _SummaryHeader(nodes: sorted)),
                const SizedBox(height: 18),
                const SectionTitle('Node', icon: LucideIcons.server),
                for (var i = 0; i < sorted.length; i++) ...[
                  FadeSlideIn(
                    // Kunci stabil per node: saat daftar di-sort ulang
                    // (online/offline berubah) elemen tidak tertukar/
                    // di-re-parent, sehingga pohon elemen tetap konsisten.
                    key: ValueKey('node-${sorted[i].id}'),
                    index: i + 1,
                    child: _NodeCard(node: sorted[i]),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Header ringkasan: node online/total, container jalan, alert aktif.
class _SummaryHeader extends StatelessWidget {
  const _SummaryHeader({required this.nodes});

  final List<VpsNode> nodes;

  @override
  Widget build(BuildContext context) {
    final online = nodes.where((n) => n.online).length;
    final containers = nodes.fold(0, (sum, n) => sum + n.containerRunning);
    final containersTotal = nodes.fold(0, (sum, n) => sum + n.containerTotal);
    final alerts = nodes.fold(0, (sum, n) => sum + n.activeAlerts);
    final allOnline = online == nodes.length;
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF16233B), AppColors.slate900, Color(0xFF06231F)],
        ),
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'RINGKASAN',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: AppColors.tealBright,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '$online dari ${nodes.length} node online',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      alerts > 0
                          ? '$alerts alert aktif perlu perhatian.'
                          : allOnline
                          ? 'Semua node sehat, tidak ada alert aktif.'
                          : 'Tidak ada alert aktif.',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.slate300,
                      ),
                    ),
                  ],
                ),
              ),
              PulseDot(
                color: allOnline
                    ? AppColors.tealBright
                    : (online == 0 ? AppColors.red : AppColors.amber),
                pulsing: online > 0,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(height: 1, color: Colors.white.withValues(alpha: 0.12)),
          const SizedBox(height: 14),
          Row(
            children: [
              _HeaderStat(
                icon: LucideIcons.server,
                value: '$online/${nodes.length}',
                label: 'Node online',
              ),
              _HeaderStat(
                icon: LucideIcons.container,
                value: '$containers/$containersTotal',
                label: 'Container jalan',
              ),
              _HeaderStat(
                icon: LucideIcons.bellRing,
                value: '$alerts',
                label: 'Alert aktif',
                valueColor: alerts > 0 ? const Color(0xFFFCA5A5) : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeaderStat extends StatelessWidget {
  const _HeaderStat({
    required this.icon,
    required this.value,
    required this.label,
    this.valueColor,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: AppColors.tealBright),
              const SizedBox(width: 6),
              Text(
                value,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: valueColor ?? Colors.white,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5, color: AppColors.slate400),
          ),
        ],
      ),
    );
  }
}

class _NodeCard extends StatelessWidget {
  const _NodeCard({required this.node});

  final VpsNode node;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final latest = node.latest;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                NodeDetailScreen(nodeId: node.id, nodeName: node.name),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: node.online
                          ? scheme.primaryContainer.withValues(alpha: 0.55)
                          : scheme.surfaceContainerHighest.withValues(
                              alpha: 0.6,
                            ),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: Icon(
                      node.online ? LucideIcons.server : LucideIcons.serverOff,
                      size: 21,
                      color: node.online
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          node.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          node.hostname.isNotEmpty
                              ? node.hostname
                              : 'Hostname belum diketahui',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusChip(
                    label: node.online ? 'Online' : 'Offline',
                    color: node.online ? AppColors.emerald : AppColors.slate500,
                    pulse: node.online,
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    LucideIcons.chevronRight,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              MetricBar(
                label: 'CPU',
                icon: LucideIcons.cpu,
                percent: latest?.cpuPercent,
              ),
              const SizedBox(height: 12),
              MetricBar(
                label: 'RAM',
                icon: LucideIcons.memoryStick,
                percent: latest?.memPercent,
                detail: latest == null
                    ? null
                    : '${formatBytes(latest.memUsedBytes)} / '
                          '${formatBytes(latest.memTotalBytes)}',
              ),
              const SizedBox(height: 12),
              MetricBar(
                label: 'Disk',
                icon: LucideIcons.hardDrive,
                percent: latest?.diskPercent,
                detail: latest == null
                    ? null
                    : '${formatBytes(latest.diskUsedBytes)} / '
                          '${formatBytes(latest.diskTotalBytes)}',
              ),
              const SizedBox(height: 14),
              Divider(color: scheme.outlineVariant),
              const SizedBox(height: 12),
              Wrap(
                spacing: 14,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _MetaItem(
                    icon: LucideIcons.container,
                    text:
                        '${node.containerRunning}/${node.containerTotal} container',
                  ),
                  _MetaItem(
                    icon: LucideIcons.clock,
                    text: node.lastSeen == null
                        ? 'Belum pernah terlihat'
                        : 'Terakhir terlihat ${relativeTime(node.lastSeen)}',
                  ),
                  if (node.activeAlerts > 0)
                    StatusChip(
                      label: '${node.activeAlerts} alert aktif',
                      color: AppColors.red,
                      icon: LucideIcons.bellRing,
                    ),
                ],
              ),
              if (latest == null) ...[
                const SizedBox(height: 10),
                Text(
                  'Belum ada data metrik. Pastikan agent berjalan di VPS ini.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaItem extends StatelessWidget {
  const _MetaItem({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: scheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
