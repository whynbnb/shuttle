import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'common.dart';

class TransfersPanel extends StatelessWidget {
  final AppState state;
  const TransfersPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final transfers = state.transfers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: l10n.transfers,
          count: transfers.length,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (transfers.any((t) => t.isActive))
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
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
        const SizedBox(height: 14),
        if (transfers.isEmpty)
          EmptyState(
            icon: Icons.swap_vert_rounded,
            title: l10n.noTransfers,
            description: l10n.noTransfersHint,
            minHeight: 220,
          )
        else
          for (final t in transfers) _TransferCard(state: state, transfer: t),
      ],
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

    final active = transfer.isActive && !paused && !transfer.isError;
    final icon = transfer.isError
        ? Icons.error_outline_rounded
        : transfer.isDone
        ? Icons.check_circle_outline_rounded
        : sending
        ? Icons.arrow_upward_rounded
        : Icons.arrow_downward_rounded;
    final iconColor = transfer.isError
        ? scheme.error
        : transfer.isDone
        ? scheme.primary
        : scheme.onSurfaceVariant;
    final iconBackground = transfer.isError
        ? scheme.errorContainer.withValues(alpha: 0.55)
        : scheme.primaryContainer.withValues(alpha: 0.6);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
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
                            ? l10n.sentTo(transfer.peerName)
                            : l10n.receivedFrom(transfer.peerName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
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
                    icon: const Icon(Icons.play_arrow_rounded, size: 20),
                  )
                else if (transfer.isActive) ...[
                  if (sending &&
                      transfer.room.isEmpty &&
                      state.isTransferPausable(transfer.id))
                    IconButton(
                      tooltip: l10n.pause,
                      onPressed: () => state.pauseTransfer(transfer.id),
                      icon: const Icon(Icons.pause_rounded, size: 20),
                    ),
                  IconButton(
                    tooltip: l10n.cancel,
                    onPressed: () => state.cancel(transfer.id),
                    icon: const Icon(Icons.close_rounded, size: 20),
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
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  )
                else
                  const SizedBox(width: 8),
              ],
            ),
            if (active) ...[
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Column(
                  children: [
                    LinearProgressIndicator(
                      value: transfer.progress,
                      minHeight: 5,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    const SizedBox(height: 6),
                    Row(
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
      showToast(context, target);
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
      showToast(context, dir);
    }
  }
}
