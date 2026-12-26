import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'actions.dart';
import 'brand.dart';
import 'pairing_dialog.dart';
import 'chat_room_page.dart';
import 'device_card.dart';
import 'settings_sheet.dart';
import 'text_panel.dart';
import 'transfers_panel.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _dragging = false;
  bool _dialogOpen = false;

  @override
  void initState() {
    super.initState();
    context.read<AppState>().addListener(_onState);
  }

  @override
  void dispose() {
    context.read<AppState>().removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    final incoming = context.read<AppState>().incoming;
    if (incoming != null && !_dialogOpen) {
      _dialogOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _showIncoming(incoming);
        if (!mounted) return;
        _dialogOpen = false;
        // Another request may have been queued while the dialog was open.
        _onState();
      });
    }
  }

  Future<void> _showIncoming(IncomingRequest req) async {
    final state = context.read<AppState>();
    var trustDevice = false;
    final accepted = await showDialog<bool>(
      context: context,
      // Dismissing the prompt (tap outside / Esc) counts as declining, so it
      // can never trap the UI.
      barrierDismissible: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final l10n = AppLocalizations.of(ctx);
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text(l10n.incomingTitle(req.from.name)),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.incomingSummary(
                      req.files.length,
                      formatBytes(req.totalBytes),
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: req.files.length,
                      itemBuilder: (_, i) {
                        final f = req.files[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.insert_drive_file_outlined,
                            size: 20,
                          ),
                          title: Text(
                            f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Text(formatBytes(f.size)),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 4),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: trustDevice,
                    onChanged: (v) =>
                        setDialogState(() => trustDevice = v ?? false),
                    title: Text(l10n.trustDevice),
                    subtitle: Text(l10n.trustDeviceHint),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(l10n.decline),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(l10n.accept),
              ),
            ],
          ),
        );
      },
    );
    state.respondIncoming(
      req.transferId,
      accepted ?? false,
      trustDevice: trustDevice,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            const BrandMark(size: 26),
            const SizedBox(width: 10),
            Text(
              AppLocalizations.of(context).appName,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(width: 6),
            Text(
              Localizations.localeOf(context).languageCode == 'zh'
                  ? 'Shuttle'
                  : '齐达',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: AppLocalizations.of(context).pairDevices,
            onPressed: () => showPairingDialog(context, state),
            icon: const Icon(Icons.qr_code_2),
          ),
          IconButton(
            tooltip: _chatRoomTooltip(context, state),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ChatRoomPage(state: state),
              ),
            ),
            icon: Badge(
              isLabelVisible: state.roomUnreadCount > 0,
              label: Text(
                state.roomUnreadCount > 99 ? '99+' : '${state.roomUnreadCount}',
              ),
              child: const Icon(Icons.forum_outlined),
            ),
          ),
          IconButton(
            tooltip: AppLocalizations.of(context).settingsTooltip,
            onPressed: () => showSettingsSheet(context, state),
            icon: const Icon(Icons.settings_outlined),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (detail) {
          setState(() => _dragging = false);
          final paths = detail.files
              .map((f) => f.path)
              .where((p) => p.isNotEmpty)
              .toList();
          chooseDeviceThenSend(context, state, paths);
        },
        child: Stack(
          children: [
            _buildBody(state),
            if (_dragging) _buildDropOverlay(context),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(AppState state) {
    if (!state.ready) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.fatalError != null) {
      return _FatalError(message: state.fatalError!);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _StatusCard(state: state),
              const SizedBox(height: 20),
              Expanded(
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _DevicesSection(state: state)),
                          const SizedBox(width: 20),
                          SizedBox(
                            width: 340,
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TransfersPanel(state: state),
                                  const SizedBox(height: 24),
                                  TextPanel(state: state),
                                ],
                              ),
                            ),
                          ),
                        ],
                      )
                    : SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _DevicesSection(state: state),
                            const SizedBox(height: 24),
                            TransfersPanel(state: state),
                            const SizedBox(height: 24),
                            TextPanel(state: state),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDropOverlay(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned.fill(
      child: IgnorePointer(
        child: Container(
          color: scheme.primary.withValues(alpha: 0.06),
          alignment: Alignment.center,
          child: Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: scheme.primary),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.file_download_outlined),
                  const SizedBox(width: 12),
                  Text(AppLocalizations.of(context).dropToSend),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _showAddDeviceDialog(BuildContext context, AppState state) async {
  final l10n = AppLocalizations.of(context);
  final controller = TextEditingController();
  final input = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.addDevice),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: l10n.addDevice,
                hintText: l10n.addDeviceHint,
                prefixIcon: const Icon(Icons.lan_outlined),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.addDeviceHelp,
              style: Theme.of(ctx).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(ctx).colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, controller.text),
          child: Text(l10n.add),
        ),
      ],
    ),
  );
  controller.dispose();
  if (input == null || input.trim().isEmpty) return;
  final res = state.addPeer(input.trim());
  if (!context.mounted) return;
  final ok = res['ok'] == true;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        ok
            ? l10n.addDeviceRequested(
                res['address']?.toString() ?? input.trim(),
              )
            : l10n.addDeviceInvalid,
      ),
    ),
  );
}

String _chatRoomTooltip(BuildContext context, AppState state) {
  final l10n = AppLocalizations.of(context);
  final total = l10n.roomTotalCount(state.roomMessageCount);
  final unread = state.roomUnreadCount;
  return unread > 0
      ? '${l10n.chatRoom} · $total · ${l10n.roomUnreadCount(unread)}'
      : '${l10n.chatRoom} · $total';
}

class _CountChip extends StatelessWidget {
  final String text;
  final bool highlight;
  const _CountChip({required this.text, this.highlight = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: highlight
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: highlight
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
          fontWeight: highlight ? FontWeight.w600 : null,
        ),
      ),
    );
  }
}

/// Rounded card that highlights this device and the discovery status.
class _StatusCard extends StatelessWidget {
  final AppState state;
  const _StatusCard({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final online = state.onlinePeers.length;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: scheme.primaryContainer,
              child: Icon(
                Icons.computer_outlined,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    state.deviceName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _Pill(text: AppLocalizations.of(context).thisDevice),
                      _Pill(text: platformLabel(state.platform)),
                      _Pill(text: state.room),
                    ],
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ChatRoomPage(state: state),
                      ),
                    ),
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.forum_outlined, size: 17),
                            const SizedBox(width: 6),
                            Text(AppLocalizations.of(context).chatRoom),
                          ],
                        ),
                        _CountChip(
                          text: AppLocalizations.of(context)
                              .roomTotalCount(state.roomMessageCount),
                        ),
                        if (state.roomUnreadCount > 0)
                          _CountChip(
                            text: AppLocalizations.of(context)
                                .roomUnreadCount(state.roomUnreadCount),
                            highlight: true,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _StatusPill(
              online: online,
              scanning: state.scanning,
              timedOut: state.scanTimedOut,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final int online;
  final bool scanning;
  final bool timedOut;
  const _StatusPill({
    required this.online,
    required this.scanning,
    required this.timedOut,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final searching = online == 0 && scanning;
    final label = online > 0
        ? l10n.onlineCount(online)
        : searching
        ? l10n.searchingDevices
        : l10n.noDevicesFound;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (searching)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: scheme.primary,
              ),
            )
          else if (online > 0)
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
              ),
            )
          else
            Icon(
              timedOut
                  ? Icons.wifi_tethering_off_outlined
                  : Icons.wifi_tethering_outlined,
              size: 15,
              color: scheme.onSurfaceVariant,
            ),
          const SizedBox(width: 8),
          Text(label, style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  const _Pill({required this.text});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final Widget? trailing;
  const _SectionHeader({required this.title, this.count = 0, this.trailing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Text(title, style: theme.textTheme.titleMedium),
        if (count > 0) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text('$count', style: theme.textTheme.labelSmall),
          ),
        ],
        const Spacer(),
        ?trailing,
      ],
    );
  }
}

class _DevicesSection extends StatelessWidget {
  final AppState state;
  const _DevicesSection({required this.state});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final peers = state.peers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionHeader(
          title: l10n.nearbyDevices,
          count: peers.length,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: l10n.addDevice,
                onPressed: () => _showAddDeviceDialog(context, state),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.add_link, size: 20),
              ),
              IconButton(
                tooltip: l10n.scanNow,
                onPressed: state.scanNow,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (peers.isEmpty)
          state.scanning
              ? _EmptyCard(
                  icon: Icons.wifi_tethering_outlined,
                  text: l10n.scanningLan,
                  spinner: true,
                )
              : _EmptyCard(
                  icon: Icons.wifi_tethering_off_outlined,
                  text: l10n.scanBackedOff,
                  action: TextButton.icon(
                    onPressed: state.scanNow,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(l10n.scanNow),
                  ),
                )
        else
          LayoutBuilder(
            builder: (context, c) {
              final cardWidth = c.maxWidth >= 640 ? 300.0 : c.maxWidth;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final p in peers)
                    SizedBox(
                      width: cardWidth,
                      child: DeviceCard(peer: p, state: state),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }
}

class _EmptyCard extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool spinner;
  final Widget? action;
  const _EmptyCard({
    required this.icon,
    required this.text,
    this.spinner = false,
    this.action,
  });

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
              if (spinner)
                const SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(strokeWidth: 3),
                )
              else
                Icon(icon, size: 26, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                text,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (action != null) ...[const SizedBox(height: 8), action!],
            ],
          ),
        ),
      ),
    );
  }
}

class _FatalError extends StatelessWidget {
  final String message;
  const _FatalError({required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(
              AppLocalizations.of(context).coreStartFailed,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 10),
            SelectableText(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
