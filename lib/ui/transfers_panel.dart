import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/models.dart';
import '../state/app_state.dart';
import '../theme.dart';

class TransfersPanel extends StatelessWidget {
  final AppState state;
  const TransfersPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transfers = state.transfers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Row(
            children: [
              Icon(Icons.swap_vert_rounded, size: 20, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Text(
                'Transfers',
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              if (transfers.any((t) => t.isActive))
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: ShuttleColors.accent,
                  ),
                ),
            ],
          ),
        ),
        if (transfers.isEmpty)
          _EmptyTransfers()
        else
          ...transfers.map((t) => _TransferTile(state: state, transfer: t)),
      ],
    );
  }
}

class _EmptyTransfers extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
      child: Column(
        children: [
          Icon(Icons.inbox_rounded, size: 40, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5)),
          const SizedBox(height: 12),
          Text(
            'No transfers yet',
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            'Pick a device and send a file — or drop files anywhere.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}

class _TransferTile extends StatelessWidget {
  final AppState state;
  final TransferInfo transfer;
  const _TransferTile({required this.state, required this.transfer});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sending = transfer.isSend;
    final color = sending ? ShuttleColors.send : ShuttleColors.receive;
    final statusColor = transfer.isError
        ? ShuttleColors.danger
        : transfer.isDone
            ? ShuttleColors.accent
            : color;

    String subtitle;
    if (transfer.isError) {
      subtitle = transfer.error ?? 'Failed';
    } else if (transfer.isDone) {
      subtitle = 'Completed · ${formatBytes(transfer.totalBytes)}';
    } else {
      subtitle =
          '${formatBytes(transfer.doneBytes)} / ${formatBytes(transfer.totalBytes)} · ${formatSpeed(transfer.speed)}';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: theme.colorScheme.surface,
        border: Border.all(color: statusColor.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  transfer.isError
                      ? Icons.error_outline_rounded
                      : transfer.isDone
                          ? Icons.check_rounded
                          : sending
                              ? Icons.arrow_upward_rounded
                              : Icons.arrow_downward_rounded,
                  size: 20,
                  color: statusColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${sending ? 'To' : 'From'} ${transfer.peerName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: transfer.isError ? ShuttleColors.danger : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (transfer.isActive)
                IconButton(
                  tooltip: 'Cancel',
                  onPressed: () => state.cancel(transfer.id),
                  icon: const Icon(Icons.close_rounded, size: 20),
                )
              else if (transfer.isDone && !sending)
                IconButton.filledTonal(
                  tooltip: 'Show in folder',
                  onPressed: () => _openFolder(context, transfer),
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                ),
            ],
          ),
          if (!transfer.isError) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: transfer.progress),
                duration: const Duration(milliseconds: 350),
                builder: (_, value, _) => LinearProgressIndicator(
                  value: value,
                  minHeight: 6,
                  backgroundColor: statusColor.withValues(alpha: 0.12),
                  valueColor: AlwaysStoppedAnimation(statusColor),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '${(transfer.progress * 100).toStringAsFixed(0)}%',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text(
                  '${transfer.files.length} file(s)',
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _openFolder(BuildContext context, TransferInfo t) async {
    final target = t.files.isNotEmpty ? t.files.first.path : null;
    if (target == null || target.isEmpty) return;
    final dir = File(target).parent.path;
    final uri = Uri.file(dir);
    try {
      await launchUrl(uri);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(dir)));
      }
    }
  }
}
