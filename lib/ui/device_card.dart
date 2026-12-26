import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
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
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: online
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    platformIcon(peer.platform),
                    size: 23,
                    color: online
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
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
                              peer.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (state.isTrustedDevice(peer.id)) ...[
                            const SizedBox(width: 5),
                            Tooltip(
                              message: l10n.trustedDevices,
                              child: Icon(
                                Icons.verified_user_rounded,
                                size: 15,
                                color: scheme.primary,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Tooltip(
                        message: peer.addresses.join('\n'),
                        child: Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: online
                                    ? scheme.primary
                                    : scheme.outlineVariant,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                online
                                    ? _addressSummary(peer, l10n.offline)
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
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: online
                        ? () => pickAndSend(context, state, peer)
                        : null,
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(
                      l10n.sendFiles,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _SmallActionButton(
                  tooltip: l10n.sendText,
                  onPressed: online
                      ? () => showComposeTextDialog(context, state, peer: peer)
                      : null,
                  icon: Icons.notes_rounded,
                ),
                const SizedBox(width: 6),
                _SmallActionButton(
                  tooltip: l10n.sendFolder,
                  onPressed: online
                      ? () => pickFolderAndSend(context, state, peer)
                      : null,
                  icon: Icons.folder_outlined,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _addressSummary(PeerInfo peer, String offline) {
  if (peer.addresses.isEmpty) return platformLabel(peer.platform);
  final first = peer.addresses.first;
  final more = peer.addresses.length > 1
      ? ' +${peer.addresses.length - 1}'
      : '';
  return '${platformLabel(peer.platform)} · $first$more';
}

class _SmallActionButton extends StatelessWidget {
  final String tooltip;
  final VoidCallback? onPressed;
  final IconData icon;
  const _SmallActionButton({
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton.outlined(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
      style: IconButton.styleFrom(
        minimumSize: const Size(40, 40),
        padding: EdgeInsets.zero,
        fixedSize: const Size(40, 40),
      ),
    );
  }
}
