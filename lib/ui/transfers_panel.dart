import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';

class TransfersPanel extends StatelessWidget {
  final AppState state;
  const TransfersPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final transfers = state.transfers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Text(l10n.transfers, style: theme.textTheme.titleMedium),
              if (transfers.isNotEmpty) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${transfers.length}',
                    style: theme.textTheme.labelSmall,
                  ),
                ),
              ],
              const Spacer(),
              if (transfers.any((t) => t.isActive))
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              if (transfers.any((t) => !t.isActive))
                IconButton(
                  tooltip: l10n.clearHistory,
                  visualDensity: VisualDensity.compact,
                  onPressed: state.clearTransferHistory,
                  icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                ),
            ],
          ),
        ),
        if (transfers.isEmpty)
          _EmptyTransfers(text: l10n.noTransfers)
        else
          for (final t in transfers) _TransferCard(state: state, transfer: t),
      ],
    );
  }
}

class _EmptyTransfers extends StatelessWidget {
  final String text;
  const _EmptyTransfers({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 20),
        child: Center(
          child: Column(
            children: [
              Icon(
                Icons.inbox_outlined,
                size: 26,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TransferCard extends StatelessWidget {
  final AppState state;
  final TransferInfo transfer;
  const _TransferCard({required this.state, required this.transfer});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final sending = transfer.isSend;

    final paused = state.isTransferPaused(transfer.id);
    final String subtitle;
    if (paused) {
      subtitle = l10n.paused;
    } else if (transfer.status == 'cancelled') {
      subtitle = l10n.cancelled;
    } else if (transfer.isError) {
      subtitle = transfer.error == 'interrupted'
          ? l10n.transferInterrupted
          : transfer.error ?? l10n.transferFailed;
    } else if (transfer.status == 'waiting') {
      subtitle = l10n.waitingForPeer;
    } else if (transfer.isDone) {
      subtitle = l10n.completedSize(formatBytes(transfer.totalBytes));
    } else {
      subtitle = l10n.progressLine(
        formatBytes(transfer.doneBytes),
        formatBytes(transfer.totalBytes),
        formatSpeed(transfer.speed),
      );
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  transfer.isError
                      ? Icons.error_outline
                      : transfer.isDone
                      ? Icons.check_circle_outline
                      : sending
                      ? Icons.arrow_upward
                      : Icons.arrow_downward,
                  size: 20,
                  color: transfer.isError
                      ? scheme.error
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sending
                            ? l10n.sentTo(transfer.peerName)
                            : l10n.receivedFrom(transfer.peerName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: transfer.isError
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (paused)
                  IconButton(
                    tooltip: l10n.resume,
                    onPressed: () => state.resumePausedTransfer(transfer.id),
                    icon: const Icon(Icons.play_arrow, size: 20),
                  )
                else if (transfer.isActive) ...[
                  if (sending &&
                      transfer.room.isEmpty &&
                      state.isTransferPausable(transfer.id))
                    IconButton(
                      tooltip: l10n.pause,
                      onPressed: () => state.pauseTransfer(transfer.id),
                      icon: const Icon(Icons.pause, size: 20),
                    ),
                  IconButton(
                    tooltip: l10n.cancel,
                    onPressed: () => state.cancel(transfer.id),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ] else if (transfer.isDone && !sending) ...[
                  if (transfer.files.length == 1 &&
                      transfer.files.first.path.isNotEmpty)
                    IconButton(
                      tooltip: l10n.openFile,
                      onPressed: () => _openFile(context, transfer),
                      icon: const Icon(Icons.file_open_outlined, size: 20),
                    ),
                  IconButton(
                    tooltip: l10n.openFolder,
                    onPressed: () => _openFolder(context, transfer),
                    icon: const Icon(Icons.folder_open_outlined, size: 20),
                  ),
                ] else if (sending &&
                    transfer.isError &&
                    transfer.room.isEmpty &&
                    state.canRetryTransfer(transfer.id))
                  IconButton(
                    tooltip: l10n.retry,
                    onPressed: () => state.retryTransfer(transfer.id),
                    icon: const Icon(Icons.refresh, size: 20),
                  )
                else
                  const SizedBox(width: 8),
              ],
            ),
            if (!transfer.isError && !paused) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: transfer.progress,
                minHeight: 4,
                borderRadius: BorderRadius.circular(2),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  children: [
                    Text(
                      '${(transfer.progress * 100).toStringAsFixed(0)}%',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      l10n.filesCount(transfer.files.length),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _openFile(BuildContext context, TransferInfo t) async {
    final target = t.files.isNotEmpty ? t.files.first.path : null;
    if (target == null || target.isEmpty) return;
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.file(target),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(target)));
    }
  }

  Future<void> _openFolder(BuildContext context, TransferInfo t) async {
    final target = t.files.isNotEmpty ? t.files.first.path : null;
    if (target == null || target.isEmpty) return;
    final dir = File(target).parent.path;
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.file(dir),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(dir)));
    }
  }
}
