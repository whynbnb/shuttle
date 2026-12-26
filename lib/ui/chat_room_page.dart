import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'common.dart';

class ChatRoomPage extends StatefulWidget {
  final AppState state;

  /// When true the page is hosted inside the responsive home shell and does
  /// not create its own [Scaffold] or app bar.
  final bool embedded;

  /// Whether the room is currently the visible destination. Used by the
  /// embedded shell to only clear unread counters while the room is on screen.
  final bool active;

  const ChatRoomPage({
    super.key,
    required this.state,
    this.embedded = false,
    this.active = true,
  });

  @override
  State<ChatRoomPage> createState() => _ChatRoomPageState();
}

class _ChatRoomPageState extends State<ChatRoomPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) {
          widget.state.setRoomVisible(widget.state.room);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant ChatRoomPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.active) {
            widget.state.setRoomVisible(widget.state.room);
          }
        });
      } else {
        widget.state.setRoomVisible(null);
      }
    }
  }

  @override
  void dispose() {
    if (widget.active) {
      widget.state.setRoomVisible(null);
    }
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    showToast(context, message);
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
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    }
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
        final l10n = AppLocalizations.of(context);
        final content = _ChatContent(
          state: state,
          input: _input,
          scroll: _scroll,
          onSendText: _sendText,
          onPickFiles: _pickFiles,
          onPickFolder: _pickFolder,
          embedded: widget.embedded,
        );
        if (widget.embedded) return content;
        final theme = Theme.of(context);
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
              _RoomMenuButton(state: state, onMessage: _toast),
              const SizedBox(width: 4),
            ],
          ),
          body: content,
        );
      },
    );
  }
}

class _ChatContent extends StatelessWidget {
  final AppState state;
  final TextEditingController input;
  final ScrollController scroll;
  final VoidCallback onSendText;
  final VoidCallback onPickFiles;
  final VoidCallback onPickFolder;
  final bool embedded;

  const _ChatContent({
    required this.state,
    required this.input,
    required this.scroll,
    required this.onSendText,
    required this.onPickFiles,
    required this.onPickFolder,
    required this.embedded,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final messages = state.roomMessages
        .where((m) => m.room == state.room)
        .toList();
    final online = state.onlineRoomPeers;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontal = width < 600
            ? 16.0
            : width < 1000
            ? 24.0
            : 28.0;

        final header = Container(
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
          ),
          padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.forum_outlined,
                          size: 20,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              embedded ? state.room : l10n.chatRoom,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.roomOnlineMembers(online.length),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (embedded)
                        _RoomMenuButton(
                          state: state,
                          onMessage: (msg) => showToast(context, msg),
                        ),
                    ],
                  ),
                  if (online.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final p in online)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: InfoPill(
                                text: p.name,
                                icon: Icons.person_outline_rounded,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );

        final composer = Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(
              top: BorderSide(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(horizontal, 10, horizontal, 10),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 980),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      PopupMenuButton<String>(
                        tooltip: l10n.sendFiles,
                        icon: const Icon(Icons.attach_file_rounded),
                        onSelected: (v) {
                          if (v == 'files') onPickFiles();
                          if (v == 'folder') onPickFolder();
                        },
                        itemBuilder: (ctx) => [
                          PopupMenuItem(
                            value: 'files',
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.upload_file_outlined),
                              title: Text(l10n.sendFiles),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'folder',
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.folder_outlined),
                              title: Text(l10n.sendFolder),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 2),
                      Expanded(
                        child: TextField(
                          controller: input,
                          minLines: 1,
                          maxLines: 4,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.newline,
                          decoration: InputDecoration(
                            hintText: l10n.roomInputHint,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: l10n.send,
                        onPressed: onSendText,
                        icon: const Icon(Icons.send_rounded, size: 19),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(44, 44),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        return Column(
          children: [
            if (embedded) header,
            Expanded(
              child: messages.isEmpty
                  ? _EmptyRoom(
                      text: l10n.roomEmpty,
                      hint: l10n.roomEmptyHint,
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 980),
                        child: ListView.builder(
                          controller: scroll,
                          reverse: true,
                          padding: EdgeInsets.fromLTRB(
                            horizontal,
                            16,
                            horizontal,
                            10,
                          ),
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
                    ),
            ),
            composer,
          ],
        );
      },
    );
  }
}

class _RoomMenuButton extends StatelessWidget {
  final AppState state;
  final void Function(String message) onMessage;
  const _RoomMenuButton({required this.state, required this.onMessage});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (value) async {
        if (value == 'export') {
          final path = state.exportRoomHistory();
          onMessage(
            path == null ? l10n.roomSendFailed : l10n.roomExported(path),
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
            onMessage(l10n.roomCleared);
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
    );
  }
}

class _EmptyRoom extends StatelessWidget {
  final String text;
  final String hint;
  const _EmptyRoom({required this.text, required this.hint});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.65),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.forum_outlined,
                size: 30,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              text,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Text(
                hint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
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
      showToast(context, dir);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final isSend = message.isSend;
    final mine = scheme.primaryContainer;
    final theirs = scheme.surfaceContainerHigh;
    final maxBubbleWidth = math.min(
      560.0,
      MediaQuery.sizeOf(context).width * 0.78,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: isSend ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBubbleWidth),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 11),
            decoration: BoxDecoration(
              color: isSend ? mine : theirs,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(isSend ? 16 : 4),
                bottomRight: Radius.circular(isSend ? 4 : 16),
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
                          color: isSend
                              ? scheme.onPrimaryContainer.withValues(
                                  alpha: 0.8,
                                )
                              : scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _time(message.at),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: isSend
                            ? scheme.onPrimaryContainer.withValues(alpha: 0.7)
                            : scheme.onSurfaceVariant,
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
                      color: isSend
                          ? scheme.onPrimaryContainer.withValues(alpha: 0.7)
                          : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                      onPressed: () => state.deleteRoomMessage(message),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: message.kind == 'text'
                      ? _TextBody(message: message, isMine: isSend)
                      : _FileBody(
                          message: message,
                          state: state,
                          isMine: isSend,
                          onOpenFolder: (path) => _openFolder(context, path),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TextBody extends StatelessWidget {
  final RoomMessage message;
  final bool isMine;
  const _TextBody({required this.message, required this.isMine});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isError = message.status == 'error';
    final bodyColor = isError
        ? scheme.error
        : isMine
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SelectableText(
          message.text,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: bodyColor,
            height: 1.35,
          ),
        ),
        if (message.status == 'waiting') ...[
          const SizedBox(height: 4),
          Text(
            AppLocalizations.of(context).waitingForPeer,
            style: theme.textTheme.labelSmall?.copyWith(
              color: isMine
                  ? scheme.onPrimaryContainer.withValues(alpha: 0.75)
                  : scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (isError && message.error != null && message.error!.isNotEmpty) ...[
          const SizedBox(height: 4),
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
  final bool isMine;
  final void Function(String path) onOpenFolder;
  const _FileBody({
    required this.message,
    required this.state,
    required this.isMine,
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
    final fg = isMine ? scheme.onPrimaryContainer : scheme.onSurface;
    final muted = isMine
        ? scheme.onPrimaryContainer.withValues(alpha: 0.75)
        : scheme.onSurfaceVariant;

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
              color: fg,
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
                      style: theme.textTheme.bodyMedium?.copyWith(color: fg),
                    ),
                  if (message.files.length > 3)
                    Text(
                      l10n.filesCount(message.files.length),
                      style: theme.textTheme.labelSmall?.copyWith(color: muted),
                    ),
                  const SizedBox(height: 2),
                  Text(
                    '${l10n.filesCount(message.files.length)} · ${formatBytes(totalSize)}',
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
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
            minHeight: 4,
            borderRadius: BorderRadius.circular(999),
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
                  : muted,
            ),
          ),
        ],
      ],
    );
  }
}
