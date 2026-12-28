import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'history_chart.dart';

class NodeDetailScreen extends ConsumerStatefulWidget {
  const NodeDetailScreen({
    super.key,
    required this.nodeId,
    required this.nodeName,
  });

  final String nodeId;
  final String nodeName;

  @override
  ConsumerState<NodeDetailScreen> createState() => _NodeDetailScreenState();
}

class _NodeDetailScreenState extends ConsumerState<NodeDetailScreen> {
  Timer? _timer;
  String _range = '1h';

  HistoryArgs get _historyArgs => (nodeId: widget.nodeId, range: _range);

  @override
  void initState() {
    super.initState();
    // Data tiba lewat stream RTDB; timer hanya menyegarkan penilaian
    // online/offline dari ts.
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
    ref.invalidate(nodeDetailProvider(widget.nodeId));
    ref.invalidate(historyProvider(_historyArgs));
    try {
      await ref.read(nodeDetailProvider(widget.nodeId).future);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(nodeDetailProvider(widget.nodeId));
    final title = detailAsync.value?.name ?? widget.nodeName;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: detailAsync.when(
        loading: () => const SkeletonList(count: 2, height: 170),
        error: (error, _) => ErrorRetry(
          error: error,
          onRetry: () => ref.invalidate(nodeDetailProvider(widget.nodeId)),
        ),
        data: (node) {
          if (node == null) {
            return EmptyState(
              icon: LucideIcons.serverOff,
              title: 'Node tidak ditemukan',
              message:
                  'Node ini mungkin sudah dihapus. Kembali ke dashboard '
                  'untuk melihat daftar node terbaru.',
            );
          }
          final detail = (
            node: node,
            containers: node.latest?.containers ?? const <ContainerInfo>[],
          );
          return RefreshIndicator(
            onRefresh: _pullRefresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                _HostSummary(node: detail.node),
                const SizedBox(height: 20),
                const SectionTitle('Riwayat penggunaan'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(value: '1h', label: Text('1 jam')),
                            ButtonSegment(value: '6h', label: Text('6 jam')),
                            ButtonSegment(value: '24h', label: Text('24 jam')),
                            ButtonSegment(value: '7d', label: Text('7 hari')),
                          ],
                          selected: {_range},
                          showSelectedIcon: false,
                          onSelectionChanged: (selection) =>
                              setState(() => _range = selection.first),
                        ),
                        const SizedBox(height: 16),
                        _HistorySection(args: _historyArgs),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                SectionTitle(
                  'Container Docker',
                  trailing: Text(
                    '${detail.node.containerRunning}/${detail.node.containerTotal} jalan',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (detail.containers.isEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 28,
                        horizontal: 16,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            LucideIcons.container,
                            size: 30,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            detail.node.latest?.dockerAvailable == true
                                ? 'Tidak ada container di node ini.'
                                : 'Docker tidak terdeteksi atau belum ada data container.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  for (final container in detail.containers) ...[
                    _ContainerCard(container: container),
                    const SizedBox(height: 10),
                  ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _HistorySection extends ConsumerWidget {
  const _HistorySection({required this.args});

  final HistoryArgs args;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyAsync = ref.watch(historyProvider(args));
    return historyAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 44),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (error, _) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            Text(
              errorMessage(error),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => ref.invalidate(historyProvider(args)),
              icon: const Icon(LucideIcons.refreshCw, size: 16),
              label: const Text('Coba lagi'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42)),
            ),
          ],
        ),
      ),
      data: (points) => HistoryChart(points: points, range: args.range),
    );
  }
}

class _HostSummary extends StatelessWidget {
  const _HostSummary({required this.node});

  final VpsNode node;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final latest = node.latest;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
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
                      Text(
                        node.hostname.isNotEmpty ? node.hostname : node.name,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        node.lastSeen == null
                            ? 'Belum pernah terlihat'
                            : 'Terakhir terlihat ${relativeTime(node.lastSeen)} '
                                  '(${formatDateTime(node.lastSeen)})',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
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
            const SizedBox(height: 16),
            Divider(color: scheme.outlineVariant),
            const SizedBox(height: 14),
            _InfoRow(
              icon: LucideIcons.monitor,
              label: 'Sistem operasi',
              value: (latest?.os.isNotEmpty ?? false) ? latest!.os : '-',
            ),
            _InfoRow(
              icon: LucideIcons.layers,
              label: 'Kernel',
              value: (latest?.kernel.isNotEmpty ?? false)
                  ? latest!.kernel
                  : '-',
            ),
            _InfoRow(
              icon: LucideIcons.timer,
              label: 'Uptime',
              value: formatUptime(latest?.uptimeSeconds),
            ),
            _InfoRow(
              icon: LucideIcons.gauge,
              label: 'Load average',
              value: latest == null
                  ? '-'
                  : '${formatDecimal(latest.load1)} / '
                        '${formatDecimal(latest.load5)} / '
                        '${formatDecimal(latest.load15)}',
            ),
            _InfoRow(
              icon: LucideIcons.arrowDown,
              label: 'Unduh (rx)',
              value: formatBps(latest?.netRxBps),
            ),
            _InfoRow(
              icon: LucideIcons.arrowUp,
              label: 'Unggah (tx)',
              value: formatBps(latest?.netTxBps),
              last: true,
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.last = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 11),
      child: Row(
        children: [
          Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _ContainerCard extends StatelessWidget {
  const _ContainerCard({required this.container});

  final ContainerInfo container;

  Color get _stateColor => switch (container.state.toLowerCase()) {
    'running' => AppColors.emerald,
    'paused' || 'restarting' => AppColors.amber,
    'dead' => AppColors.red,
    _ => AppColors.slate500,
  };

  String get _stateLabel => switch (container.state.toLowerCase()) {
    'running' => 'Berjalan',
    'exited' => 'Berhenti',
    'paused' => 'Jeda',
    'restarting' => 'Restart',
    'created' => 'Dibuat',
    'dead' => 'Mati',
    '' => 'Tidak diketahui',
    _ => container.state,
  };

  Color? get _healthColor => switch (container.health.toLowerCase()) {
    'healthy' => AppColors.emerald,
    'unhealthy' => AppColors.red,
    'starting' => AppColors.amber,
    _ => null,
  };

  String get _healthLabel => switch (container.health.toLowerCase()) {
    'healthy' => 'Sehat',
    'unhealthy' => 'Tidak sehat',
    'starting' => 'Memulai',
    _ => container.health,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final healthColor = _healthColor;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  LucideIcons.container,
                  size: 20,
                  color: container.isRunning
                      ? AppColors.emerald
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        container.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (container.image.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          container.image,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    StatusChip(label: _stateLabel, color: _stateColor),
                    if (healthColor != null)
                      StatusChip(
                        label: _healthLabel,
                        color: healthColor,
                        icon: LucideIcons.heartPulse,
                      ),
                  ],
                ),
              ],
            ),
            if (container.status.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                container.status,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            MetricBar(
              label: 'CPU',
              percent: container.isRunning ? container.cpuPercent : null,
              compact: true,
            ),
            const SizedBox(height: 10),
            MetricBar(
              label: 'RAM',
              percent: container.memLimitBytes > 0
                  ? container.memPercent
                  : null,
              detail: container.memLimitBytes > 0
                  ? '${formatBytes(container.memUsedBytes)} / '
                        '${formatBytes(container.memLimitBytes)}'
                  : formatBytes(container.memUsedBytes),
              compact: true,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(
                  LucideIcons.rotateCw,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  'Restart ${container.restartCount} kali',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: container.restartCount > 0
                        ? AppColors.amber
                        : scheme.onSurfaceVariant,
                    fontWeight: container.restartCount > 0
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
