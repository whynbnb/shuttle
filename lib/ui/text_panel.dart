import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'actions.dart';
import 'text_dialog.dart';

class TextPanel extends StatelessWidget {
  final AppState state;
  const TextPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final texts = state.texts.where((t) => t.room.isEmpty).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(l10n.text, style: theme.textTheme.titleMedium),
            if (texts.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${texts.length}',
                  style: theme.textTheme.labelSmall,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            TextButton.icon(
              onPressed: () => _compose(context),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(l10n.composeText),
            ),
            const SizedBox(width: 4),
            TextButton.icon(
              onPressed: () => _pasteAndSend(context),
              icon: const Icon(Icons.content_paste_go, size: 18),
              label: Text(l10n.pasteAndSend),
            ),
            const Spacer(),
            if (texts.isNotEmpty)
              IconButton(
                tooltip: l10n.clear,
                visualDensity: VisualDensity.compact,
                onPressed: state.clearTexts,
                icon: const Icon(Icons.delete_outline, size: 20),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (texts.isEmpty)
          _EmptyTexts(text: l10n.noTexts)
        else
          for (final t in texts) _TextCard(state: state, text: t),
      ],
    );
  }

  Future<void> _compose(BuildContext context) async {
    final peer = await pickOnlinePeer(context, state);
    if (peer == null || !context.mounted) return;
    await showComposeTextDialog(context, state, peer: peer);
  }

  Future<void> _pasteAndSend(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } catch (_) {
      data = null;
    }
    if (!context.mounted) return;
    final text = data?.text;
    if (text == null || text.trim().isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.clipboardEmpty)));
      return;
    }
    if (utf8.encode(text).length > kMaxTextBytes) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.textTooLarge)));
      return;
    }
    final peer = await pickOnlinePeer(context, state);
    if (peer == null) return;
    state.sendText(peer.id, text);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.sendingTo(peer.name))));
  }
}

class _EmptyTexts extends StatelessWidget {
  final String text;
  const _EmptyTexts({required this.text});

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
              Icon(
                Icons.notes_outlined,
                size: 26,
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
        ),
      ),
    );
  }
}

class _TextCard extends StatelessWidget {
  final AppState state;
  final TextInfo text;
  const _TextCard({required this.state, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);

    final time = _formatTime(text.at);
    final who = text.isSend
        ? l10n.sentTo(text.peerName)
        : l10n.receivedFrom(text.peerName);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                text.isError
                    ? Icons.error_outline
                    : text.isSend
                    ? Icons.arrow_upward
                    : Icons.arrow_downward,
                size: 18,
                color: text.isError ? scheme.error : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          who,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                      Text(
                        time,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    text.text,
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: text.isError ? scheme.error : scheme.onSurface,
                    ),
                  ),
                  if (text.isError && text.error != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      text.error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: l10n.edit,
              visualDensity: VisualDensity.compact,
              onPressed: () => _edit(context),
              icon: const Icon(Icons.edit_outlined, size: 18),
            ),
            IconButton(
              tooltip: l10n.copy,
              visualDensity: VisualDensity.compact,
              onPressed: () => _copy(context),
              icon: const Icon(Icons.copy, size: 18),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context) async {
    PeerInfo? peer;
    for (final p in state.peers) {
      if (p.id == text.peerId && p.online) {
        peer = p;
        break;
      }
    }
    peer ??= await pickOnlinePeer(context, state);
    if (peer == null || !context.mounted) return;
    await showComposeTextDialog(
      context,
      state,
      peer: peer,
      initialText: text.text,
    );
  }

  Future<void> _copy(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: text.text));
    } catch (_) {
      return;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.copied)));
  }

  String _formatTime(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
}
