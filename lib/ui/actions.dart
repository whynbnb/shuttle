import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';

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

Future<void> chooseDeviceThenSend(
  BuildContext context,
  AppState state,
  List<String> paths,
) async {
  if (paths.isEmpty) return;
  final l10n = AppLocalizations.of(context);
  final targets = state.onlinePeers;
  if (targets.isEmpty) {
    _toast(context, l10n.noOnlineDevices);
    return;
  }
  final peer = await showModalBottomSheet<PeerInfo>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text(
              AppLocalizations.of(ctx).sendItemsTo(paths.length),
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
          ),
          for (final p in targets)
            ListTile(
              leading: Icon(platformIcon(p.platform)),
              title: Text(p.name),
              subtitle: Text(platformLabel(p.platform)),
              onTap: () => Navigator.pop(ctx, p),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (peer != null) {
    state.sendFiles(peer.id, paths);
    if (context.mounted) {
      _toast(context, AppLocalizations.of(context).sendingTo(peer.name));
    }
  }
}

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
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

  return showModalBottomSheet<PeerInfo>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Text(
              AppLocalizations.of(ctx).chooseDevice,
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
          ),
          for (final p in peers)
            ListTile(
              leading: Icon(platformIcon(p.platform)),
              title: Text(p.name),
              subtitle: Text(platformLabel(p.platform)),
              onTap: () => Navigator.pop(ctx, p),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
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
