import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({super.key, this.active = true});

  final bool active;

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  bool _showActive = true;

  Future<void> _pullRefresh() async {
    ref.invalidate(nodesProvider);
    try {
      await ref.read(nodesProvider.future);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final nodesAsync = ref.watch(nodesProvider);
    final alerts = ref.watch(alertsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Alert')),
      body: nodesAsync.when(
        loading: () => const SkeletonList(height: 110),
        error: (error, _) => ErrorRetry(
          error: error,
          onRetry: () => ref.invalidate(nodesProvider),
        ),
        data: (_) {
          final active = alerts.where((a) => a.active).toList()
            ..sort((a, b) {
              if (a.isCritical != b.isCritical) return a.isCritical ? -1 : 1;
              return b.sinceMillis.compareTo(a.sinceMillis);
            });
          final history = alerts.where((a) => !a.active).toList()
            ..sort(
              (a, b) =>
                  (b.resolvedAtMillis == 0 ? b.sinceMillis : b.resolvedAtMillis)
                      .compareTo(
                        a.resolvedAtMillis == 0
                            ? a.sinceMillis
                            : a.resolvedAtMillis,
                      ),
            );
          final shown = _showActive ? active : history;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: true,
                      label: Text('Aktif (${active.length})'),
                      icon: const Icon(LucideIcons.bellRing, size: 16),
                    ),
                    ButtonSegment(
                      value: false,
                      label: Text('Riwayat (${history.length})'),
                      icon: const Icon(LucideIcons.history, size: 16),
                    ),
                  ],
                  selected: {_showActive},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) =>
                      setState(() => _showActive = s.first),
                ),
              ),
              if (_showActive && active.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      StatusChip(
                        label:
                            '${active.where((a) => a.isCritical).length} kritis',
                        color: AppColors.red,
                        icon: LucideIcons.octagonAlert,
                      ),
                      const SizedBox(width: 8),
                      StatusChip(
                        label:
                            '${active.where((a) => !a.isCritical).length} peringatan',
                        color: AppColors.amber,
                        icon: LucideIcons.triangleAlert,
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _pullRefresh,
                  child: shown.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            SizedBox(
                              height: MediaQuery.sizeOf(context).height * 0.55,
                              child: EmptyState(
                                icon: _showActive
                                    ? LucideIcons.circleCheck
                                    : LucideIcons.history,
                                title: _showActive
                                    ? 'Tidak ada alert aktif'
                                    : 'Belum ada riwayat alert',
                                message: _showActive
                                    ? 'Semua node dalam keadaan baik.'
                                    : 'Alert yang sudah selesai akan muncul di sini.',
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: shown.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (_, i) => FadeSlideIn(
                            key: ValueKey(
                              'alert-${shown[i].nodeId}-${shown[i].key}',
                            ),
                            index: i,
                            child: _AlertCard(alert: shown[i]),
                          ),
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _AlertCard extends ConsumerStatefulWidget {
  const _AlertCard({required this.alert});

  final AlertItem alert;

  @override
  ConsumerState<_AlertCard> createState() => _AlertCardState();
}

class _AlertCardState extends ConsumerState<_AlertCard> {
  bool _acking = false;

  Future<void> _ack() async {
    setState(() => _acking = true);
    try {
      final uid = ref.read(currentUserProvider)?.uid;
      if (uid == null) throw const AppException('Sesi berakhir. Masuk lagi.');
      await ref
          .read(vpsRepositoryProvider)
          .ackAlert(uid, widget.alert.nodeId, widget.alert.key);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Alert ditandai dibaca.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorMessage(e))));
      }
    } finally {
      if (mounted) setState(() => _acking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    final scheme = Theme.of(context).colorScheme;
    final color = alert.active
        ? (alert.isCritical ? AppColors.red : AppColors.amber)
        : AppColors.slate500;
    final time = alert.active ? alert.since : (alert.resolvedAt ?? alert.since);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Aksen tingkat keparahan di tepi kiri kartu.
            Container(width: 4, color: color),
            Expanded(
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
                            color: color.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Icon(
                            !alert.active
                                ? LucideIcons.circleCheck
                                : alert.isCritical
                                ? LucideIcons.octagonAlert
                                : LucideIcons.triangleAlert,
                            size: 20,
                            color: alert.active ? color : AppColors.emerald,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                alert.displayTitle,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  height: 1.35,
                                ),
                              ),
                              if (alert.message.isNotEmpty &&
                                  alert.message != alert.displayTitle) ...[
                                const SizedBox(height: 3),
                                Text(
                                  alert.message,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: scheme.onSurfaceVariant,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 4),
                              Text(
                                [
                                  if (alert.nodeName.isNotEmpty) alert.nodeName,
                                  if (alert.target.isNotEmpty) alert.target,
                                  relativeTime(time),
                                ].join(' · '),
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
                          label: alert.isCritical ? 'Kritis' : 'Peringatan',
                          color: alert.isCritical
                              ? AppColors.red
                              : AppColors.amber,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (alert.kind.isNotEmpty)
                          StatusChip(
                            label: alert.kind,
                            color: scheme.onSurfaceVariant,
                            icon: LucideIcons.info,
                          ),
                        if (!alert.active)
                          const StatusChip(
                            label: 'Selesai',
                            color: AppColors.emerald,
                            icon: LucideIcons.check,
                          ),
                        if (alert.isAcknowledged)
                          const StatusChip(
                            label: 'Sudah dibaca',
                            color: AppColors.slate500,
                            icon: LucideIcons.checkCheck,
                          ),
                        Text(
                          formatDateTime(time),
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (alert.active && !alert.isAcknowledged) ...[
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerRight,
                        child: OutlinedButton.icon(
                          onPressed: _acking ? null : _ack,
                          icon: _acking
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(LucideIcons.checkCheck, size: 17),
                          label: const Text('Tandai dibaca'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 42),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
