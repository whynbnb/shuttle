import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../state/app_state.dart';

Future<void> pickAndSend(BuildContext context, AppState state, PeerInfo peer) async {
  final files = await FilePicker.pickFiles();
  final paths = files.map((f) => f.path).whereType<String>().toList();
  if (paths.isEmpty) return;
  state.sendFiles(peer.id, paths);
  if (!context.mounted) return;
  _toast(context, 'Sending ${paths.length} item(s) to ${peer.name}');
}

Future<void> pickFolderAndSend(BuildContext context, AppState state, PeerInfo peer) async {
  final dir = await FilePicker.getDirectoryPath();
  if (dir == null || dir.isEmpty) return;
  state.sendFiles(peer.id, [dir]);
  if (!context.mounted) return;
  _toast(context, 'Sending folder "${dir.split('/').last}" to ${peer.name}');
}

Future<void> chooseDeviceThenSend(
  BuildContext context,
  AppState state,
  List<String> paths,
) async {
  if (paths.isEmpty) return;
  final targets = state.onlinePeers;
  if (targets.isEmpty) {
    _toast(context, 'No online devices to send to');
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
              'Send ${paths.length} item(s) to…',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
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
    if (context.mounted) _toast(context, 'Sending to ${peer.name}');
  }
}

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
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
