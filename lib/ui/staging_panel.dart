import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'actions.dart';
import 'common.dart';

/// Staging area shown on the devices page. Dropped or picked files wait here
/// until the user chooses a recipient.
class StagingArea extends StatelessWidget {
  final AppState state;
  const StagingArea({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final items = state.stagedItems;
    final hasItems = items.isNotEmpty;

    return Card(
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
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.move_to_inbox_outlined,
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              l10n.stagingArea,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (hasItems) ...[
                            const SizedBox(width: 8),
                            CountChip(text: '${items.length}', highlight: true),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hasItems
                            ? l10n.stagedSummary(
                                items.length,
                                formatBytes(state.stagedTotalBytes),
                              )
                            : l10n.stagingEmptySubtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (hasItems)
                  IconButton(
                    tooltip: l10n.clearStaging,
                    visualDensity: VisualDensity.compact,
                    onPressed: state.clearStagedItems,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (!hasItems)
              _EmptyDropZone(
                onPickFiles: () => pickFilesToStage(context, state),
                onPickFolder: () => pickFolderToStage(context, state),
              )
            else ...[
              _StagedList(state: state, items: items),
              const SizedBox(height: 12),
              _StagingActions(state: state),
            ],
          ],
        ),
      ),
    );
  }
}

class _EmptyDropZone extends StatelessWidget {
  final VoidCallback onPickFiles;
  final VoidCallback onPickFolder;
  const _EmptyDropZone({required this.onPickFiles, required this.onPickFolder});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);

    return CustomPaint(
      painter: _DashedRoundedBorderPainter(
        color: scheme.outlineVariant.withValues(alpha: 0.9),
        radius: 14,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.28),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.7),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.upload_file_outlined,
                size: 24,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.dropFilesHere,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Text(
                l10n.stagingEmptyHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: onPickFiles,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: Text(l10n.addFiles),
                ),
                OutlinedButton.icon(
                  onPressed: onPickFolder,
                  icon: const Icon(Icons.folder_outlined, size: 18),
                  label: Text(l10n.addFolder),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StagedList extends StatelessWidget {
  final AppState state;
  final List<StagedItem> items;
  const _StagedList({required this.state, required this.items});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 236),
      child: SingleChildScrollView(
        child: Column(
          children: [
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.35,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          item.isDirectory
                              ? Icons.folder_outlined
                              : Icons.insert_drive_file_outlined,
                          size: 18,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              item.isDirectory
                                  ? '${l10n.folder} · ${formatBytes(item.size)}'
                                  : formatBytes(item.size),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.remove,
                        onPressed: () => state.removeStagedItem(item.path),
                        icon: const Icon(Icons.close_rounded, size: 18),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        padding: EdgeInsets.zero,
                      ),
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

class _StagingActions extends StatelessWidget {
  final AppState state;
  const _StagingActions({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final online = state.onlinePeers;
    final singlePeer = online.length == 1 ? online.first : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: online.isEmpty
                  ? null
                  : () => _sendToPeer(context, state),
              icon: const Icon(Icons.send_rounded, size: 18),
              label: Text(
                singlePeer != null
                    ? l10n.sendToNamedDevice(singlePeer.name)
                    : l10n.sendToDevice,
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => _sendToRoom(context, state),
              icon: const Icon(Icons.forum_outlined, size: 18),
              label: Text(l10n.sendToChatRoom),
            ),
            TextButton.icon(
              onPressed: () => pickFilesToStage(context, state),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(l10n.addFiles),
            ),
          ],
        ),
        if (online.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.noOnlineDevices,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _sendToPeer(BuildContext context, AppState state) async {
    final l10n = AppLocalizations.of(context);
    final peer = await pickOnlinePeer(context, state);
    if (peer == null) return;
    final count = state.stagedItems.length;
    final id = state.sendStagedToPeer(peer.id);
    if (!context.mounted) return;
    if (id == null) {
      showToast(context, l10n.roomSendFailed);
    } else {
      showToast(context, l10n.sendingItems(count, peer.name));
    }
  }

  void _sendToRoom(BuildContext context, AppState state) {
    final l10n = AppLocalizations.of(context);
    final count = state.stagedItems.length;
    final id = state.sendStagedToRoom();
    if (id == null) {
      showToast(context, l10n.noRoomMembers);
      return;
    }
    showToast(context, l10n.sendingItems(count, l10n.chatRoom));
  }
}

class _DashedRoundedBorderPainter extends CustomPainter {
  final Color color;
  final double radius;
  static const double strokeWidth = 1.2;
  static const double dash = 7;
  static const double gap = 5;

  const _DashedRoundedBorderPainter({
    required this.color,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedBorderPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.radius != radius;
  }
}
