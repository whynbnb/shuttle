import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';

class ChatRoomPage extends StatefulWidget {
  final AppState state;
  const ChatRoomPage({super.key, required this.state});

  @override
  State<ChatRoomPage> createState() => _ChatRoomPageState();
}

class _ChatRoomPageState extends State<ChatRoomPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.state.setRoomVisible(widget.state.room);
    });
  }

  @override
  void dispose() {
    widget.state.setRoomVisible(null);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _sendText() {
    final text = _input.text;
    if (text.trim().isEmpty) return;
    final l10n = AppLocalizations.of(context);
    if (utf8.encode(text).length > kMaxTextBytes) {
      _toast(l10n.textTooLarge);
      return;
    }
    final id = widget.state.sendRoomText(text);
    if (id == null) {
      _toast(l10n.noRoomMembers);
      return;
    }
    _input.clear();
  }

  Future<void> _pickFiles() async {
    final List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final paths = files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) return;
    _sendFiles(paths);
  }

  Future<void> _pickFolder() async {
    final String? dir;
    try {
      dir = await FilePicker.getDirectoryPath();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (dir == null || dir.isEmpty) return;
    _sendFiles([dir]);
  }

  void _sendFiles(List<String> paths) {
    final l10n = AppLocalizations.of(context);
    final id = widget.state.sendRoomFiles(paths);
    if (id == null) {
      _toast(l10n.noRoomMembers);
      return;
    }
    _toast(l10n.sendingItems(paths.length, l10n.chatRoom));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final state = widget.state;
        final theme = Theme.of(context);
        final l10n = AppLocalizations.of(context);
        final messages = state.roomMessages
            .where((m) => m.room == state.room)
            .toList();
        final online = state.onlineRoomPeers;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.chatRoom, style: theme.textTheme.titleLarge),
                Text(
                  state.room,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            actions: [
              PopupMenuButton<String>(
                onSelected: (value) async {
                  if (value == 'export') {
                    final path = state.exportRoomHistory();
                    _toast(
                      path == null
                          ? l10n.roomSendFailed
                          : l10n.roomExported(path),
                    );
                  } else if (value == 'clear') {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text(l10n.roomClearConfirmTitle),
                        content: Text(l10n.roomClearConfirmBody),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: Text(l10n.cancel),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: Text(l10n.clear),
                          ),
                        ],
                      ),
                    );
                    if (ok == true) {
                      state.clearRoomHistory();
                      _toast(l10n.roomCleared);
                    }
                  }
                },
                itemBuilder: (ctx) => [
                  PopupMenuItem(
                    value: 'export',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.file_download_outlined),
                      title: Text(l10n.roomMenuExport),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'clear',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.delete_sweep_outlined),
                      title: Text(l10n.roomMenuClear),
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: theme.colorScheme.outlineVariant),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.people_outline,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          l10n.roomOnlineMembers(online.length),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (online.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final p in online)
                              Container(
                                margin: const EdgeInsets.only(right: 6),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  p.name,
                                  style: theme.textTheme.labelSmall,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                child: messages.isEmpty
                    ? _EmptyRoom(text: l10n.roomEmpty)
                    : ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                        itemCount: messages.length,
                        itemBuilder: (context, index) {
                          final m = messages[messages.length - 1 - index];
                          return _RoomBubble(
                            key: ValueKey('${m.kind}:${m.id}'),
                            message: m,
                            state: state,
                          );
                        },
                      ),
              ),
              Container(
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: theme.colorScheme.outlineVariant),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        IconButton(
                          tooltip: l10n.sendFiles,
                          onPressed: _pickFiles,
                          icon: const Icon(Icons.attach_file),
                        ),
                        IconButton(
                          tooltip: l10n.sendFolder,
                          onPressed: _pickFolder,
                          icon: const Icon(Icons.folder_outlined),
                        ),
                        Expanded(
                          child: TextField(
                            controller: _input,
                            minLines: 1,
                            maxLines: 4,
                            keyboardType: TextInputType.multiline,
                            textInputAction: TextInputAction.newline,
                            decoration: InputDecoration(
                              hintText: l10n.roomInputHint,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton.filled(
                          tooltip: l10n.send,
                          onPressed: _sendText,
                          icon: const Icon(Icons.send),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _EmptyRoom extends StatelessWidget {
  final String text;
  const _EmptyRoom({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.forum_outlined,
            size: 30,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _RoomBubble extends StatelessWidget {
  final RoomMessage message;
  final AppState state;
  const _RoomBubble({super.key, required this.message, required this.state});

  String _time(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Future<void> _openFolder(BuildContext context, String path) async {
    final dir = File(path).parent.path;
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
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(dir)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final isSend = message.isSend;
    final mine = scheme.primaryContainer;
    final theirs = scheme.surfaceContainerHighest;
    final width = MediaQuery.of(context).size.width * 0.78;

    return Align(
      alignment: isSend ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        constraints: BoxConstraints(maxWidth: width),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: isSend ? mine : theirs,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(14),
            topRight: const Radius.circular(14),
            bottomLeft: Radius.circular(isSend ? 14 : 4),
            bottomRight: Radius.circular(isSend ? 4 : 14),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    isSend ? l10n.you : message.senderName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _time(message.at),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 2),
                IconButton(
                  tooltip: l10n.delete,
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(
                    minWidth: 26,
                    minHeight: 26,
                  ),
                  iconSize: 16,
                  onPressed: () => state.deleteRoomMessage(message),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (message.kind == 'text')
              _TextBody(message: message)
            else
              _FileBody(
                message: message,
                state: state,
                onOpenFolder: (path) => _openFolder(context, path),
              ),
          ],
        ),
      ),
    );
  }
}

class _TextBody extends StatelessWidget {
  final RoomMessage message;
  const _TextBody({required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isError = message.status == 'error';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SelectableText(
          message.text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: isError ? scheme.error : scheme.onSurface,
          ),
        ),
        if (message.status == 'waiting') ...[
          const SizedBox(height: 3),
          Text(
            AppLocalizations.of(context).waitingForPeer,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (isError && message.error != null && message.error!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            message.error!,
            style: theme.textTheme.labelSmall?.copyWith(color: scheme.error),
          ),
        ],
      ],
    );
  }
}

class _FileBody extends StatelessWidget {
  final RoomMessage message;
  final AppState state;
  final void Function(String path) onOpenFolder;
  const _FileBody({
    required this.message,
    required this.state,
    required this.onOpenFolder,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final isSend = message.isSend;
    final related = state.roomTransfersForMessage(message.id);
    final totalSize = message.files.fold<int>(0, (s, f) => s + f.size);

    String statusText = '';
    double? progress;
    bool showProgress = false;

    if (related.isNotEmpty) {
      final allDone = related.every((t) => t.isDone);
      final allCancelled = related.every((t) => t.status == 'cancelled');
      final anyActive = related.any((t) => t.status == 'active');
      final anyWaiting = related.any((t) => t.status == 'waiting');
      final errors = related.where((t) => t.status == 'error').toList();
      final done = related.fold<int>(0, (s, t) => s + t.doneBytes);
      final total = related.fold<int>(0, (s, t) => s + t.totalBytes);
      final speed = related.fold<int>(0, (s, t) => s + t.speed);
      if (allDone) {
        statusText = l10n.completedSize(formatBytes(totalSize));
        progress = 1;
      } else if (allCancelled) {
        statusText = l10n.cancelled;
      } else if (!anyActive && anyWaiting) {
        statusText = l10n.waitingForPeer;
        progress = total > 0 ? (done / total).clamp(0, 1).toDouble() : null;
        showProgress = progress != null;
      } else if (!anyActive && errors.isNotEmpty) {
        statusText = errors.first.error ?? l10n.transferFailed;
      } else {
        progress = total > 0 ? (done / total).clamp(0, 1).toDouble() : null;
        showProgress = progress != null;
        statusText = l10n.progressLine(
          formatBytes(done),
          formatBytes(total),
          formatSpeed(speed),
        );
      }
    } else {
      switch (message.status) {
        case 'cancelled':
          statusText = l10n.cancelled;
        case 'error':
          statusText = message.error ?? l10n.transferFailed;
        case 'waiting':
          statusText = l10n.waitingForPeer;
        case 'active':
        case 'pending':
          statusText = l10n.waitingForPeer;
        default:
          statusText = l10n.completedSize(formatBytes(totalSize));
      }
    }

    String? firstPath;
    for (final f in message.files) {
      if (f.path.isNotEmpty) {
        firstPath = f.path;
        break;
      }
    }
    final openPath = firstPath;
    final canOpen =
        !isSend &&
        (related.isEmpty || related.every((t) => t.isDone)) &&
        openPath != null;
    final canCancel = isSend && related.any((t) => t.isActive);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              message.files.length > 1
                  ? Icons.folder_outlined
                  : Icons.insert_drive_file_outlined,
              size: 22,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final f in message.files.take(3))
                    Text(
                      f.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  if (message.files.length > 3)
                    Text(
                      l10n.filesCount(message.files.length),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  const SizedBox(height: 2),
                  Text(
                    '${l10n.filesCount(message.files.length)} · ${formatBytes(totalSize)}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (canCancel)
              IconButton(
                tooltip: l10n.cancel,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  for (final t in related.where((t) => t.isActive)) {
                    state.cancel(t.id);
                  }
                },
                icon: const Icon(Icons.close, size: 18),
              )
            else if (canOpen)
              IconButton(
                tooltip: l10n.openFolder,
                visualDensity: VisualDensity.compact,
                onPressed: () => onOpenFolder(openPath),
                icon: const Icon(Icons.folder_open_outlined, size: 18),
              ),
          ],
        ),
        if (showProgress) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: progress,
            minHeight: 3,
            borderRadius: BorderRadius.circular(2),
          ),
        ],
        if (statusText.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            statusText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color:
                  (message.status == 'error' ||
                      related.any((t) => t.status == 'error'))
                  ? scheme.error
                  : scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}
