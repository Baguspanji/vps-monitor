import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

/// Dialog tambah node: nama, nodeId slug, UID agent.
/// Menulis `meta` + `agentAccess/{agentUid}` ke RTDB, lalu menampilkan
/// potongan `agent/.env` siap salin.
Future<void> showAddNodeDialog(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (_) => const _AddNodeDialog(),
  );
}

class _AddNodeDialog extends ConsumerStatefulWidget {
  const _AddNodeDialog();

  @override
  ConsumerState<_AddNodeDialog> createState() => _AddNodeDialogState();
}

class _AddNodeDialogState extends ConsumerState<_AddNodeDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _nodeIdController = TextEditingController();
  final _agentUidController = TextEditingController();
  bool _nodeIdTouched = false;
  bool _submitting = false;
  String? _error;

  /// Terisi setelah node berhasil dibuat: tampilkan potongan .env.
  ({String ownerUid, String nodeId, String name})? _created;

  @override
  void dispose() {
    _nameController.dispose();
    _nodeIdController.dispose();
    _agentUidController.dispose();
    super.dispose();
  }

  void _onNameChanged(String value) {
    if (_nodeIdTouched) return;
    _nodeIdController.text = slugifyNodeId(value);
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final user = ref.read(currentUserProvider);
    if (user == null) {
      setState(() => _error = 'Sesi berakhir. Masuk lagi.');
      return;
    }
    final nodeId = _nodeIdController.text.trim();
    // Cegah menimpa node yang sudah ada.
    final existing = ref.read(nodesProvider).value ?? const <VpsNode>[];
    if (existing.any((n) => n.id == nodeId)) {
      setState(() => _error = 'Node ID "$nodeId" sudah dipakai.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref
          .read(vpsRepositoryProvider)
          .createNode(
            ownerUid: user.uid,
            nodeId: nodeId,
            name: _nameController.text.trim(),
            agentUid: _agentUidController.text.trim(),
          );
      if (mounted) {
        setState(() {
          _created = (
            ownerUid: user.uid,
            nodeId: nodeId,
            name: _nameController.text.trim(),
          );
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = errorMessage(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$label disalin.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final created = _created;
    return AlertDialog(
      title: Text(created == null ? 'Tambah node' : 'Node dibuat'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: created == null ? _buildForm(context) : _buildCreated(created),
        ),
      ),
      actions: created == null
          ? [
              TextButton(
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
                child: const Text('Batal'),
              ),
              FilledButton(
                onPressed: _submitting ? null : _submit,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      )
                    : const Text('Tambah node'),
              ),
            ]
          : [
              OutlinedButton.icon(
                onPressed: () => _copy(
                  agentEnvSnippet(
                    ownerUid: created.ownerUid,
                    nodeId: created.nodeId,
                    nodeName: created.name,
                  ),
                  'Potongan agent/.env',
                ),
                icon: const Icon(LucideIcons.copy, size: 17),
                label: const Text('Salin .env'),
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                child: const Text('Selesai'),
              ),
            ],
    );
  }

  Widget _buildForm(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Daftarkan VPS baru. Agent di VPS itu memakai akun agent '
            'tersendiri; UID-nya menghubungkan agent ke node ini.',
            style: TextStyle(color: scheme.onSurfaceVariant, height: 1.4),
          ),
          const SizedBox(height: 16),
          if (_error != null) ...[
            Text(_error!, style: TextStyle(color: scheme.error, height: 1.35)),
            const SizedBox(height: 12),
          ],
          TextFormField(
            controller: _nameController,
            textInputAction: TextInputAction.next,
            onChanged: _onNameChanged,
            validator: (v) =>
                (v ?? '').trim().isEmpty ? 'Nama node wajib diisi.' : null,
            decoration: const InputDecoration(
              labelText: 'Nama node',
              hintText: 'mis. VPS Jakarta',
              prefixIcon: Icon(LucideIcons.server, size: 19),
            ),
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _nodeIdController,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            onChanged: (_) => _nodeIdTouched = true,
            validator: (v) => validateNodeSlug(v ?? ''),
            decoration: const InputDecoration(
              labelText: 'Node ID',
              hintText: 'vps-jakarta',
              helperText: 'Slug huruf kecil; permanen, dipakai agent.',
              prefixIcon: Icon(LucideIcons.hash, size: 19),
            ),
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _agentUidController,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            validator: (v) => validateAgentUid(v ?? ''),
            onFieldSubmitted: (_) => _submit(),
            decoration: const InputDecoration(
              labelText: 'UID agent',
              hintText: 'UID akun agent di Firebase Auth',
              helperText:
                  'Buat akun agent di Firebase Console, salin UID-nya ke sini.',
              prefixIcon: Icon(LucideIcons.keyRound, size: 19),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCreated(
    ({String ownerUid, String nodeId, String name}) created,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final snippet = agentEnvSnippet(
      ownerUid: created.ownerUid,
      nodeId: created.nodeId,
      nodeName: created.name,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              LucideIcons.circleCheck,
              size: 20,
              color: AppColors.emerald,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Node "${created.name}" terdaftar. Pasang potongan ini '
                'di agent/.env pada VPS tersebut:',
                style: const TextStyle(height: 1.4),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: SelectableText(
            snippet,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              LucideIcons.triangleAlert,
              size: 16,
              color: AppColors.amber,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Jangan lupa mengisi FIREBASE_* serta AGENT_EMAIL dan '
                'AGENT_PASSWORD di agent/.env sesuai panduan pemasangan '
                'agent. Node tampil offline sampai agent pertama kali '
                'mengirim data.',
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
