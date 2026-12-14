import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../state/app_state.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'text_dialog.dart';

class DeviceCard extends StatelessWidget {
  final PeerInfo peer;
  final AppState state;
  const DeviceCard({super.key, required this.peer, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final online = peer.online;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: scheme.surfaceContainerHighest,
                  child: Icon(
                    platformIcon(peer.platform),
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        peer.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Tooltip(
                        message: peer.addresses.join('\n'),
                        child: Text(
                          online
                              ? '${platformLabel(peer.platform)} · ${peer.addresses.join(' · ')}'
                              : l10n.offline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (state.isTrustedDevice(peer.id))
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Tooltip(
                      message: l10n.trustedDevices,
                      child: Icon(
                        Icons.verified_user_outlined,
                        size: 16,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                Icon(
                  online ? Icons.circle : Icons.circle_outlined,
                  size: 10,
                  color: online ? scheme.primary : scheme.outlineVariant,
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: online
                        ? () => pickAndSend(context, state, peer)
                        : null,
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(l10n.sendFiles),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.outlined(
                  tooltip: l10n.sendText,
                  onPressed: online
                      ? () => showComposeTextDialog(context, state, peer: peer)
                      : null,
                  icon: const Icon(Icons.notes_outlined, size: 20),
                ),
                const SizedBox(width: 8),
                IconButton.outlined(
                  tooltip: l10n.sendFolder,
                  onPressed: online
                      ? () => pickFolderAndSend(context, state, peer)
                      : null,
                  icon: const Icon(Icons.folder_outlined, size: 20),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
