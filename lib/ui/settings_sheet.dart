import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bridge/models.dart';
import '../l10n/app_localizations.dart';
import '../state/app_state.dart';
import 'about_dialog.dart';

Future<void> showSettingsSheet(BuildContext context, AppState state) {
  final wide = MediaQuery.sizeOf(context).width >= 720;
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(32),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 720,
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
          ),
          child: _SettingsForm(state: state, isDialog: true),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    enableDrag: true,
    isDismissible: true,
    constraints: BoxConstraints(
      maxWidth: 640,
      maxHeight: MediaQuery.sizeOf(context).height * 0.9,
    ),
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: SafeArea(
        top: false,
        child: _SettingsForm(state: state, isDialog: false),
      ),
    ),
  );
}

class _SettingsForm extends StatefulWidget {
  final AppState state;
  final bool isDialog;
  const _SettingsForm({required this.state, required this.isDialog});

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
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
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _room.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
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
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 10, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settings,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${l10n.thisDevice} · ${widget.state.deviceId.split('-').first.toUpperCase()}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
        const Divider(),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
                    child: Text(
                      _dir,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                _SectionLabel(
                  icon: Icons.explore_outlined,
                  label: l10n.scanMode,
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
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
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                _SectionLabel(
                  icon: Icons.translate_rounded,
                  label: l10n.language,
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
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
                const SizedBox(height: 22),
                _SectionLabel(
                  icon: Icons.swap_horiz_rounded,
                  label: l10n.transfers,
                ),
                const SizedBox(height: 4),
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
                const SizedBox(height: 18),
                _SectionLabel(
                  icon: Icons.hub_outlined,
                  label: l10n.parallelConnections,
                  trailing: Text(
                    _connections.round().toString(),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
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
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                _SectionLabel(
                  icon: Icons.verified_user_outlined,
                  label: l10n.trustedDevices,
                ),
                const SizedBox(height: 8),
                if (widget.state.trustedDevices.isEmpty)
                  Text(
                    l10n.noTrustedDevices,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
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
                            entry.value.trim().isEmpty
                                ? entry.key
                                : entry.value,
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
                const SizedBox(height: 22),
                _SectionLabel(
                  icon: Icons.info_outline_rounded,
                  label: l10n.about,
                ),
                const SizedBox(height: 8),
                Material(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: Image.asset(
                        'assets/app_icon_source.png',
                        width: 34,
                        height: 34,
                        fit: BoxFit.cover,
                      ),
                    ),
                    title: Text(l10n.aboutTitle),
                    subtitle: Text(l10n.aboutSubtitle),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => showShuttleAboutDialog(context),
                  ),
                ),
              ],
            ),
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 14),
          child: widget.isDialog
              ? Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(l10n.save),
                  ),
                )
              : SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(l10n.save),
                  ),
                ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final IconData icon;
  final String label;
  final Widget? trailing;
  const _SectionLabel({
    required this.icon,
    required this.label,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 17, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            label,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}
