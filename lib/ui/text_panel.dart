import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'actions.dart';
import 'common.dart';
import 'text_dialog.dart';

class TextPanel extends StatelessWidget {
  final AppState state;
  const TextPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final texts = state.texts.where((t) => t.room.isEmpty).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: l10n.text,
          count: texts.length,
          trailing: texts.isEmpty
              ? null
              : IconButton(
                  tooltip: l10n.clear,
                  visualDensity: VisualDensity.compact,
                  onPressed: state.clearTexts,
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => _compose(context),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(l10n.composeText),
            ),
            OutlinedButton.icon(
              onPressed: () => _pasteAndSend(context),
              icon: const Icon(Icons.content_paste_go_rounded, size: 18),
              label: Text(l10n.pasteAndSend),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (texts.isEmpty)
          EmptyState(
            icon: Icons.notes_outlined,
            title: l10n.noTexts,
            description: l10n.noTextsHint,
            minHeight: 220,
          )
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
    final wide = MediaQuery.sizeOf(context).width >= 720;
    SnackBar bar(String message) => SnackBar(
      width: wide ? 460 : null,
      content: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
    );
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } catch (_) {
      data = null;
    }
    if (!context.mounted) return;
    final text = data?.text;
    if (text == null || text.trim().isEmpty) {
      messenger.showSnackBar(bar(l10n.clipboardEmpty));
      return;
    }
    if (utf8.encode(text).length > kMaxTextBytes) {
      messenger.showSnackBar(bar(l10n.textTooLarge));
      return;
    }
    final peer = await pickOnlinePeer(context, state);
    if (peer == null) return;
    state.sendText(peer.id, text);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(bar(l10n.sendingTo(peer.name)));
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
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: text.isError
                        ? scheme.errorContainer.withValues(alpha: 0.55)
                        : scheme.primaryContainer.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    text.isError
                        ? Icons.error_outline_rounded
                        : text.isSend
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                    size: 18,
                    color: text.isError
                        ? scheme.error
                        : scheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        who,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (time.isNotEmpty)
                        Text(
                          time,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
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
                  icon: const Icon(Icons.copy_rounded, size: 17),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 46, right: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    text.text,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: text.isError ? scheme.error : scheme.onSurface,
                      height: 1.35,
                    ),
                  ),
                  if (text.isError && text.error != null) ...[
                    const SizedBox(height: 4),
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
    showToast(context, l10n.copied);
  }

  String _formatTime(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
}
