import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'common.dart';

Future<void> pickAndSend(
  BuildContext context,
  AppState state,
  PeerInfo peer,
) async {
  final List<PlatformFile> files;
  try {
    files = await FilePicker.pickFiles();
  } catch (_) {
    return;
  }
  final paths = files.map((f) => f.path).whereType<String>().toList();
  if (paths.isEmpty) return;
  state.sendFiles(peer.id, paths);
  if (!context.mounted) return;
  _toast(
    context,
    AppLocalizations.of(context).sendingItems(paths.length, peer.name),
  );
}

Future<void> pickFolderAndSend(
  BuildContext context,
  AppState state,
  PeerInfo peer,
) async {
  final String? dir;
  try {
    dir = await FilePicker.getDirectoryPath();
  } catch (_) {
    return;
  }
  if (dir == null || dir.isEmpty) return;
  state.sendFiles(peer.id, [dir]);
  if (!context.mounted) return;
  _toast(
    context,
    AppLocalizations.of(context)
        .sendingFolder(dir.split(RegExp(r'[/\\]')).last, peer.name),
  );
}

Future<void> addPathsToStaging(
  BuildContext context,
  AppState state,
  List<String> paths,
) async {
  if (paths.isEmpty) return;
  final l10n = AppLocalizations.of(context);
  final added = await state.stagePaths(paths);
  if (!context.mounted) return;
  _toast(
    context,
    added > 0 ? l10n.stagedAdded(added) : l10n.stagedNothingAdded,
  );
}

Future<void> pickFilesToStage(BuildContext context, AppState state) async {
  final List<PlatformFile> files;
  try {
    files = await FilePicker.pickFiles();
  } catch (_) {
    return;
  }
  final paths = files.map((f) => f.path).whereType<String>().toList();
  if (paths.isEmpty || !context.mounted) return;
  await addPathsToStaging(context, state, paths);
}

Future<void> pickFolderToStage(BuildContext context, AppState state) async {
  final String? dir;
  try {
    dir = await FilePicker.getDirectoryPath();
  } catch (_) {
    return;
  }
  if (dir == null || dir.isEmpty || !context.mounted) return;
  await addPathsToStaging(context, state, [dir]);
}

void _toast(BuildContext context, String message) {
  showToast(context, message);
}

/// Returns an online peer, asking the user to choose when there are several.
Future<PeerInfo?> pickOnlinePeer(BuildContext context, AppState state) async {
  final l10n = AppLocalizations.of(context);
  final peers = state.onlinePeers;
  if (peers.isEmpty) {
    _toast(context, l10n.noOnlineDevices);
    return null;
  }
  if (peers.length == 1) return peers.first;

  return _showPeerPicker(context, title: l10n.chooseDevice, peers: peers);
}

Future<PeerInfo?> _showPeerPicker(
  BuildContext context, {
  required String title,
  required List<PeerInfo> peers,
}) {
  final wide = MediaQuery.sizeOf(context).width >= 720;

  Widget buildBody(BuildContext ctx) {
    final theme = Theme.of(ctx);
    final scheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, wide ? 18 : 4, 10, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style:
                      (wide
                              ? theme.textTheme.titleLarge
                              : theme.textTheme.titleMedium)
                          ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (wide)
                IconButton(
                  tooltip: MaterialLocalizations.of(ctx).closeButtonTooltip,
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (final p in peers)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 2,
                    ),
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        platformIcon(p.platform),
                        size: 21,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    title: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      p.addresses.isEmpty
                          ? platformLabel(p.platform)
                          : '${platformLabel(p.platform)} · ${p.addresses.first}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                    onTap: () => Navigator.pop(ctx, p),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(height: wide ? 16 : 8),
      ],
    );
  }

  if (wide) {
    return showDialog<PeerInfo>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 460,
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: buildBody(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<PeerInfo>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (ctx) => SafeArea(top: false, child: buildBody(ctx)),
  );
}

IconData platformIcon(String platform) {
  switch (platform.toLowerCase()) {
    case 'macos':
    case 'ios':
      return Icons.laptop_mac_rounded;
    case 'android':
      return Icons.phone_android_rounded;
    case 'windows':
      return Icons.desktop_windows_rounded;
    case 'linux':
      return Icons.terminal_rounded;
    default:
      return Icons.devices_rounded;
  }
}
