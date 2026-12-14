import 'dart:async';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bridge/models.dart';
import '../bridge/shuttle_core.dart';

class AppState extends ChangeNotifier {
  ShuttleCore? _core;
  StreamSubscription<Map<String, dynamic>>? _sub;

  final List<PeerInfo> peers = [];
  final List<TransferInfo> transfers = [];
  final List<TextInfo> texts = [];
  final List<LogEntry> logs = [];
  final List<IncomingRequest> _incomingQueue = [];
  IncomingRequest? get incoming =>
      _incomingQueue.isEmpty ? null : _incomingQueue.first;

  String deviceId = '';
  bool running = false;
  bool ready = false;
  String? fatalError;

  String deviceName = '';
  String downloadDir = '';
  bool autoAccept = true;
  int maxConnections = 8;
  int tcpPort = 53319;
  int discoveryPort = 53318;

  String _dataDir = '';
  String _localeCode = 'system';

  String get platform => _platformId();

  /// 'system' | 'zh' | 'en'
  String get localeCode => _localeCode;

  /// null means "follow the system locale".
  Locale? get locale {
    switch (_localeCode) {
      case 'zh':
        return const Locale('zh');
      case 'en':
        return const Locale('en');
      default:
        return null;
    }
  }

  List<PeerInfo> get onlinePeers => peers.where((p) => p.online).toList();

  Future<void> boot() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final support = await getApplicationSupportDirectory();

      deviceName = prefs.getString('deviceName')?.trim().isNotEmpty == true
          ? prefs.getString('deviceName')!
          : _defaultName();
      final savedDir = prefs.getString('downloadDir')?.trim();
      downloadDir = (savedDir != null && savedDir.isNotEmpty)
          ? savedDir
          : await _defaultDownloadDir();
      try {
        await Directory(downloadDir).create(recursive: true);
      } catch (_) {
        // A stale/unwritable saved folder (e.g. from an older Android build)
        // should not break receiving: fall back to the platform default.
        final fallback = await _defaultDownloadDir();
        if (fallback != downloadDir) {
          downloadDir = fallback;
          try {
            await Directory(downloadDir).create(recursive: true);
            await prefs.setString('downloadDir', downloadDir);
          } catch (_) {}
        }
      }
      autoAccept = prefs.getBool('autoAccept') ?? true;
      maxConnections = prefs.getInt('maxConnections') ?? 8;
      _localeCode = prefs.getString('locale') ?? 'system';
      _dataDir = '${support.path}/shuttle';

      _core = ShuttleCore.load();
      _sub = _core!.events.listen(_onEvent);

      final res = _core!.start(_buildConfig());
      if (res['ok'] != true) {
        fatalError = res['error']?.toString() ?? 'failed to start core';
      } else {
        deviceId = res['deviceId']?.toString() ?? '';
        running = true;
        peers
          ..clear()
          ..addAll(_core!.getPeers());
        transfers
          ..clear()
          ..addAll(_core!.getTransfers());
      }
    } catch (e) {
      fatalError = e.toString();
    }
    ready = true;
    notifyListeners();
  }

  CoreConfig _buildConfig() => CoreConfig(
    deviceName: deviceName,
    downloadDir: downloadDir,
    tcpPort: tcpPort,
    discoveryPort: discoveryPort,
    autoAccept: autoAccept,
    maxConnections: maxConnections,
    dataDir: _dataDir,
    platform: _platformId(),
  );

  String _platformId() {
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return 'unknown';
  }

  String _defaultName() {
    try {
      final h = Platform.localHostname.trim();
      return h.isEmpty ? 'Shuttle Device' : h;
    } catch (_) {
      return 'Shuttle Device';
    }
  }

  Future<String> _defaultDownloadDir() async {
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null && downloads.path.isNotEmpty) return downloads.path;
    } catch (_) {
      // Unsupported on some mobile platforms; fall through.
    }
    try {
      if (Platform.isAndroid) {
        final ext = await getExternalStorageDirectory();
        if (ext != null) return ext.path;
      }
      final docs = await getApplicationDocumentsDirectory();
      return '${docs.path}/Downloads';
    } catch (_) {
      final home = Platform.environment['HOME'] ?? Directory.current.path;
      return '$home/Downloads';
    }
  }

  void _onEvent(Map<String, dynamic> ev) {
    switch (ev['type']) {
      case 'peers':
        peers
          ..clear()
          ..addAll(
            ((ev['peers'] as List?) ?? []).map(
              (e) => PeerInfo.fromJson(e as Map<String, dynamic>),
            ),
          );
        break;
      case 'transfer':
        final t = TransferInfo.fromJson(ev['transfer'] as Map<String, dynamic>);
        final i = transfers.indexWhere((x) => x.id == t.id);
        if (i >= 0) {
          transfers[i] = t;
        } else {
          transfers.insert(0, t);
        }
        transfers.sort((a, b) => b.startedAt.compareTo(a.startedAt));
        break;
      case 'text':
        final t = TextInfo.fromJson(ev['text'] as Map<String, dynamic>);
        final ti = texts.indexWhere((x) => x.id == t.id);
        if (ti >= 0) {
          texts[ti] = t;
        } else {
          texts.insert(0, t);
        }
        texts.sort((a, b) => b.at.compareTo(a.at));
        if (texts.length > 50) texts.removeRange(50, texts.length);
        break;
      case 'incoming':
        final req = IncomingRequest(
          transferId: ev['transfer_id'] as String? ?? '',
          from: PeerInfo.fromJson(ev['from'] as Map<String, dynamic>),
          files: ((ev['files'] as List?) ?? [])
              .map((e) => TransferFileInfo.fromJson(e as Map<String, dynamic>))
              .toList(),
          totalBytes: (ev['total_bytes'] as num?)?.toInt() ?? 0,
        );
        if (!_incomingQueue.any((r) => r.transferId == req.transferId)) {
          _incomingQueue.add(req);
        }
        break;
      case 'incoming_closed':
        final id = ev['transfer_id'] as String? ?? '';
        _incomingQueue.removeWhere((r) => r.transferId == id);
        break;
      case 'log':
        logs.insert(
          0,
          LogEntry(
            ev['level'] as String? ?? 'info',
            ev['message'] as String? ?? '',
          ),
        );
        if (logs.length > 200) logs.removeRange(200, logs.length);
        break;
    }
    notifyListeners();
  }

  void sendFiles(String targetId, List<String> paths) {
    if (paths.isEmpty) return;
    final id = _core?.send(targetId, paths);
    if (id == null) {
      logs.insert(
        0,
        LogEntry('error', 'Failed to start transfer to $targetId'),
      );
      notifyListeners();
    }
  }

  void cancel(String transferId) => _core?.cancel(transferId);

  void sendText(String targetId, String text) {
    if (text.trim().isEmpty) return;
    final id = _core?.sendText(targetId, text);
    if (id == null) {
      logs.insert(0, LogEntry('error', 'Failed to send text to $targetId'));
      notifyListeners();
    }
  }

  void clearTexts() {
    texts.clear();
    notifyListeners();
  }

  void respondIncoming(String transferId, bool accept) {
    final idx = _incomingQueue.indexWhere((r) => r.transferId == transferId);
    if (idx < 0) return;
    _incomingQueue.removeAt(idx);
    _core?.respond(transferId, accept);
    notifyListeners();
  }

  Future<void> saveSettings({
    String? name,
    String? dir,
    bool? accept,
    int? connections,
  }) async {
    if (name != null && name.trim().isNotEmpty) deviceName = name.trim();
    if (dir != null && dir.trim().isNotEmpty) downloadDir = dir.trim();
    if (accept != null) autoAccept = accept;
    if (connections != null) maxConnections = connections;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('deviceName', deviceName);
    await prefs.setString('downloadDir', downloadDir);
    await prefs.setBool('autoAccept', autoAccept);
    await prefs.setInt('maxConnections', maxConnections);

    _core?.setConfig(_buildConfig());
    notifyListeners();
  }

  Future<void> setLocale(String code) async {
    _localeCode = code;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('locale', code);
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _core?.dispose();
    _core = null;
    super.dispose();
  }
}
