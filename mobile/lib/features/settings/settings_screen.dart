import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_info.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/push_service.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../nodes/add_node_dialog.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _copy(BuildContext context, String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$label disalin.')));
    }
  }

  Future<void> _logout(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Keluar?'),
        content: const Text(
          'Notifikasi push perangkat ini dicabut, lalu sesi Firebase '
          'diakhiri. Anda bisa masuk lagi kapan saja.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            child: const Text('Keluar'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // Cabut device dulu selagi sesi masih berlaku (best-effort).
    try {
      await ref
          .read(pushProvider.notifier)
          .unregisterForLogout()
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      // Logout tidak boleh tertahan jaringan.
    }
    try {
      await ref.read(authRepositoryProvider).signOut();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorMessage(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final themeMode = ref.watch(themeModeProvider);
    final nodesAsync = ref.watch(nodesProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Pengaturan')),
      body: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const SectionTitle('Akun', icon: LucideIcons.mail),
          Card(
            child: Column(
              children: [
                _SettingRow(
                  icon: LucideIcons.mail,
                  label: 'Email',
                  value: (user?.email.isNotEmpty ?? false) ? user!.email : '-',
                ),
                Divider(height: 1, indent: 56, color: scheme.outlineVariant),
                _SettingRow(
                  icon: LucideIcons.fingerprint,
                  label: 'UID owner (OWNER_UID agent)',
                  value: user?.uid ?? '-',
                  monospace: true,
                  trailing: IconButton(
                    onPressed: user == null
                        ? null
                        : () => _copy(context, user.uid, 'UID owner'),
                    icon: const Icon(LucideIcons.copy, size: 18),
                    tooltip: 'Salin UID owner',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'UID owner dibutuhkan di agent/.env tiap VPS (OWNER_UID).',
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 22),
          const SectionTitle('Tampilan', icon: LucideIcons.sun),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('Sistem'),
                    icon: Icon(LucideIcons.monitor, size: 16),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Terang'),
                    icon: Icon(LucideIcons.sun, size: 16),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Gelap'),
                    icon: Icon(LucideIcons.moon, size: 16),
                  ),
                ],
                selected: {themeMode},
                showSelectedIcon: false,
                onSelectionChanged: (s) =>
                    ref.read(themeModeProvider.notifier).set(s.first),
              ),
            ),
          ),
          const SizedBox(height: 22),
          const SectionTitle('Notifikasi push', icon: LucideIcons.bellRing),
          const _PushCard(),
          const SizedBox(height: 22),
          SectionTitle(
            'Node',
            icon: LucideIcons.server,
            trailing: TextButton.icon(
              onPressed: () => showAddNodeDialog(context),
              icon: const Icon(LucideIcons.plus, size: 16),
              label: const Text('Tambah node'),
            ),
          ),
          nodesAsync.when(
            loading: () => const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
            error: (error, _) => Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      errorMessage(error),
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => ref.invalidate(nodesProvider),
                      icon: const Icon(LucideIcons.refreshCw, size: 16),
                      label: const Text('Coba lagi'),
                    ),
                  ],
                ),
              ),
            ),
            data: (nodes) => nodes.isEmpty
                ? Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 24,
                        horizontal: 16,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            LucideIcons.serverOff,
                            size: 28,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Belum ada node. Tambahkan VPS pertama Anda, '
                            'lalu pasang agent di VPS tersebut.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  )
                : Card(
                    child: Column(
                      children: [
                        for (var i = 0; i < nodes.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              indent: 56,
                              color: scheme.outlineVariant,
                            ),
                          _NodeRow(
                            key: ValueKey('node-${nodes[i].id}'),
                            node: nodes[i],
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 22),
          const SectionTitle('Tentang', icon: LucideIcons.info),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const BrandLogo(size: 52),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          appName,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Versi $appVersion ($appBuild)',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          appPackageId,
                          style: TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 26),
          OutlinedButton.icon(
            onPressed: () => _logout(context, ref),
            icon: const Icon(LucideIcons.logOut, size: 18),
            label: const Text('Keluar'),
            style: OutlinedButton.styleFrom(
              foregroundColor: scheme.error,
              side: BorderSide(color: scheme.error.withValues(alpha: 0.5)),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.label,
    required this.value,
    this.monospace = false,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool monospace;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(icon, size: 19, color: scheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  value,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    fontFamily: monospace ? 'monospace' : null,
                  ),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _NodeRow extends ConsumerStatefulWidget {
  const _NodeRow({super.key, required this.node});

  final VpsNode node;

  @override
  ConsumerState<_NodeRow> createState() => _NodeRowState();
}

class _NodeRowState extends ConsumerState<_NodeRow> {
  bool _deleting = false;

  Future<void> _confirmDelete() async {
    final node = widget.node;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Hapus node "${node.name}"?'),
        content: const Text(
          'Data node ini (metrik, riwayat, alert) dan akses agent-nya '
          'dihapus dari Firebase. Agent di VPS harus dimatikan manual. '
          'Tindakan ini tidak bisa dibatalkan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 44),
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            child: const Text('Hapus node'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final uid = ref.read(currentUserProvider)?.uid;
    if (uid == null) return;
    setState(() => _deleting = true);
    try {
      await ref
          .read(vpsRepositoryProvider)
          .deleteNode(ownerUid: uid, nodeId: node.id, agentUid: node.agentUid);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Node "${node.name}" dihapus.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorMessage(e))));
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: (node.online ? AppColors.emerald : scheme.onSurfaceVariant)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              node.online ? LucideIcons.server : LucideIcons.serverOff,
              size: 19,
              color: node.online ? AppColors.emerald : scheme.onSurfaceVariant,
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
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${node.id} · ${node.online ? 'Online' : 'Offline'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _deleting ? null : _confirmDelete,
            icon: _deleting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(LucideIcons.trash2, size: 18),
            color: scheme.error,
            tooltip: 'Hapus node ${node.name}',
          ),
        ],
      ),
    );
  }
}

class _PushCard extends ConsumerWidget {
  const _PushCard();

  ({IconData icon, Color color, String title, String message}) _statusView(
    PushDisplayStatus status,
  ) => switch (status) {
    PushDisplayStatus.notConfigured => (
      icon: LucideIcons.bellOff,
      color: AppColors.amber,
      title: 'Firebase belum terkonfigurasi',
      message:
          'Pasang google-services.json / GoogleService-Info.plist '
          'lalu build ulang agar push aktif.',
    ),
    PushDisplayStatus.disabledByUser => (
      icon: LucideIcons.bellOff,
      color: AppColors.slate500,
      title: 'Notifikasi dimatikan',
      message: 'Perangkat ini tidak menerima alert push.',
    ),
    PushDisplayStatus.permissionDenied => (
      icon: LucideIcons.bellOff,
      color: AppColors.red,
      title: 'Izin notifikasi ditolak',
      message:
          'Izinkan notifikasi untuk VPS Monitor di pengaturan sistem '
          'perangkat, lalu nyalakan lagi toggle di bawah.',
    ),
    PushDisplayStatus.registered => (
      icon: LucideIcons.bellRing,
      color: AppColors.emerald,
      title: 'Notifikasi aktif',
      message:
          'Perangkat ini terdaftar menerima alert dari agent '
          '(offline, disk/RAM/CPU tinggi, container bermasalah).',
    ),
    PushDisplayStatus.preparing => (
      icon: LucideIcons.bell,
      color: AppColors.slate500,
      title: 'Menyiapkan notifikasi…',
      message: 'Meminta izin dan mendaftarkan perangkat ini.',
    ),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final push = ref.watch(pushProvider);
    final scheme = Theme.of(context).colorScheme;
    final view = _statusView(push.displayStatus);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: view.color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(view.icon, size: 20, color: view.color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        view.title,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        view.message,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (push.errorMessage != null) ...[
              const SizedBox(height: 12),
              Text(
                push.errorMessage!,
                style: TextStyle(color: scheme.error, height: 1.35),
              ),
            ],
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Terima notifikasi alert'),
              subtitle: const Text(
                'Mematikan mencabut perangkat ini dari daftar penerima.',
              ),
              value: push.enabled,
              onChanged: push.busy || !push.configured
                  ? null
                  : (value) => unawaited(
                      ref.read(pushProvider.notifier).setEnabled(value),
                    ),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: push.testBusy || !push.registered
                  ? null
                  : () => unawaited(ref.read(pushProvider.notifier).sendTest()),
              icon: push.testBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(LucideIcons.send, size: 16),
              label: const Text('Kirim notifikasi uji'),
            ),
            const SizedBox(height: 8),
            Text(
              'Notifikasi uji dikirim oleh agent: tiba maksimal ~1 '
              'interval agent (30 detik), dan hanya bila ada agent yang '
              'online serta FCM terkonfigurasi di VPS tersebut.',
              style: TextStyle(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            if (push.testMessage != null) ...[
              const SizedBox(height: 10),
              Text(push.testMessage!, style: const TextStyle(height: 1.4)),
            ],
          ],
        ),
      ),
    );
  }
}
