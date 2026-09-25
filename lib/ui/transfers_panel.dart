import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/models.dart';
import '../state/app_state.dart';

class TransfersPanel extends StatelessWidget {
  final AppState state;
  const TransfersPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transfers = state.transfers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Text('传输记录', style: theme.textTheme.titleMedium),
              if (transfers.isNotEmpty) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text('${transfers.length}', style: theme.textTheme.labelSmall),
                ),
              ],
              const Spacer(),
              if (transfers.any((t) => t.isActive))
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ),
        if (transfers.isEmpty)
          const _EmptyTransfers()
        else
          for (final t in transfers) _TransferCard(state: state, transfer: t),
      ],
    );
  }
}

class _EmptyTransfers extends StatelessWidget {
  const _EmptyTransfers();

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
              Icon(Icons.inbox_outlined, size: 26, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                '暂无传输',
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
    final sending = transfer.isSend;

    final String subtitle;
    if (transfer.isError) {
      subtitle = transfer.error ?? '传输失败';
    } else if (transfer.isDone) {
      subtitle = '已完成 · ${formatBytes(transfer.totalBytes)}';
    } else {
      subtitle =
          '${formatBytes(transfer.doneBytes)} / ${formatBytes(transfer.totalBytes)} · ${formatSpeed(transfer.speed)}';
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
                  color: transfer.isError ? scheme.error : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${sending ? '发送至' : '接收自'} ${transfer.peerName}',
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
                          color: transfer.isError ? scheme.error : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (transfer.isActive)
                  IconButton(
                    tooltip: '取消',
                    onPressed: () => state.cancel(transfer.id),
                    icon: const Icon(Icons.close, size: 20),
                  )
                else if (transfer.isDone && !sending)
                  IconButton(
                    tooltip: '打开所在文件夹',
                    onPressed: () => _openFolder(context, transfer),
                    icon: const Icon(Icons.folder_open_outlined, size: 20),
                  )
                else
                  const SizedBox(width: 8),
              ],
            ),
            if (!transfer.isError) ...[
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
                      '${transfer.files.length} 个文件',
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

  Future<void> _openFolder(BuildContext context, TransferInfo t) async {
    final target = t.files.isNotEmpty ? t.files.first.path : null;
    if (target == null || target.isEmpty) return;
    final dir = File(target).parent.path;
    try {
      await launchUrl(Uri.file(dir));
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(dir)));
      }
    }
  }
}
