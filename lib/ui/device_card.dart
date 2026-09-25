import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'actions.dart';

class DeviceCard extends StatelessWidget {
  final PeerInfo peer;
  final AppState state;
  const DeviceCard({super.key, required this.peer, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final online = peer.online;
    final color = online ? ShuttleColors.accent : theme.disabledColor;

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 300),
      opacity: online ? 1 : 0.55,
      child: Material(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: online ? () => pickAndSend(context, state, peer) : null,
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: online
                    ? ShuttleColors.seed.withValues(alpha: 0.18)
                    : theme.dividerColor.withValues(alpha: 0.3),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: ShuttleColors.seed.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(platformIcon(peer.platform), color: ShuttleColors.seed),
                    ),
                    const Spacer(),
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        boxShadow: online
                            ? [BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 8)]
                            : null,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  peer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  '${platformLabel(peer.platform)} · :${peer.tcpPort}',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: online ? () => pickAndSend(context, state, peer) : null,
                        icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                        label: const Text('Send'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      tooltip: 'Send a folder',
                      onPressed: online ? () => pickFolderAndSend(context, state, peer) : null,
                      icon: const Icon(Icons.folder_rounded, size: 20),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
