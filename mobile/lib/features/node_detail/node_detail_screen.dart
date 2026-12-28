import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/repository.dart';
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

  String get _rangeLabel => switch (_range) {
    '6h' => '6 jam terakhir',
    '24h' => '24 jam terakhir',
    '7d' => '7 hari terakhir',
    _ => '1 jam terakhir',
  };

  @override
  void initState() {
    super.initState();
    // Data tiba lewat stream RTDB; timer hanya menyegarkan penilaian
    // online/offline dari ts dan timeout perintah restart.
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
    ref.invalidate(nodeCommandsProvider(widget.nodeId));
    try {
      await ref.read(nodeDetailProvider(widget.nodeId).future);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(nodeDetailProvider(widget.nodeId));
    final commandsAsync = ref.watch(nodeCommandsProvider(widget.nodeId));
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
          final containers = node.latest?.containers ?? const <ContainerInfo>[];
          final commands = commandsAsync.value ?? const <ContainerCommand>[];
          // Tombol restart menunggu stream perintah pertama tiba agar
          // tidak mengirim dobel saat perintah lama masih berjalan.
          final commandsReady = commandsAsync.hasValue;
          return RefreshIndicator(
            onRefresh: _pullRefresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                FadeSlideIn(child: _HostSummary(node: node)),
                if (!node.online) ...[
                  const SizedBox(height: 12),
                  FadeSlideIn(index: 1, child: _OfflineBanner(node: node)),
                ],
                const SizedBox(height: 22),
                SectionTitle(
                  'Riwayat penggunaan',
                  icon: LucideIcons.activity,
                  subtitle: '$_rangeLabel · CPU, RAM, dan Disk (%)',
                ),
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
                const SizedBox(height: 22),
                SectionTitle(
                  'Container Docker',
                  icon: LucideIcons.container,
                  trailing: StatusChip(
                    label:
                        '${node.containerRunning}/${node.containerTotal} jalan',
                    color: node.containerRunning > 0
                        ? AppColors.emerald
                        : AppColors.slate500,
                  ),
                ),
                if (commandsAsync.hasError) ...[
                  _CommandsErrorBanner(
                    error: commandsAsync.error!,
                    onRetry: () =>
                        ref.invalidate(nodeCommandsProvider(widget.nodeId)),
                  ),
                  const SizedBox(height: 10),
                ],
                if (containers.isEmpty)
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
                            node.latest?.dockerAvailable == true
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
                  for (var i = 0; i < containers.length; i++) ...[
                    FadeSlideIn(
                      key: ValueKey(
                        'container-${containers[i].id.isNotEmpty ? containers[i].id : containers[i].name}',
                      ),
                      index: i + 2,
                      child: _ContainerCard(
                        node: node,
                        container: containers[i],
                        command: latestCommandFor(commands, containers[i]),
                        commandsReady: commandsReady,
                      ),
                    ),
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

/// Penjelasan node offline (data basi + restart tidak tersedia).
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.node});

  final VpsNode node;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.amber.withValues(alpha: isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: AppColors.amber.withValues(alpha: isDark ? 0.4 : 0.3),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(LucideIcons.wifiOff, size: 19, color: AppColors.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Node offline — data di bawah adalah data terakhir '
              '(${node.lastSeen == null ? 'belum pernah terlihat' : 'terlihat ${relativeTime(node.lastSeen)}'}). '
              'Restart container tidak tersedia sampai agent online lagi.',
              style: const TextStyle(fontSize: 13, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

/// Stream perintah gagal dimuat: status restart mungkin tidak akurat.
class _CommandsErrorBanner extends StatelessWidget {
  const _CommandsErrorBanner({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(LucideIcons.circleAlert, size: 19, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Status perintah restart gagal dimuat',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  errorMessage(error),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            label: const Text('Coba lagi'),
          ),
        ],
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
            Icon(
              LucideIcons.wifiOff,
              size: 26,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 10),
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
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: node.online
                        ? scheme.primaryContainer.withValues(alpha: 0.55)
                        : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Icon(
                    node.online ? LucideIcons.server : LucideIcons.serverOff,
                    size: 22,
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
                        node.hostname.isNotEmpty ? node.hostname : node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
                const SizedBox(width: 8),
                StatusChip(
                  label: node.online ? 'Online' : 'Offline',
                  color: node.online ? AppColors.emerald : AppColors.slate500,
                  pulse: node.online,
                ),
              ],
            ),
            const SizedBox(height: 18),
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
              last: true,
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _InfoTile(
                    icon: LucideIcons.timer,
                    label: 'Uptime',
                    value: formatUptime(latest?.uptimeSeconds),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _InfoTile(
                    icon: LucideIcons.gauge,
                    label: 'Load average',
                    value: latest == null
                        ? '-'
                        : '${formatDecimal(latest.load1)} / '
                              '${formatDecimal(latest.load5)} / '
                              '${formatDecimal(latest.load15)}',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _InfoTile(
                    icon: LucideIcons.arrowDown,
                    label: 'Unduh (rx)',
                    value: formatBps(latest?.netRxBps),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _InfoTile(
                    icon: LucideIcons.arrowUp,
                    label: 'Unggah (tx)',
                    value: formatBps(latest?.netTxBps),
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _ContainerCard extends ConsumerStatefulWidget {
  const _ContainerCard({
    required this.node,
    required this.container,
    required this.command,
    required this.commandsReady,
  });

  final VpsNode node;
  final ContainerInfo container;

  /// Perintah restart terbaru untuk container ini (dari stream RTDB).
  final ContainerCommand? command;

  /// Stream perintah sudah tiba minimal sekali.
  final bool commandsReady;

  @override
  ConsumerState<_ContainerCard> createState() => _ContainerCardState();
}

class _ContainerCardState extends ConsumerState<_ContainerCard> {
  bool _sending = false;
  String? _sendError;

  /// Perintah yang baru saja dikirim dari kartu ini; status optimistis
  /// ditampilkan sampai stream RTDB menggemakan perintah yang sama.
  String? _sentCommandId;
  DateTime? _sentAt;

  ContainerInfo get container => widget.container;
  ContainerCommand? get command => widget.command;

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

  /// Alasan tombol restart nonaktif (null = boleh restart).
  String? get _disabledReason {
    if (!widget.node.online) {
      return 'Node offline, restart tidak tersedia.';
    }
    if (!container.isRunning) {
      return switch (container.state.toLowerCase()) {
        'exited' => 'Container berhenti, tidak perlu di-restart.',
        'paused' => 'Container dijeda, restart hanya untuk yang berjalan.',
        'restarting' => 'Container sedang restart.',
        _ => 'Container tidak berjalan, restart tidak tersedia.',
      };
    }
    if (!widget.commandsReady) return 'Memuat status perintah…';
    return null;
  }

  Future<void> _confirmAndRestart() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(LucideIcons.rotateCcw, color: AppColors.amber),
        title: const Text('Restart container?'),
        content: Text(
          'Container "${container.name}" di node "${widget.node.name}" '
          'akan dihentikan sesaat lalu dijalankan lagi. Layanan di '
          'dalamnya tidak tersedia selama beberapa detik.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(LucideIcons.rotateCcw, size: 17),
            label: const Text('Restart'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      final uid = ref.read(currentUserProvider)?.uid;
      if (uid == null) {
        throw const AppException('Sesi berakhir. Masuk lagi.');
      }
      final commandId = await ref
          .read(vpsRepositoryProvider)
          .requestContainerRestart(
            ownerUid: uid,
            nodeId: widget.node.id,
            container: container,
          );
      if (mounted) {
        setState(() {
          _sentCommandId = commandId;
          _sentAt = DateTime.now();
        });
      }
    } catch (e) {
      // Kegagalan menulis perintah (rules/jaringan) tampil jelas,
      // bukan diam: baris error di kartu + snackbar.
      final message = 'Gagal mengirim perintah restart: ${errorMessage(e)}';
      if (mounted) {
        setState(() => _sendError = message);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final healthColor = _healthColor;
    final now = DateTime.now();
    final cmd = command;
    final stale = cmd?.isStaleAt(now) ?? false;
    final optimisticPending =
        _sentCommandId != null &&
        cmd?.id != _sentCommandId &&
        _sentAt != null &&
        now.difference(_sentAt!) < const Duration(seconds: 30);
    final busy =
        _sending || optimisticPending || ((cmd?.isActive ?? false) && !stale);
    final disabledReason = _disabledReason;
    final canRestart = disabledReason == null && !busy;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color:
                        (container.isRunning
                                ? AppColors.emerald
                                : scheme.onSurfaceVariant)
                            .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Icon(
                    LucideIcons.container,
                    size: 19,
                    color: container.isRunning
                        ? AppColors.emerald
                        : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 11),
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
            const SizedBox(height: 12),
            Divider(color: scheme.outlineVariant),
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(
                  LucideIcons.rotateCw,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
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
                ),
                Tooltip(
                  message:
                      disabledReason ??
                      (busy
                          ? 'Perintah restart sedang diproses'
                          : 'Restart container ${container.name}'),
                  child: OutlinedButton.icon(
                    onPressed: canRestart ? _confirmAndRestart : null,
                    icon: busy
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(LucideIcons.rotateCcw, size: 16),
                    label: Text(_sending ? 'Mengirim…' : 'Restart'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      foregroundColor: AppColors.amber,
                      side: BorderSide(
                        color: AppColors.amber.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (disabledReason != null) ...[
              const SizedBox(height: 8),
              Text(
                disabledReason,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
            if (_sendError != null) ...[
              const SizedBox(height: 10),
              _CommandStatusRow(
                icon: LucideIcons.circleAlert,
                color: scheme.error,
                text: _sendError!,
              ),
            ] else if (optimisticPending || cmd != null) ...[
              const SizedBox(height: 10),
              _commandStatus(
                context,
                cmd,
                stale: stale,
                optimistic: optimisticPending,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Baris status inline mengikuti stream perintah. Status terminal
  /// hanya ditampilkan 15 menit agar kartu tidak basi selamanya;
  /// perintah aktif yang melewati [commandTimeout] ditampilkan
  /// kedaluwarsa (agent tidak merespons).
  Widget _commandStatus(
    BuildContext context,
    ContainerCommand? cmd, {
    required bool stale,
    required bool optimistic,
  }) {
    final scheme = Theme.of(context).colorScheme;
    if (optimistic || cmd == null) {
      return const _CommandStatusRow(
        icon: LucideIcons.hourglass,
        color: AppColors.amber,
        text: 'Menunggu agent…',
        spinner: true,
      );
    }
    if (stale) {
      return const _CommandStatusRow(
        icon: LucideIcons.timerOff,
        color: AppColors.amber,
        text: 'Agent tidak merespons — perintah kedaluwarsa. Coba lagi.',
      );
    }
    final recent =
        DateTime.now().millisecondsSinceEpoch -
            (cmd.completedAtMillis > 0
                ? cmd.completedAtMillis
                : cmd.requestedAtMillis) <
        const Duration(minutes: 15).inMilliseconds;
    return switch (cmd.status) {
      'pending' => const _CommandStatusRow(
        icon: LucideIcons.hourglass,
        color: AppColors.amber,
        text: 'Menunggu agent…',
        spinner: true,
      ),
      'running' => const _CommandStatusRow(
        icon: LucideIcons.rotateCcw,
        color: AppColors.amber,
        text: 'Me-restart container…',
        spinner: true,
      ),
      'done' when recent => _CommandStatusRow(
        icon: LucideIcons.circleCheck,
        color: AppColors.emerald,
        text: cmd.resultMessage.isEmpty
            ? 'Restart berhasil.'
            : 'Restart berhasil. ${cmd.resultMessage}',
      ),
      'failed' when recent => _CommandStatusRow(
        icon: LucideIcons.circleAlert,
        color: scheme.error,
        text: cmd.resultMessage.isEmpty
            ? 'Gagal: agent melaporkan kegagalan restart.'
            : 'Gagal: ${cmd.resultMessage}',
      ),
      'expired' when recent => const _CommandStatusRow(
        icon: LucideIcons.timerOff,
        color: AppColors.amber,
        text: 'Kedaluwarsa — agent tidak merespons. Coba lagi.',
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

class _CommandStatusRow extends StatelessWidget {
  const _CommandStatusRow({
    required this.icon,
    required this.color,
    required this.text,
    this.spinner = false,
  });

  final IconData icon;
  final Color color;
  final String text;
  final bool spinner;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.16 : 0.09),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (spinner)
            SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(strokeWidth: 2, color: color),
            )
          else
            Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: color,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
