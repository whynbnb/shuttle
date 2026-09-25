import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../bridge/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'actions.dart';
import 'brand.dart';
import 'device_card.dart';
import 'settings_sheet.dart';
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
    final state = context.read<AppState>();
    state.addListener(_onState);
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
        _dialogOpen = false;
      });
    }
  }

  Future<void> _showIncoming(IncomingRequest req) async {
    final state = context.read<AppState>();
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.download_rounded, color: ShuttleColors.accent),
              const SizedBox(width: 10),
              Expanded(child: Text('Incoming from ${req.from.name}')),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${req.files.length} file(s) · ${formatBytes(req.totalBytes)}',
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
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
                        leading: const Icon(Icons.insert_drive_file_outlined, size: 20),
                        title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: Text(formatBytes(f.size)),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Decline'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Accept'),
            ),
          ],
        );
      },
    );
    state.respondIncoming(accepted ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      body: DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (detail) {
          setState(() => _dragging = false);
          final paths = detail.files.map((f) => f.path).where((p) => p.isNotEmpty).toList();
          chooseDeviceThenSend(context, state, paths);
        },
        child: Stack(
          children: [
            _buildBody(state),
            if (_dragging) _buildDropOverlay(),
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
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 980;
          return Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Header(state: state),
                const SizedBox(height: 22),
                Expanded(
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: _DevicesSection(state: state)),
                            const SizedBox(width: 22),
                            SizedBox(
                              width: 360,
                              child: SingleChildScrollView(
                                child: TransfersPanel(state: state),
                              ),
                            ),
                          ],
                        )
                      : SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _DevicesSection(state: state),
                              const SizedBox(height: 26),
                              TransfersPanel(state: state),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildDropOverlay() {
    return Positioned.fill(
      child: IgnorePointer(
        child: Container(
          color: ShuttleColors.seed.withValues(alpha: 0.12),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 26),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: ShuttleColors.seed, width: 2),
              ),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.move_to_inbox_rounded, size: 44, color: ShuttleColors.seed),
                  SizedBox(height: 12),
                  Text('Drop files to send', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  final AppState state;
  const _Header({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final online = state.onlinePeers.length;
    return Row(
      children: [
        const BrandMark(size: 44),
        const SizedBox(width: 14),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const BrandTitle(),
            const SizedBox(height: 2),
            Text(
              '${state.deviceName} · ${online == 0 ? "searching…" : "$online online"}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        const Spacer(),
        if (state.fatalError == null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: ShuttleColors.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(30),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _PulseDot(),
                const SizedBox(width: 8),
                Text(
                  'LAN active',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: ShuttleColors.accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: 'Settings',
          onPressed: () => showSettingsSheet(context, state),
          icon: const Icon(Icons.settings_outlined),
        ),
      ],
    );
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot();

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
      child: Container(
        width: 8,
        height: 8,
        decoration: const BoxDecoration(color: ShuttleColors.accent, shape: BoxShape.circle),
      ),
    );
  }
}

class _DevicesSection extends StatelessWidget {
  final AppState state;
  const _DevicesSection({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final peers = state.peers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.wifi_tethering_rounded, size: 20, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Text(
              'Nearby devices',
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 8),
            if (peers.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('${peers.length}', style: theme.textTheme.labelSmall),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (peers.isEmpty)
          _EmptyDevices()
        else
          LayoutBuilder(
            builder: (context, c) {
              final cardWidth = c.maxWidth >= 640 ? 300.0 : c.maxWidth;
              return Wrap(
                spacing: 14,
                runSpacing: 14,
                children: [
                  for (final p in peers)
                    SizedBox(width: cardWidth, child: DeviceCard(peer: p, state: state)),
                ],
              );
            },
          ),
      ],
    );
  }
}

class _EmptyDevices extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 46, horizontal: 24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.4)),
      ),
      child: Column(
        children: [
          SizedBox(
            width: 54,
            height: 54,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: ShuttleColors.seed.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Scanning the local network',
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            'Announcing over multicast, broadcast and known peers on every interface.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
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
            const Icon(Icons.error_outline_rounded, size: 52, color: ShuttleColors.danger),
            const SizedBox(height: 16),
            Text('Shuttle core failed to start',
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            SelectableText(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
