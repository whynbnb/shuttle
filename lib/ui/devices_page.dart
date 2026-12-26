import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'actions.dart';
import 'common.dart';
import 'device_card.dart';
import 'staging_panel.dart';

class DevicesPage extends StatelessWidget {
  const DevicesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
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
              constraints: const BoxConstraints(maxWidth: 1240),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ThisDeviceBanner(state: state),
                  const SizedBox(height: 16),
                  StagingArea(state: state),
                  const SizedBox(height: 24),
                  _NearbySection(state: state),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ThisDeviceBanner extends StatelessWidget {
  final AppState state;
  const _ThisDeviceBanner({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final online = state.onlinePeers.length;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(
              alpha: theme.brightness == Brightness.light ? 0.72 : 0.45,
            ),
            scheme.surfaceContainerLow,
          ],
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 520;
          final identity = Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(16),
                ),
                alignment: Alignment.center,
                child: Icon(
                  platformIcon(state.platform),
                  color: scheme.onPrimary,
                  size: 27,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state.deviceName.isEmpty
                          ? l10n.thisDevice
                          : state.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        InfoPill(text: l10n.thisDevice),
                        InfoPill(text: platformLabel(state.platform)),
                        InfoPill(
                          text: state.room,
                          icon: Icons.meeting_room_outlined,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
          final status = DiscoveryStatusPill(
            online: online,
            scanning: state.scanning,
            timedOut: state.scanTimedOut,
            expand: compact,
          );
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [identity, const SizedBox(height: 14), status],
            );
          }
          return Row(
            children: [
              Expanded(child: identity),
              const SizedBox(width: 16),
              status,
            ],
          );
        },
      ),
    );
  }
}

class _NearbySection extends StatelessWidget {
  final AppState state;
  const _NearbySection({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final peers = state.peers;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: l10n.nearbyDevices,
          count: peers.length,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton.outlined(
                tooltip: l10n.addDevice,
                onPressed: () => _showAddDeviceDialog(context, state),
                icon: const Icon(Icons.add_link_rounded, size: 19),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  fixedSize: const Size(40, 40),
                  padding: EdgeInsets.zero,
                  side: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.8),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.outlined(
                tooltip: l10n.scanNow,
                onPressed: state.scanNow,
                icon: const Icon(Icons.refresh_rounded, size: 20),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  fixedSize: const Size(40, 40),
                  padding: EdgeInsets.zero,
                  side: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (peers.isEmpty)
          state.scanning
              ? EmptyState(
                  icon: Icons.wifi_tethering_outlined,
                  spinner: true,
                  title: l10n.scanningLan,
                  description: l10n.noDevicesHint,
                  minHeight: 220,
                )
              : EmptyState(
                  icon: Icons.wifi_tethering_off_outlined,
                  title: state.scanTimedOut
                      ? l10n.scanBackedOff
                      : l10n.noDevicesFound,
                  description: l10n.noDevicesHint,
                  minHeight: 220,
                  action: FilledButton.tonalIcon(
                    onPressed: state.scanNow,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(l10n.scanNow),
                  ),
                )
        else
          LayoutBuilder(
            builder: (context, c) {
              const spacing = 14.0;
              final columns = (c.maxWidth / 300).floor().clamp(1, 4);
              final cardWidth =
                  (c.maxWidth - spacing * (columns - 1)) / columns;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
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
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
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
  showToast(
    context,
    ok
        ? l10n.addDeviceRequested(res['address']?.toString() ?? input.trim())
        : l10n.addDeviceInvalid,
  );
}
