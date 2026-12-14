import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';

/// Opens an editable composer for sending text to [peer]. When [initialText]
/// is provided it is loaded into the field so the user can modify it first.
Future<void> showComposeTextDialog(
  BuildContext context,
  AppState state, {
  required PeerInfo peer,
  String? initialText,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) =>
        _ComposeTextDialog(state: state, peer: peer, initialText: initialText),
  );
}

class _ComposeTextDialog extends StatefulWidget {
  final AppState state;
  final PeerInfo peer;
  final String? initialText;
  const _ComposeTextDialog({
    required this.state,
    required this.peer,
    this.initialText,
  });

  @override
  State<_ComposeTextDialog> createState() => _ComposeTextDialogState();
}

class _ComposeTextDialogState extends State<_ComposeTextDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText ?? '',
  );

  @override
  void initState() {
    super.initState();
    final text = _controller.text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } catch (_) {
      data = null;
    }
    if (!mounted) return;
    final text = data?.text;
    if (text == null || text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).clipboardEmpty)),
      );
      return;
    }
    setState(() {
      _controller.text = text;
      _controller.selection = TextSelection.collapsed(offset: text.length);
    });
  }

  void _send() {
    final text = _controller.text;
    if (text.trim().isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (utf8.encode(text).length > kMaxTextBytes) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l10n.textTooLarge)));
      return;
    }
    Navigator.of(context).pop();
    widget.state.sendText(widget.peer.id, text);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l10n.sendingTo(widget.peer.name))));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.sendTextTitle(widget.peer.name)),
      content: SizedBox(
        width: 460,
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 5,
          maxLines: 12,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          decoration: InputDecoration(hintText: l10n.textHint),
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: _paste,
          icon: const Icon(Icons.content_paste, size: 18),
          label: Text(l10n.paste),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _send, child: Text(l10n.send)),
      ],
    );
  }
}
