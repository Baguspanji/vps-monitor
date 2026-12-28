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
      appBar: AppBar(title: const Text('Dashboard')),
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
                _SummaryRow(nodes: sorted),
                const SizedBox(height: 16),
                for (final node in sorted) ...[
                  _NodeCard(node: node),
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

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.nodes});

  final List<VpsNode> nodes;

  @override
  Widget build(BuildContext context) {
    final online = nodes.where((n) => n.online).length;
    final containers = nodes.fold(0, (sum, n) => sum + n.containerRunning);
    final alerts = nodes.fold(0, (sum, n) => sum + n.activeAlerts);
    return Row(
      children: [
        _Stat(
          icon: LucideIcons.server,
          label: 'Node online',
          value: '$online/${nodes.length}',
          color: AppColors.emerald,
        ),
        const SizedBox(width: 10),
        _Stat(
          icon: LucideIcons.container,
          label: 'Container jalan',
          value: '$containers',
          color: AppColors.teal,
        ),
        const SizedBox(width: 10),
        _Stat(
          icon: LucideIcons.bellRing,
          label: 'Alert aktif',
          value: '$alerts',
          color: alerts > 0 ? AppColors.red : AppColors.slate500,
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(height: 8),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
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
                      color: scheme.primaryContainer.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      LucideIcons.server,
                      size: 21,
                      color: scheme.primary,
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
        Text(
          text,
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
