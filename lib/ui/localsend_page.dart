import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/localsend_controller.dart';
import 'common.dart';

class LocalSendCompatPage extends StatefulWidget {
  final LocalSendConfig config;
  final LocalSendBackendFactory? backendFactory;

  const LocalSendCompatPage({
    super.key,
    required this.config,
    this.backendFactory,
  });

  @override
  State<LocalSendCompatPage> createState() => _LocalSendCompatPageState();
}

class _LocalSendCompatPageState extends State<LocalSendCompatPage> {
  late final LocalSendController _controller;

  @override
  void initState() {
    super.initState();
    _controller = LocalSendController(
      config: widget.config,
      backendFactory: widget.backendFactory,
    )..start();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _sendFilesTo(Map<String, dynamic> peer) async {
    final l10n = AppLocalizations.of(context);
    final name = _str(peer, 'alias', _str(peer, 'address', 'LocalSend'));
    final fingerprint = _str(peer, 'fingerprint');
    List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles();
    } catch (_) {
      return;
    }
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) {
      if (mounted) showToast(context, l10n.localsendNoFiles);
      return;
    }
    final result = _controller.sendFiles(fingerprint, paths);
    if (!mounted) return;
    if (result['ok'] == true) {
      showToast(context, l10n.localsendSendingTo(paths.length, name));
    } else {
      showToast(
        context,
        l10n.localsendSendFailed(result['error']?.toString() ?? 'error'),
      );
    }
  }

  Future<void> _showAddAddressDialog() async {
    final l10n = AppLocalizations.of(context);
    final address = await showDialog<String>(
      context: context,
      builder: (_) => const _AddAddressDialog(),
    );
    if (!mounted || address == null) return;
    if (address.isEmpty) {
      showToast(context, l10n.localsendInvalidAddress);
      return;
    }
    final result = _controller.addPeer(address);
    if (!mounted) return;
    if (result['ok'] == true) {
      showToast(context, l10n.localsendAddedAddress(address));
    } else {
      showToast(
        context,
        l10n.localsendActionFailed(result['error']?.toString() ?? 'error'),
      );
    }
  }

  void _respond(String requestId, bool accept) {
    final l10n = AppLocalizations.of(context);
    final result = _controller.respond(requestId, accept);
    if (result['ok'] != true && mounted) {
      showToast(
        context,
        l10n.localsendActionFailed(result['error']?.toString() ?? 'error'),
      );
    }
  }

  void _cancelTransfer(String id) {
    final l10n = AppLocalizations.of(context);
    final result = _controller.cancel(id);
    if (result['ok'] != true && mounted) {
      showToast(
        context,
        l10n.localsendActionFailed(result['error']?.toString() ?? 'error'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(11),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.sync_alt_rounded,
                size: 20,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.localsendTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      body: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final horizontal = width < 600
                  ? 16.0
                  : width < 1000
                  ? 24.0
                  : 28.0;
              return SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  horizontal,
                  horizontal,
                  horizontal,
                  32,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _StatusCard(controller: _controller),
                        if (_controller.incoming != null) ...[
                          const SizedBox(height: 16),
                          _IncomingCard(
                            incoming: _controller.incoming!,
                            downloadDir: _controller.downloadDir,
                            onAccept: (id) => _respond(id, true),
                            onDecline: (id) => _respond(id, false),
                          ),
                        ],
                        const SizedBox(height: 24),
                        _DevicesSection(
                          controller: _controller,
                          onAddAddress: _showAddAddressDialog,
                          onSend: _sendFilesTo,
                        ),
                        const SizedBox(height: 24),
                        _TransfersSection(
                          controller: _controller,
                          onCancel: _cancelTransfer,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _AddAddressDialog extends StatefulWidget {
  const _AddAddressDialog();

  @override
  State<_AddAddressDialog> createState() => _AddAddressDialogState();
}

class _AddAddressDialogState extends State<_AddAddressDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.localsendAddByAddress),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          hintText: l10n.localsendAddressHint,
          prefixIcon: const Icon(Icons.lan_outlined),
        ),
        onSubmitted: (value) => Navigator.pop(context, value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(l10n.localsendAdd),
        ),
      ],
    );
  }
}

class _StatusCard extends StatelessWidget {
  final LocalSendController controller;
  const _StatusCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final running = controller.running;
    final error = controller.error;
    final fingerprint = controller.fingerprint;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(
              alpha: theme.brightness == Brightness.light ? 0.72 : 0.45,
            ),
            scheme.surfaceContainerLow,
          ],
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(14),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.sync_alt_rounded,
                  color: Colors.white,
                  size: 23,
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Text(
                  l10n.localsendDescription,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _StatusPill(
                running: running,
                label: error != null
                    ? l10n.localsendStartFailed
                    : running
                    ? l10n.localsendRunningOnPort(controller.port)
                    : l10n.localsendStopped,
              ),
              if (running && controller.config.alias.isNotEmpty)
                InfoPill(
                  text: controller.config.alias,
                  icon: Icons.devices_other_rounded,
                ),
            ],
          ),
          if (error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    error,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: controller.retry,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: Text(l10n.localsendRetry),
                  ),
                ],
              ),
            ),
          ],
          if (running && fingerprint.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              l10n.localsendFingerprint,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            SelectableText(
              fingerprint,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.shield_outlined,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  l10n.localsendIsolationNote,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final bool running;
  final String label;
  const _StatusPill({required this.running, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: running
            ? scheme.primaryContainer.withValues(alpha: 0.75)
            : scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: running ? scheme.primary : scheme.outline,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _IncomingCard extends StatelessWidget {
  final Map<String, dynamic> incoming;
  final String downloadDir;
  final ValueChanged<String> onAccept;
  final ValueChanged<String> onDecline;

  const _IncomingCard({
    required this.incoming,
    required this.downloadDir,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final requestId = _str(incoming, 'requestId');
    final alias = _str(incoming, 'alias', 'LocalSend');
    final model = _str(incoming, 'deviceModel');
    final files = _list(incoming['files']);
    final total = _int(incoming, 'totalSize');

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.primary, width: 1.3),
      ),
      color: scheme.primaryContainer.withValues(alpha: 0.28),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.file_download_outlined,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.localsendIncoming,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.localsendIncomingFrom(
                          alias,
                          files.length,
                          formatBytes(total),
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (model.isNotEmpty)
                        Text(
                          model,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: scheme.surface.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final file in files)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.insert_drive_file_outlined,
                            size: 17,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _str(file, 'fileName', 'file'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            formatBytes(_int(file, 'size')),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.localsendIncomingHint(downloadDir),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => onDecline(requestId),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: Text(l10n.localsendDecline),
                ),
                FilledButton.icon(
                  onPressed: () => onAccept(requestId),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: Text(l10n.localsendAccept),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DevicesSection extends StatelessWidget {
  final LocalSendController controller;
  final VoidCallback onAddAddress;
  final ValueChanged<Map<String, dynamic>> onSend;

  const _DevicesSection({
    required this.controller,
    required this.onAddAddress,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final peers = controller.peers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: l10n.localsendDevices,
          subtitle: l10n.localsendDevicesHint,
          count: peers.length,
          trailing: IconButton.outlined(
            tooltip: l10n.localsendAddByAddress,
            onPressed: controller.running ? onAddAddress : null,
            icon: const Icon(Icons.add_link_rounded, size: 19),
            style: IconButton.styleFrom(minimumSize: const Size(40, 40)),
          ),
        ),
        const SizedBox(height: 12),
        if (!controller.running && controller.error == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (peers.isEmpty)
          EmptyState(
            icon: Icons.lan_outlined,
            title: l10n.localsendNoDevices,
            description: l10n.localsendNoDevicesHint,
            minHeight: 190,
            action: OutlinedButton.icon(
              onPressed: controller.running ? onAddAddress : null,
              icon: const Icon(Icons.add_link_rounded, size: 18),
              label: Text(l10n.localsendAddByAddress),
            ),
          )
        else
          for (final peer in peers)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _PeerCard(peer: peer, onSend: () => onSend(peer)),
            ),
      ],
    );
  }
}

class _PeerCard extends StatelessWidget {
  final Map<String, dynamic> peer;
  final VoidCallback onSend;
  const _PeerCard({required this.peer, required this.onSend});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final alias = _str(peer, 'alias', _str(peer, 'address', 'LocalSend'));
    final model = _str(peer, 'deviceModel');
    final type = _str(peer, 'deviceType');
    final address = _str(peer, 'address');
    final port = _int(peer, 'port', 53317);
    final subtitleParts = <String>[
      if (model.isNotEmpty) model,
      '$address:$port',
    ];
    final icon = type == 'mobile'
        ? Icons.smartphone_rounded
        : (type == 'server' || type == 'headless')
        ? Icons.dns_rounded
        : Icons.computer_rounded;

    return Card(
      margin: EdgeInsets.zero,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 520;
          final action = wide
              ? FilledButton.tonalIcon(
                  onPressed: onSend,
                  icon: const Icon(Icons.send_rounded, size: 17),
                  label: Text(l10n.localsendSendFiles),
                )
              : IconButton.filledTonal(
                  tooltip: l10n.localsendSendFilesTo(alias),
                  onPressed: onSend,
                  icon: const Icon(Icons.send_rounded, size: 19),
                );
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 21, color: scheme.onPrimaryContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        alias,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                action,
              ],
            ),
          );
        },
      ),
    );
  }
}

class _TransfersSection extends StatelessWidget {
  final LocalSendController controller;
  final ValueChanged<String> onCancel;

  const _TransfersSection({required this.controller, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final transfers = controller.transfers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(title: l10n.localsendTransfers, count: transfers.length),
        const SizedBox(height: 12),
        if (transfers.isEmpty)
          EmptyState(
            icon: Icons.swap_vert_rounded,
            title: l10n.localsendNoTransfers,
            description: l10n.localsendNoTransfersHint,
            minHeight: 180,
          )
        else
          for (final transfer in transfers)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _TransferCard(
                transfer: transfer,
                onCancel: () => onCancel(_str(transfer, 'id')),
              ),
            ),
      ],
    );
  }
}

class _TransferCard extends StatelessWidget {
  final Map<String, dynamic> transfer;
  final VoidCallback onCancel;
  const _TransferCard({required this.transfer, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final id = _str(transfer, 'id');
    final direction = _str(transfer, 'direction', 'send');
    final peerAlias = _str(transfer, 'peerAlias', 'LocalSend');
    final fileName = _str(transfer, 'fileName', 'file');
    final size = _int(transfer, 'size');
    final done = _int(transfer, 'done');
    final status = _str(transfer, 'status', 'waiting');
    final error = _str(transfer, 'error');
    final savedPath = _str(transfer, 'path');
    final sending = direction == 'send';

    final active = status == 'waiting' || status == 'active';
    final IconData icon;
    final Color iconColor;
    final Color iconBackground;
    switch (status) {
      case 'completed':
        icon = Icons.check_circle_outline_rounded;
        iconColor = scheme.primary;
        iconBackground = scheme.primaryContainer.withValues(alpha: 0.6);
      case 'failed':
        icon = Icons.error_outline_rounded;
        iconColor = scheme.error;
        iconBackground = scheme.errorContainer.withValues(alpha: 0.55);
      case 'cancelled':
        icon = Icons.cancel_outlined;
        iconColor = scheme.onSurfaceVariant;
        iconBackground = scheme.surfaceContainerHighest.withValues(alpha: 0.7);
      case 'active':
        icon = sending
            ? Icons.arrow_upward_rounded
            : Icons.arrow_downward_rounded;
        iconColor = scheme.primary;
        iconBackground = scheme.primaryContainer.withValues(alpha: 0.6);
      default:
        icon = sending ? Icons.schedule_send_outlined : Icons.schedule_outlined;
        iconColor = scheme.onSurfaceVariant;
        iconBackground = scheme.surfaceContainerHighest.withValues(alpha: 0.7);
    }

    final String statusText;
    switch (status) {
      case 'completed':
        statusText = l10n.localsendStatusCompleted;
      case 'failed':
        statusText = l10n.localsendStatusFailed(
          error.isEmpty ? l10n.transferFailed : error,
        );
      case 'cancelled':
        statusText = l10n.localsendStatusCancelled;
      case 'active':
        statusText = l10n.localsendStatusActive;
      default:
        statusText = l10n.localsendStatusWaiting;
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: iconBackground,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 20, color: iconColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sending
                            ? l10n.localsendSentTo(peerAlias)
                            : l10n.localsendReceivedFrom(peerAlias),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$fileName · ${formatBytes(size)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        status == 'active'
                            ? '${formatBytes(done)} / ${formatBytes(size)} · $statusText'
                            : statusText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: status == 'failed'
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (active)
                  IconButton(
                    tooltip: l10n.localsendCancel,
                    onPressed: id.isEmpty ? null : onCancel,
                    icon: const Icon(Icons.close_rounded, size: 19),
                  ),
              ],
            ),
            if (status == 'active' && size > 0) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: (done / size).clamp(0.0, 1.0),
                  minHeight: 4,
                ),
              ),
            ],
            if (status == 'completed' && !sending && savedPath.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 50, right: 6),
                child: Text(
                  savedPath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _str(Map<String, dynamic> map, String key, [String fallback = '']) {
  final value = map[key];
  if (value == null) return fallback;
  final text = value.toString();
  return text.isEmpty ? fallback : text;
}

int _int(Map<String, dynamic> map, String key, [int fallback = 0]) {
  final value = map[key];
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

List<Map<String, dynamic>> _list(Object? value) {
  if (value is! List) return const [];
  return value
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
}
