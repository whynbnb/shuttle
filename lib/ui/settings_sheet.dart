import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../state/app_state.dart';

Future<void> showSettingsSheet(BuildContext context, AppState state) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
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
  late final TextEditingController _name = TextEditingController(text: widget.state.deviceName);
  late String _dir = widget.state.downloadDir;
  late bool _autoAccept = widget.state.autoAccept;
  late double _connections = widget.state.maxConnections.toDouble();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('设置', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            '本机 · ${widget.state.deviceId.split('-').first.toUpperCase()}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: '设备名称',
              prefixIcon: Icon(Icons.badge_outlined),
            ),
          ),
          const SizedBox(height: 14),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () async {
              final d = await FilePicker.getDirectoryPath();
              if (d != null && d.isNotEmpty) setState(() => _dir = d);
            },
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: '下载目录',
                prefixIcon: Icon(Icons.download_outlined),
                suffixIcon: Icon(Icons.folder_open_rounded),
              ),
              child: Text(_dir, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _autoAccept,
            onChanged: (v) => setState(() => _autoAccept = v),
            title: const Text('自动接收文件'),
            subtitle: const Text('跳过接收确认'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Icon(Icons.hub_outlined, size: 20),
              const SizedBox(width: 12),
              const Text('并行连接数'),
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
            '连接数越大越能跑满高速网络，默认 8。',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () async {
                await widget.state.saveSettings(
                  name: _name.text,
                  dir: _dir,
                  accept: _autoAccept,
                  connections: _connections.round(),
                );
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('保存'),
            ),
          ),
        ],
      ),
    );
  }
}
