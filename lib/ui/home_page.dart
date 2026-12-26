import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import '../state/localsend_controller.dart';
import 'about_dialog.dart';
import 'brand.dart';
import 'chat_room_page.dart';
import 'common.dart';
import 'devices_page.dart';
import 'localsend_page.dart';
import 'pairing_dialog.dart';
import 'settings_sheet.dart';
import 'text_panel.dart';
import 'transfers_panel.dart';

const _androidDropChannel = MethodChannel('dev.shuttle.shuttle/drop');

enum AppDestination { devices, transfers, text, chat }

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _dragging = false;
  bool _dialogOpen = false;
  AppDestination _tab = AppDestination.devices;
  late AppState _appState;

  @override
  void initState() {
    super.initState();
    _appState = context.read<AppState>();
    _appState.addListener(_onState);
    if (Platform.isAndroid) {
      _androidDropChannel.setMethodCallHandler(_onAndroidDrop);
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid) {
      _androidDropChannel.setMethodCallHandler(null);
    }
    _appState.removeListener(_onState);
    super.dispose();
  }

  Future<dynamic> _onAndroidDrop(MethodCall call) async {
    switch (call.method) {
      case 'entered':
        if (mounted && !_dragging) setState(() => _dragging = true);
      case 'exited':
        if (mounted && _dragging) setState(() => _dragging = false);
      case 'dropped':
        if (mounted) setState(() => _dragging = false);
        final raw = call.arguments;
        final list = raw is Map ? raw['paths'] : raw;
        final paths = <String>[];
        if (list is List) {
          for (final entry in list) {
            if (entry is String && entry.isNotEmpty) paths.add(entry);
          }
        }
        await _handleDroppedPaths(paths);
    }
    return null;
  }

  Future<void> _handleDroppedPaths(List<String> paths) async {
    if (paths.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final added = await _appState.stagePaths(paths);
    if (!mounted) return;
    if (added > 0) {
      if (_tab != AppDestination.devices) {
        setState(() => _tab = AppDestination.devices);
      }
      showToast(context, l10n.stagedAdded(added));
    } else {
      showToast(context, l10n.stagedNothingAdded);
    }
  }

  void _onState() {
    final incoming = _appState.incoming;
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

  void _select(AppDestination tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
  }

  Future<void> _openLocalSendCompat() async {
    final state = context.read<AppState>();
    final platform = state.platform;
    final mobile = platform == 'android' || platform == 'ios';
    final config = LocalSendConfig(
      alias: state.deviceName.trim(),
      dataDir: state.dataDir,
      downloadDir: state.downloadDir,
      platform: platform,
      deviceType: mobile ? 'mobile' : 'desktop',
      deviceModel: platformLabel(platform),
    );
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LocalSendCompatPage(config: config),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < 720;
        final extended = width >= 980;

        return Scaffold(
          appBar: compact ? _buildCompactAppBar(context, state) : null,
          bottomNavigationBar: compact ? _buildBottomNav(context, state) : null,
          body: _buildDropTarget(
            context,
            state,
            compact
                ? _buildPages(state)
                : SafeArea(
                    bottom: false,
                    child: Row(
                      children: [
                        _Sidebar(
                          state: state,
                          selected: _tab,
                          extended: extended,
                          onSelect: _select,
                          onPair: () => showPairingDialog(context, state),
                          onSettings: () => showSettingsSheet(context, state),
                          onAbout: () => showShuttleAboutDialog(context),
                          onLocalSend: _openLocalSendCompat,
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: _buildPages(state)),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _buildCompactAppBar(
    BuildContext context,
    AppState state,
  ) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return AppBar(
      titleSpacing: 16,
      title: Row(
        children: [
          const BrandMark(size: 30),
          const SizedBox(width: 10),
          Text(
            l10n.appName,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              zh ? 'Shuttle' : '齐达',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
      actions: [
        IconButton(
          tooltip: l10n.localsendOpen,
          onPressed: _openLocalSendCompat,
          icon: const Icon(Icons.sync_alt_rounded),
        ),
        IconButton(
          tooltip: l10n.pairDevices,
          onPressed: () => showPairingDialog(context, state),
          icon: const Icon(Icons.qr_code_2),
        ),
        IconButton(
          tooltip: l10n.settingsTooltip,
          onPressed: () => showSettingsSheet(context, state),
          icon: const Icon(Icons.settings_outlined),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildBottomNav(BuildContext context, AppState state) {
    final l10n = AppLocalizations.of(context);
    final unread = state.roomUnreadCount;
    return NavigationBar(
      selectedIndex: _tab.index,
      onDestinationSelected: (i) => _select(AppDestination.values[i]),
      destinations: [
        NavigationDestination(
          icon: const Icon(Icons.devices_outlined),
          selectedIcon: const Icon(Icons.devices_rounded),
          label: l10n.devicesTab,
        ),
        NavigationDestination(
          icon: const Icon(Icons.swap_vert_rounded),
          selectedIcon: const Icon(Icons.swap_vert_rounded),
          label: l10n.transfers,
        ),
        NavigationDestination(
          icon: const Icon(Icons.notes_outlined),
          selectedIcon: const Icon(Icons.notes_rounded),
          label: l10n.text,
        ),
        NavigationDestination(
          icon: _withUnreadBadge(const Icon(Icons.forum_outlined), unread),
          selectedIcon: _withUnreadBadge(
            const Icon(Icons.forum_rounded),
            unread,
          ),
          label: l10n.chatRoom,
        ),
      ],
    );
  }

  Widget _buildPages(AppState state) {
    return IndexedStack(
      index: _tab.index,
      children: [
        const DevicesPage(),
        _ScrollPanelPage(child: TransfersPanel(state: state)),
        _ScrollPanelPage(child: TextPanel(state: state)),
        ChatRoomPage(
          state: state,
          embedded: true,
          active: _tab == AppDestination.chat,
        ),
      ],
    );
  }

  Widget _buildDropTarget(BuildContext context, AppState state, Widget child) {
    // Android drops are handled natively so content:// URIs can be copied
    // while the temporary drag permission is still valid.
    return DropTarget(
      enable: !Platform.isAndroid,
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (detail) {
        setState(() => _dragging = false);
        final paths = detail.files
            .map((f) => f.path)
            .where((p) => p.isNotEmpty)
            .toList();
        _handleDroppedPaths(paths);
      },
      child: Stack(
        children: [
          Positioned.fill(child: child),
          if (_dragging) Positioned.fill(child: _buildDropOverlay(context)),
        ],
      ),
    );
  }

  Widget _buildDropOverlay(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    return IgnorePointer(
      child: Container(
        color: scheme.primary.withValues(alpha: 0.08),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Card(
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: scheme.primary, width: 1.4),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.file_download_outlined,
                      color: scheme.onPrimaryContainer,
                      size: 28,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    l10n.dropToStage,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.dropToStageHint,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ScrollPanelPage extends StatelessWidget {
  final Widget child;
  const _ScrollPanelPage({required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontal = width < 600
            ? 16.0
            : width < 1000
            ? 24.0
            : 28.0;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(horizontal, horizontal, horizontal, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

class _Sidebar extends StatelessWidget {
  final AppState state;
  final AppDestination selected;
  final bool extended;
  final ValueChanged<AppDestination> onSelect;
  final VoidCallback onPair;
  final VoidCallback onSettings;
  final VoidCallback onAbout;
  final VoidCallback onLocalSend;

  const _Sidebar({
    required this.state,
    required this.selected,
    required this.extended,
    required this.onSelect,
    required this.onPair,
    required this.onSettings,
    required this.onAbout,
    required this.onLocalSend,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final unread = state.roomUnreadCount;

    return LayoutBuilder(
      builder: (context, constraints) {
        final showStatusCard = constraints.maxHeight >= 640;
        return Container(
          width: extended ? 236 : 84,
          color: scheme.surface,
          child: Column(
            crossAxisAlignment: extended
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.center,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  extended ? 18 : 12,
                  20,
                  extended ? 18 : 12,
                  18,
                ),
                child: extended
                    ? Row(
                        children: [
                          const BrandMark(size: 32),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l10n.appName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  zh ? 'Shuttle' : '齐达',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : const Center(child: BrandMark(size: 34)),
              ),
              const SizedBox(height: 4),
              _SidebarItem(
                icon: Icons.devices_outlined,
                selectedIcon: Icons.devices_rounded,
                label: l10n.devicesTab,
                selected: selected == AppDestination.devices,
                extended: extended,
                onTap: () => onSelect(AppDestination.devices),
              ),
              _SidebarItem(
                icon: Icons.swap_vert_rounded,
                selectedIcon: Icons.swap_vert_rounded,
                label: l10n.transfers,
                selected: selected == AppDestination.transfers,
                extended: extended,
                onTap: () => onSelect(AppDestination.transfers),
              ),
              _SidebarItem(
                icon: Icons.notes_outlined,
                selectedIcon: Icons.notes_rounded,
                label: l10n.text,
                selected: selected == AppDestination.text,
                extended: extended,
                onTap: () => onSelect(AppDestination.text),
              ),
              _SidebarItem(
                icon: Icons.forum_outlined,
                selectedIcon: Icons.forum_rounded,
                label: l10n.chatRoom,
                selected: selected == AppDestination.chat,
                extended: extended,
                badgeCount: unread,
                onTap: () => onSelect(AppDestination.chat),
              ),
              const Spacer(),
              if (extended)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showStatusCard) ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.55,
                              ),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.meeting_room_outlined,
                                    size: 15,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      state.room,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              DiscoveryStatusPill(
                                online: state.onlinePeers.length,
                                scanning: state.scanning,
                                timedOut: state.scanTimedOut,
                                expand: true,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      FilledButton.tonalIcon(
                        onPressed: onPair,
                        icon: const Icon(Icons.qr_code_2, size: 18),
                        label: Text(l10n.pairDevices),
                      ),
                      const SizedBox(height: 6),
                      TextButton.icon(
                        onPressed: onLocalSend,
                        icon: const Icon(Icons.sync_alt_rounded, size: 18),
                        label: Text(l10n.localsendOpen),
                      ),
                      TextButton.icon(
                        onPressed: onSettings,
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: Text(l10n.settings),
                      ),
                      TextButton.icon(
                        onPressed: onAbout,
                        icon: const Icon(Icons.info_outline_rounded, size: 18),
                        label: Text(l10n.about),
                      ),
                    ],
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    children: [
                      IconButton(
                        tooltip: l10n.localsendOpen,
                        onPressed: onLocalSend,
                        icon: const Icon(Icons.sync_alt_rounded),
                      ),
                      IconButton(
                        tooltip: l10n.pairDevices,
                        onPressed: onPair,
                        icon: const Icon(Icons.qr_code_2),
                      ),
                      IconButton(
                        tooltip: l10n.settingsTooltip,
                        onPressed: onSettings,
                        icon: const Icon(Icons.settings_outlined),
                      ),
                      IconButton(
                        tooltip: l10n.about,
                        onPressed: onAbout,
                        icon: const Icon(Icons.info_outline_rounded),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SidebarItem extends StatelessWidget {
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final bool extended;
  final int badgeCount;
  final VoidCallback onTap;
  const _SidebarItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.extended,
    this.badgeCount = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    final iconWidget = _withUnreadBadge(
      Icon(selected ? selectedIcon : icon, size: 21, color: fg),
      badgeCount,
    );
    final item = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: extended ? 10 : 14,
        vertical: 2,
      ),
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 44,
            child: extended
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        iconWidget,
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: selected
                                  ? scheme.onPrimaryContainer
                                  : scheme.onSurface,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : Center(child: iconWidget),
          ),
        ),
      ),
    );
    if (extended) return item;
    return Tooltip(message: label, child: item);
  }
}

Widget _withUnreadBadge(Widget icon, int count) {
  if (count <= 0) return icon;
  return Badge(label: Text(count > 99 ? '99+' : '$count'), child: icon);
}
