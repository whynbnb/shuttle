import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';

Future<void> showSettingsSheet(BuildContext context, AppState state) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    enableDrag: true,
    isDismissible: true,
    // Cap the height so the scrim above stays tappable and the sheet never
    // covers the whole window (which made it hard to close).
    constraints: BoxConstraints(
      maxWidth: 560,
      maxHeight: MediaQuery.of(context).size.height * 0.85,
    ),
    builder: (_) => _SettingsSheet(state: state),
  );
}

class _SettingsSheet extends StatefulWidget {
  final AppState state;
  const _SettingsSheet({required this.state});

  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<_SettingsSheet> {
  late final TextEditingController _name = TextEditingController(
    text: widget.state.deviceName,
  );
  late final TextEditingController _room = TextEditingController(
    text: widget.state.room,
  );
  late String _dir = widget.state.downloadDir;
  late bool _autoAccept = widget.state.autoAccept;
  late double _connections = widget.state.maxConnections.toDouble();
  late String _scanMode = normalizeScanMode(
    widget.state.scanMode,
    platform: widget.state.platform,
  );
  late bool _organizeBySender = widget.state.organizeBySender;
  late int _maxReceiveBytes = widget.state.maxReceiveBytes;

  @override
  void dispose() {
    _name.dispose();
    _room.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(l10n.settings, style: theme.textTheme.titleLarge),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Text(
              '${l10n.thisDevice} · ${widget.state.deviceId.split('-').first.toUpperCase()}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _name,
              decoration: InputDecoration(
                labelText: l10n.deviceName,
                prefixIcon: const Icon(Icons.badge_outlined),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _room,
              decoration: InputDecoration(
                labelText: l10n.roomName,
                helperText: l10n.roomNameHint,
                helperMaxLines: 2,
                prefixIcon: const Icon(Icons.meeting_room_outlined),
              ),
            ),
            const SizedBox(height: 14),
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () async {
                final String? d;
                try {
                  d = await FilePicker.getDirectoryPath();
                } catch (_) {
                  return;
                }
                if (!mounted) return;
                if (d != null && d.isNotEmpty) {
                  final dir = d;
                  setState(() => _dir = dir);
                }
              },
              child: InputDecorator(
                decoration: InputDecoration(
                  labelText: l10n.downloadFolder,
                  prefixIcon: const Icon(Icons.download_outlined),
                  suffixIcon: const Icon(Icons.folder_open_rounded),
                ),
                child: Text(_dir, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(height: 20),
            Text(l10n.language, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 'system',
                      label: Text(l10n.languageSystem),
                    ),
                    ButtonSegment(
                      value: 'zh',
                      label: Text(l10n.languageChinese),
                    ),
                    ButtonSegment(
                      value: 'en',
                      label: Text(l10n.languageEnglish),
                    ),
                  ],
                  selected: {widget.state.localeCode},
                  onSelectionChanged: (s) {
                    widget.state.setLocale(s.first);
                    setState(() {});
                  },
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n.scanMode, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 'always',
                      label: Text(l10n.scanModeAlways),
                    ),
                    ButtonSegment(
                      value: 'fast',
                      label: Text(l10n.scanModeFast),
                    ),
                    ButtonSegment(
                      value: 'medium',
                      label: Text(l10n.scanModeMedium),
                    ),
                    ButtonSegment(
                      value: 'slow',
                      label: Text(l10n.scanModeSlow),
                    ),
                  ],
                  selected: {_scanMode},
                  onSelectionChanged: (s) {
                    setState(
                      () => _scanMode = normalizeScanMode(
                        s.first,
                        platform: widget.state.platform,
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _scanMode == 'always'
                  ? l10n.scanModeAlwaysDesc
                  : _scanMode == 'fast'
                  ? l10n.scanModeFastDesc
                  : _scanMode == 'slow'
                  ? l10n.scanModeSlowDesc
                  : l10n.scanModeMediumDesc,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _autoAccept,
              onChanged: (v) => setState(() => _autoAccept = v),
              title: Text(l10n.autoAccept),
              subtitle: Text(l10n.autoAcceptSubtitle),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _organizeBySender,
              onChanged: (v) => setState(() => _organizeBySender = v),
              title: Text(l10n.organizeBySender),
              subtitle: Text(l10n.organizeBySenderSubtitle),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              initialValue:
                  const [
                    0,
                    100 * 1024 * 1024,
                    1024 * 1024 * 1024,
                    10 * 1024 * 1024 * 1024,
                  ].contains(_maxReceiveBytes)
                  ? _maxReceiveBytes
                  : 0,
              decoration: InputDecoration(
                labelText: l10n.receiveSizeLimit,
                prefixIcon: const Icon(Icons.sd_storage_outlined),
              ),
              items: [
                DropdownMenuItem(
                  value: 0,
                  child: Text(l10n.receiveSizeUnlimited),
                ),
                for (final mb in [100, 1024, 10240])
                  DropdownMenuItem(
                    value: mb * 1024 * 1024,
                    child: Text(
                      l10n.receiveSizeMb(formatBytes(mb * 1024 * 1024)),
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => _maxReceiveBytes = v ?? 0),
            ),
            const SizedBox(height: 12),
            Text(l10n.trustedDevices, style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            if (widget.state.trustedDevices.isEmpty)
              Text(
                l10n.noTrustedDevices,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final entry in widget.state.trustedDevices.entries)
                    InputChip(
                      avatar: const Icon(
                        Icons.verified_user_outlined,
                        size: 16,
                      ),
                      label: Text(
                        entry.value.trim().isEmpty ? entry.key : entry.value,
                      ),
                      onDeleted: () async {
                        await widget.state.setTrustedDevice(
                          entry.key,
                          entry.value,
                          false,
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                ],
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Icon(Icons.hub_outlined, size: 20),
                const SizedBox(width: 12),
                Text(l10n.parallelConnections),
                const Spacer(),
                Text(
                  _connections.round().toString(),
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
            Slider(
              value: _connections,
              min: 1,
              max: 16,
              divisions: 15,
              label: _connections.round().toString(),
              onChanged: (v) => setState(() => _connections = v),
            ),
            Text(
              l10n.parallelConnectionsHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () async {
                  await widget.state.saveSettings(
                    name: _name.text,
                    dir: _dir,
                    room: _room.text,
                    accept: _autoAccept,
                    connections: _connections.round(),
                    scanMode: _scanMode,
                    organizeBySender: _organizeBySender,
                    maxReceiveBytes: _maxReceiveBytes,
                  );
                  if (context.mounted) Navigator.pop(context);
                },
                child: Text(l10n.save),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
