import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bridge/models.dart';
import '../bridge/shuttle_core.dart';

const _deviceChannel = MethodChannel('dev.shuttle.shuttle/device');
const _backgroundChannel = MethodChannel('dev.shuttle.shuttle/background');
const _dropChannel = MethodChannel('dev.shuttle.shuttle/drop');

/// A file or folder waiting in the staging area before the user chooses a
/// recipient.
class StagedItem {
  final String path;
  final String name;
  final int size;
  final bool isDirectory;

  const StagedItem({
    required this.path,
    required this.name,
    required this.size,
    required this.isDirectory,
  });
}

/// Returns false for blank or loopback placeholder hostnames. `gethostname`
/// on Android commonly returns "localhost", which is useless as a peer name.
bool isUsableDeviceName(String? name) {
  final value = (name ?? '').trim();
  if (value.isEmpty) return false;
  final lower = value.toLowerCase();
  return lower != 'localhost' &&
      lower != 'localhost.localdomain' &&
      lower != '127.0.0.1' &&
      lower != '::1';
}

/// 'always' | 'fast' | 'medium' | 'slow'. Unknown values fall back to the
/// platform default: desktop -> fast, mobile/other -> medium.
String normalizeScanMode(String? mode, {String? platform}) {
  switch ((mode ?? '').trim().toLowerCase()) {
    case 'always':
      return 'always';
    case 'fast':
      return 'fast';
    case 'medium':
      return 'medium';
    case 'slow':
      return 'slow';
    default:
      return defaultScanModeForPlatform(platform ?? '');
  }
}

String defaultScanModeForPlatform(String platform) {
  switch (platform.trim().toLowerCase()) {
    case 'macos':
    case 'windows':
    case 'linux':
      return 'fast';
    default:
      return 'medium';
  }
}

class AppState extends ChangeNotifier {
  ShuttleCore? _core;
  StreamSubscription<Map<String, dynamic>>? _sub;

  final List<PeerInfo> peers = [];
  final List<TransferInfo> transfers = [];
  final List<TextInfo> texts = [];
  final List<RoomMessage> roomMessages = [];
  final List<LogEntry> logs = [];
  final List<StagedItem> stagedItems = [];
  final List<IncomingRequest> _incomingQueue = [];
  IncomingRequest? get incoming =>
      _incomingQueue.isEmpty ? null : _incomingQueue.first;
  Timer? _roomPersistTimer;
  Timer? _transferPersistTimer;
  final Map<String, List<String>> _transferSources = {};
  final Set<String> _pausedTransfers = {};

  /// Trusted peer device IDs mapped to their last known display name.
  final Map<String, String> trustedDevices = {};
  final Set<String> _unreadRoomKeys = {};
  final Set<String> _deletedRoomKeys = {};
  String? _visibleRoom;
  bool _backgroundTransferActive = false;

  String deviceId = '';
  bool running = false;
  bool ready = false;
  String? fatalError;
  bool scanning = true;
  bool scanTimedOut = false;

  String deviceName = '';
  String downloadDir = '';
  String room = 'shuttle';
  bool autoAccept = true;
  int maxConnections = 8;
  String scanMode = 'medium';
  int tcpPort = 53319;
  int discoveryPort = 53318;
  bool organizeBySender = false;
  int maxReceiveBytes = 0;

  String _dataDir = '';
  String _localeCode = 'system';

  String get platform => _platformId();

  String get dataDir => _dataDir;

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

  int get stagedTotalBytes =>
      stagedItems.fold<int>(0, (sum, item) => sum + item.size);
  List<String> get stagedPaths => stagedItems.map((item) => item.path).toList();

  /// Adds existing local paths to the staging area, skipping duplicates and
  /// missing files. Returns how many items were newly staged.
  Future<int> stagePaths(Iterable<String> rawPaths) async {
    final known = stagedItems.map((item) => item.path).toSet();
    final added = <StagedItem>[];
    for (final path in rawPaths) {
      if (path.isEmpty || known.contains(path)) continue;
      final item = await _inspectStagedPath(path);
      if (item == null) continue;
      known.add(path);
      added.add(item);
    }
    if (added.isEmpty) return 0;
    final existing = stagedItems.map((item) => item.path).toSet();
    added.removeWhere((item) => existing.contains(item.path));
    if (added.isEmpty) return 0;
    stagedItems.addAll(added);
    notifyListeners();
    return added.length;
  }

  Future<StagedItem?> _inspectStagedPath(String path) async {
    try {
      final type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.notFound) return null;
      final name = _baseName(path);
      if (type == FileSystemEntityType.directory) {
        final size = await _directorySize(Directory(path));
        return StagedItem(
          path: path,
          name: name,
          size: size,
          isDirectory: true,
        );
      }
      final size = await File(path).length();
      return StagedItem(path: path, name: name, size: size, isDirectory: false);
    } catch (_) {
      return null;
    }
  }

  String _baseName(String path) {
    final parts = path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return path;
    return parts.last;
  }

  Future<int> _directorySize(Directory dir) async {
    var total = 0;
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {
            // Ignore unreadable children while still staging the folder.
          }
        }
      }
    } catch (_) {
      // Ignore unreadable directories.
    }
    return total;
  }

  void removeStagedItem(String path) {
    final removed = stagedItems.where((item) => item.path == path).toList();
    if (removed.isEmpty) return;
    stagedItems.removeWhere((item) => item.path == path);
    _discardDroppedCopies(removed);
    notifyListeners();
  }

  void clearStagedItems() {
    if (stagedItems.isEmpty) return;
    final removed = List<StagedItem>.from(stagedItems);
    stagedItems.clear();
    _discardDroppedCopies(removed);
    notifyListeners();
  }

  void _discardDroppedCopies(Iterable<StagedItem> items) {
    if (!Platform.isAndroid) return;
    final paths = items
        .map((item) => item.path)
        .where((path) => path.contains('/shuttle_drop/'))
        .toList();
    if (paths.isEmpty) return;
    try {
      _dropChannel
          .invokeMethod<void>('discard', {'paths': paths})
          .catchError((_) {});
    } catch (_) {
      // The native drop cache is best-effort cleanup.
    }
  }

  String? sendStagedToPeer(String peerId) {
    final paths = stagedPaths;
    if (paths.isEmpty) return null;
    final id = sendFiles(peerId, paths);
    if (id == null) return null;
    final removed = List<StagedItem>.from(stagedItems);
    stagedItems.clear();
    _discardDroppedCopies(removed);
    notifyListeners();
    return id;
  }

  String? sendStagedToRoom() {
    final paths = stagedPaths;
    if (paths.isEmpty) return null;
    final id = sendRoomFiles(paths);
    if (id == null) return null;
    final removed = List<StagedItem>.from(stagedItems);
    stagedItems.clear();
    _discardDroppedCopies(removed);
    notifyListeners();
    return id;
  }

  List<PeerInfo> get roomPeers => peers.where((p) => p.room == room).toList();
  List<PeerInfo> get onlineRoomPeers =>
      peers.where((p) => p.room == room && p.online).toList();

  int get roomMessageCount => roomMessages.where((m) => m.room == room).length;

  int get roomUnreadCount => roomMessages
      .where(
        (m) =>
            m.room == room && _unreadRoomKeys.contains(_roomKey(m.room, m.id)),
      )
      .length;

  String _roomKey(String room, String id) => '$room\u0000$id';

  bool _markRoomReadInternal(String room) {
    final keys = roomMessages
        .where(
          (m) =>
              m.room == room &&
              _unreadRoomKeys.contains(_roomKey(m.room, m.id)),
        )
        .map((m) => _roomKey(m.room, m.id))
        .toList();
    if (keys.isEmpty) return false;
    _unreadRoomKeys.removeAll(keys);
    return true;
  }

  /// Called by ChatRoomPage while it is visible so incoming messages are not
  /// counted as unread.
  void setRoomVisible(String? room) {
    if (room == null) {
      _visibleRoom = null;
      return;
    }
    _visibleRoom = room;
    if (_markRoomReadInternal(room)) {
      notifyListeners();
    }
  }

  Future<void> boot() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final support = await getApplicationSupportDirectory();

      final savedName = prefs.getString('deviceName')?.trim();
      if (isUsableDeviceName(savedName)) {
        deviceName = savedName!;
      } else {
        // Also repairs older installs that persisted "localhost".
        deviceName = await _defaultName();
        try {
          await prefs.setString('deviceName', deviceName);
        } catch (_) {}
      }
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
      scanMode = normalizeScanMode(
        prefs.getString('scanMode'),
        platform: _platformId(),
      );
      organizeBySender = prefs.getBool('organizeBySender') ?? false;
      maxReceiveBytes = prefs.getInt('maxReceiveBytes') ?? 0;
      _localeCode = prefs.getString('locale') ?? 'system';
      _loadTrustedDevices(prefs.getString('trustedDevices'));
      final savedRoom = prefs.getString('room')?.trim();
      room = (savedRoom != null && savedRoom.isNotEmpty)
          ? savedRoom
          : 'shuttle';
      _dataDir = '${support.path}/shuttle';
      _loadRoomMessages();
      _loadTransferHistory();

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
        // Keep persisted history and let any live core snapshots overwrite
        // matching entries (e.g. resumed room outbox jobs).
        final live = _core!.getTransfers();
        for (final t in live) {
          final i = transfers.indexWhere((x) => x.id == t.id);
          if (i >= 0) {
            transfers[i] = t;
          } else {
            transfers.add(t);
          }
        }
        transfers.sort((a, b) => b.startedAt.compareTo(a.startedAt));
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
    room: room,
    scanMode: scanMode,
    trustedDevices: trustedDevices.keys.toList(),
    organizeBySender: organizeBySender,
    maxReceiveBytes: maxReceiveBytes,
  );

  void _loadTrustedDevices(String? raw) {
    trustedDevices.clear();
    if (raw == null || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final e in decoded.entries) {
          final id = e.key.toString().trim();
          if (id.isEmpty) continue;
          trustedDevices[id] = e.value?.toString() ?? '';
        }
      } else if (decoded is List) {
        for (final id in decoded) {
          final s = id.toString().trim();
          if (s.isNotEmpty) trustedDevices[s] = '';
        }
      }
    } catch (_) {
      // Ignore a corrupt trusted-device list.
    }
  }

  Future<void> _persistTrustedDevices() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('trustedDevices', jsonEncode(trustedDevices));
    _core?.setConfig(_buildConfig());
  }

  List<String> get localAddresses => _core?.getLocalAddresses() ?? const [];

  bool isTrustedDevice(String id) => trustedDevices.containsKey(id);

  Future<void> setTrustedDevice(String id, String name, bool trusted) async {
    final pid = id.trim();
    if (pid.isEmpty) return;
    if (trusted) {
      trustedDevices[pid] = name.trim();
    } else {
      trustedDevices.remove(pid);
    }
    await _persistTrustedDevices();
    notifyListeners();
  }

  String _platformId() {
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return 'unknown';
  }

  Future<String> _defaultName() async {
    if (Platform.isAndroid) {
      try {
        final name = await _deviceChannel.invokeMethod<String>('deviceName');
        if (isUsableDeviceName(name)) return name!.trim();
      } catch (_) {
        // Fall through to hostname; older builds without the channel still
        // get the loopback-name guard below.
      }
    }
    if (Platform.isMacOS) {
      try {
        final res = await Process.run('scutil', ['--get', 'ComputerName']);
        final out = (res.stdout as String?)?.trim() ?? '';
        if (res.exitCode == 0 && isUsableDeviceName(out)) return out;
      } catch (_) {}
    }
    if (Platform.isWindows) {
      final comp = Platform.environment['COMPUTERNAME']?.trim();
      if (isUsableDeviceName(comp)) return comp!;
    }
    try {
      final h = Platform.localHostname.trim();
      if (isUsableDeviceName(h)) return h;
    } catch (_) {}
    return 'Shuttle Device';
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
        if (t.room.isNotEmpty) {
          _syncRoomFileFromTransfer(t);
        }
        _schedulePersistTransferHistory();
        _syncBackgroundService();
        break;
      case 'text':
        final t = TextInfo.fromJson(ev['text'] as Map<String, dynamic>);
        if (t.room.isNotEmpty) {
          _syncRoomText(t);
        } else {
          final ti = texts.indexWhere((x) => x.id == t.id);
          if (ti >= 0) {
            texts[ti] = t;
          } else {
            texts.insert(0, t);
          }
          texts.sort((a, b) => b.at.compareTo(a.at));
          if (texts.length > 50) texts.removeRange(50, texts.length);
        }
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
      case 'room_delete':
        _removeRoomMessage(
          ev['room'] as String? ?? '',
          ev['id'] as String? ?? '',
        );
        break;
      case 'scan':
        scanning = ev['scanning'] as bool? ?? false;
        scanTimedOut = ev['timed_out'] as bool? ?? false;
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

  void _loadTransferHistory() {
    if (_dataDir.isEmpty) return;
    try {
      final f = File('$_dataDir/transfers_history.json');
      if (!f.existsSync()) return;
      final raw = jsonDecode(f.readAsStringSync());
      List<dynamic> list = const [];
      Map<String, dynamic> sources = const {};
      if (raw is List) {
        list = raw;
      } else if (raw is Map<String, dynamic>) {
        list = (raw['transfers'] as List?) ?? const [];
        final rawSources = raw['sources'];
        if (rawSources is Map) {
          sources = Map<String, dynamic>.from(rawSources);
        }
      }
      transfers
        ..clear()
        ..addAll(
          list
              .whereType<Map<String, dynamic>>()
              .map((e) => TransferInfo.fromJson(e))
              .map((t) {
                // A previous process cannot keep an active transfer alive;
                // resume-able room outbox jobs will publish a fresh event.
                if (t.isActive) {
                  return TransferInfo(
                    id: t.id,
                    direction: t.direction,
                    peerId: t.peerId,
                    peerName: t.peerName,
                    status: 'error',
                    totalBytes: t.totalBytes,
                    doneBytes: t.doneBytes,
                    speed: 0,
                    files: t.files,
                    error: 'interrupted',
                    startedAt: t.startedAt,
                    finishedAt: t.finishedAt > 0
                        ? t.finishedAt
                        : DateTime.now().millisecondsSinceEpoch,
                    room: t.room,
                    roomMsgId: t.roomMsgId,
                  );
                }
                return t;
              }),
        );
      transfers.sort((a, b) => b.startedAt.compareTo(a.startedAt));
      if (transfers.length > 200) {
        transfers.removeRange(200, transfers.length);
      }
      for (final entry in sources.entries) {
        final value = entry.value;
        if (value is List) {
          final paths = value.map((e) => e.toString()).toList();
          if (paths.isNotEmpty) _transferSources[entry.key] = paths;
        }
      }
    } catch (_) {
      // Ignore a corrupt/missing history file.
    }
  }

  void _syncBackgroundService() {
    if (!Platform.isAndroid) return;
    final active = transfers.any((t) => t.isActive);
    if (active == _backgroundTransferActive) return;
    _backgroundTransferActive = active;
    final text = active ? 'Transferring files / 正在传输' : '';
    try {
      _backgroundChannel
          .invokeMethod<void>('setActive', {'active': active, 'text': text})
          .catchError((_) {});
    } catch (_) {
      // Older builds / non-Android platforms may not implement the channel.
    }
  }

  void _schedulePersistTransferHistory() {
    _transferPersistTimer?.cancel();
    _transferPersistTimer = Timer(const Duration(milliseconds: 300), () {
      _persistTransferHistory();
    });
  }

  void _persistTransferHistory() {
    if (_dataDir.isEmpty) return;
    try {
      final dir = Directory(_dataDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final ids = transfers.map((t) => t.id).toSet();
      _transferSources.removeWhere((id, _) => !ids.contains(id));
      final payload = jsonEncode({
        'version': 1,
        'transfers': transfers.map((t) => t.toJson()).toList(),
        'sources': _transferSources,
      });
      final tmp = File('$_dataDir/transfers_history.json.tmp');
      tmp.writeAsStringSync(payload, flush: true);
      tmp.renameSync('$_dataDir/transfers_history.json');
    } catch (_) {
      // Persistence is best effort.
    }
  }

  bool isTransferPaused(String transferId) =>
      _pausedTransfers.contains(transferId);

  bool isTransferPausable(String transferId) {
    final t = transfers.where((x) => x.id == transferId).toList();
    if (t.isEmpty) return false;
    final tr = t.first;
    final paths = _transferSources[transferId];
    return tr.isSend &&
        tr.room.isEmpty &&
        tr.isActive &&
        paths != null &&
        paths.isNotEmpty;
  }

  /// Pause a direct outgoing transfer. This cancels the active sockets but
  /// keeps the source paths; resuming starts a new transfer whose manifest
  /// matches the receiver's persisted chunk bitmap, so already-sent chunks are
  /// skipped and the transfer continues where it left off.
  bool pauseTransfer(String transferId) {
    final t = transfers.where((x) => x.id == transferId).toList();
    if (t.isEmpty) return false;
    final tr = t.first;
    final paths = _transferSources[transferId];
    if (!tr.isSend ||
        tr.room.isNotEmpty ||
        !tr.isActive ||
        paths == null ||
        paths.isEmpty) {
      return false;
    }
    _core?.cancel(transferId);
    _pausedTransfers.add(transferId);
    notifyListeners();
    return true;
  }

  bool resumePausedTransfer(String transferId) {
    if (!_pausedTransfers.contains(transferId)) return false;
    final t = transfers.where((x) => x.id == transferId).toList();
    final paths = _transferSources[transferId];
    if (t.isEmpty || paths == null || paths.isEmpty) {
      _pausedTransfers.remove(transferId);
      notifyListeners();
      return false;
    }
    final tr = t.first;
    final id = _core?.send(tr.peerId, paths);
    if (id == null) {
      logs.insert(
        0,
        LogEntry('error', 'Failed to resume transfer to ${tr.peerId}'),
      );
      notifyListeners();
      return false;
    }
    _pausedTransfers.remove(transferId);
    transfers.removeWhere((x) => x.id == transferId);
    _transferSources.remove(transferId);
    _transferSources[id] = List<String>.from(paths);
    _schedulePersistTransferHistory();
    notifyListeners();
    return true;
  }

  bool canRetryTransfer(String transferId) {
    final t = transfers.where((x) => x.id == transferId).toList();
    if (t.isEmpty) return false;
    final tr = t.first;
    final paths = _transferSources[transferId];
    return tr.isSend &&
        tr.isError &&
        tr.room.isEmpty &&
        paths != null &&
        paths.isNotEmpty;
  }

  bool retryTransfer(String transferId) {
    if (!canRetryTransfer(transferId)) return false;
    final tr = transfers.firstWhere((x) => x.id == transferId);
    final paths = List<String>.from(_transferSources[transferId]!);
    final id = _core?.send(tr.peerId, paths);
    if (id == null) {
      logs.insert(
        0,
        LogEntry('error', 'Failed to retry transfer to ${tr.peerId}'),
      );
      notifyListeners();
      return false;
    }
    _transferSources[id] = paths;
    _schedulePersistTransferHistory();
    notifyListeners();
    return true;
  }

  void clearTransferHistory() {
    transfers.removeWhere((t) => !t.isActive);
    final activeIds = transfers.map((t) => t.id).toSet();
    _transferSources.removeWhere((id, _) => !activeIds.contains(id));
    _persistTransferHistory();
    notifyListeners();
  }

  void _sortRoomMessages() {
    roomMessages.sort((a, b) => a.at.compareTo(b.at));
  }

  void _trimRoomMessages() {
    if (roomMessages.length > 200) {
      final drop = roomMessages.length - 200;
      for (var i = 0; i < drop; i++) {
        _unreadRoomKeys.remove(
          _roomKey(roomMessages[i].room, roomMessages[i].id),
        );
      }
      roomMessages.removeRange(0, drop);
    }
  }

  void _loadRoomMessages() {
    try {
      final f = File('$_dataDir/room_messages.json');
      if (!f.existsSync()) return;
      final raw = jsonDecode(f.readAsStringSync());
      if (raw is List) {
        roomMessages
          ..clear()
          ..addAll(
            raw.whereType<Map<String, dynamic>>().map(RoomMessage.fromJson),
          );
        _sortRoomMessages();
        _trimRoomMessages();
      }
    } catch (_) {
      // Ignore a corrupt/missing history file.
    }
  }

  void _schedulePersistRoomMessages() {
    _roomPersistTimer?.cancel();
    _roomPersistTimer = Timer(const Duration(milliseconds: 300), () {
      _persistRoomMessages();
    });
  }

  void _persistRoomMessages() {
    if (_dataDir.isEmpty) return;
    try {
      final dir = Directory(_dataDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final payload = jsonEncode(roomMessages.map((m) => m.toJson()).toList());
      final tmp = File('$_dataDir/room_messages.json.tmp');
      tmp.writeAsStringSync(payload, flush: true);
      tmp.renameSync('$_dataDir/room_messages.json');
    } catch (_) {
      // Persistence is best effort; never crash the UI over it.
    }
  }

  void _syncRoomText(TextInfo t) {
    if (_deletedRoomKeys.contains(_roomKey(t.room, t.id))) return;
    final idx = roomMessages.indexWhere(
      (m) => m.id == t.id && m.kind == 'text',
    );
    final at = t.at > 0 ? t.at : DateTime.now().millisecondsSinceEpoch;
    if (idx >= 0) {
      final m = roomMessages[idx];
      if (m.status == t.status && m.error == t.error && m.text == t.text) {
        return;
      }
      m.status = t.status;
      m.error = t.error;
      _schedulePersistRoomMessages();
      return;
    }
    roomMessages.add(
      RoomMessage(
        id: t.id,
        room: t.room,
        kind: 'text',
        direction: t.direction,
        senderId: t.isSend ? deviceId : t.peerId,
        senderName: t.isSend ? deviceName : t.peerName,
        text: t.text,
        status: t.status,
        error: t.error,
        at: at,
      ),
    );
    if (!t.isSend && _visibleRoom != t.room) {
      _unreadRoomKeys.add(_roomKey(t.room, t.id));
    }
    _sortRoomMessages();
    _trimRoomMessages();
    _schedulePersistRoomMessages();
  }

  List<TransferInfo> _roomTransfersFor(String msgId) {
    return transfers
        .where(
          (x) =>
              x.roomMsgId == msgId ||
              (x.roomMsgId.isEmpty && x.room.isNotEmpty && x.id == msgId),
        )
        .toList();
  }

  String _computeRoomFileStatus(String msgId) {
    final related = _roomTransfersFor(msgId);
    if (related.isEmpty) return 'done';
    if (related.every((x) => x.isDone)) return 'done';
    if (related.any((x) => x.status == 'active')) return 'active';
    if (related.any((x) => x.status == 'pending')) return 'active';
    if (related.every((x) => x.status == 'cancelled')) return 'cancelled';
    if (related.any((x) => x.status == 'error')) return 'error';
    if (related.any((x) => x.status == 'waiting')) return 'waiting';
    if (related.every((x) => x.isError)) return 'error';
    return 'done';
  }

  String? _computeRoomFileError(String msgId) {
    for (final t in _roomTransfersFor(msgId)) {
      if (t.status == 'error' && t.error != null && t.error!.isNotEmpty) {
        return t.error;
      }
    }
    return null;
  }

  bool _filesDiffer(List<RoomFileInfo> a, List<RoomFileInfo> b) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      if (a[i].name != b[i].name ||
          a[i].size != b[i].size ||
          a[i].path != b[i].path) {
        return true;
      }
    }
    return false;
  }

  void _syncRoomFileFromTransfer(TransferInfo t) {
    final msgId = t.roomMsgId.isNotEmpty ? t.roomMsgId : t.id;
    if (_deletedRoomKeys.contains(_roomKey(t.room, msgId))) return;
    final at = t.startedAt > 0
        ? t.startedAt
        : DateTime.now().millisecondsSinceEpoch;
    final fileInfos = t.files
        .map((f) => RoomFileInfo(name: f.name, size: f.size, path: f.path))
        .toList();
    final idx = roomMessages.indexWhere(
      (m) => m.id == msgId && m.kind == 'file',
    );
    var dirty = false;
    if (idx < 0) {
      roomMessages.add(
        RoomMessage(
          id: msgId,
          room: t.room,
          kind: 'file',
          direction: t.direction,
          senderId: t.isSend ? deviceId : t.peerId,
          senderName: t.isSend ? deviceName : t.peerName,
          files: fileInfos,
          status: _computeRoomFileStatus(msgId),
          error: _computeRoomFileError(msgId),
          at: at,
        ),
      );
      if (t.direction == 'receive' && _visibleRoom != t.room) {
        _unreadRoomKeys.add(_roomKey(t.room, msgId));
      }
      _sortRoomMessages();
      _trimRoomMessages();
      dirty = true;
    } else {
      final m = roomMessages[idx];
      if (fileInfos.isNotEmpty && _filesDiffer(m.files, fileInfos)) {
        m.files = fileInfos;
        dirty = true;
      }
      final status = _computeRoomFileStatus(msgId);
      final error = _computeRoomFileError(msgId);
      if (m.status != status || m.error != error) {
        m.status = status;
        m.error = error;
        dirty = true;
      }
    }
    if (dirty) _schedulePersistRoomMessages();
  }

  /// Removes a room message locally. Returns whether it existed.
  bool _removeRoomMessage(String room, String id) {
    if (room.isEmpty || id.isEmpty) return false;
    final key = _roomKey(room, id);
    final idx = roomMessages.indexWhere((m) => m.room == room && m.id == id);
    if (idx < 0) {
      // Keep a tombstone so a late/out-of-order transfer event cannot
      // resurrect a message that was already deleted by a room peer.
      _unreadRoomKeys.remove(key);
      _deletedRoomKeys.add(key);
      return false;
    }
    final removed = roomMessages.removeAt(idx);
    _unreadRoomKeys.remove(key);
    _deletedRoomKeys.add(key);
    if (removed.kind == 'file') {
      for (final t in _roomTransfersFor(id)) {
        if (t.isActive) {
          _core?.cancel(t.id);
        }
      }
    }
    _persistRoomMessages();
    return true;
  }

  /// Delete a chat record and broadcast the deletion to all online room peers.
  void deleteRoomMessage(RoomMessage message) {
    _removeRoomMessage(message.room, message.id);
    _core?.deleteRoomMessage(message.room, message.id);
    notifyListeners();
  }

  String? sendRoomText(String text) {
    final id = _core?.sendRoomText(room, text);
    if (id == null) {
      logs.insert(0, LogEntry('error', 'Failed to send room text'));
      notifyListeners();
    }
    return id;
  }

  String? sendRoomFiles(List<String> paths) {
    if (paths.isEmpty) return null;
    final id = _core?.sendRoomFiles(room, paths);
    if (id == null) {
      logs.insert(0, LogEntry('error', 'Failed to send room files'));
      notifyListeners();
    }
    return id;
  }

  List<TransferInfo> roomTransfersForMessage(String msgId) =>
      _roomTransfersFor(msgId);

  String? sendFiles(String targetId, List<String> paths) {
    if (paths.isEmpty) return null;
    final id = _core?.send(targetId, paths);
    if (id == null) {
      logs.insert(
        0,
        LogEntry('error', 'Failed to start transfer to $targetId'),
      );
      notifyListeners();
      return null;
    }
    _transferSources[id] = List<String>.from(paths);
    _schedulePersistTransferHistory();
    return id;
  }

  void cancel(String transferId) => _core?.cancel(transferId);

  void scanNow() {
    final ok = _core?.scanNow() ?? false;
    if (ok) {
      scanning = true;
      scanTimedOut = false;
      notifyListeners();
    }
  }

  /// Add a manually entered IP / IP:port as a unicast discovery target.
  /// Returns the native result map (`{"ok": true}` or `{"ok": false, "error": ...}`).
  Map<String, dynamic> addPeer(String address) {
    final res =
        _core?.addPeer(address) ??
        <String, dynamic>{'ok': false, 'error': 'core not started'};
    if (res['ok'] == true) {
      scanning = true;
      scanTimedOut = false;
      notifyListeners();
    }
    return res;
  }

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

  /// Delete every message in the current room; each deletion is broadcast to
  /// online room members (same path as per-message delete).
  void clearRoomHistory() {
    final targets = roomMessages.where((m) => m.room == room).toList();
    for (final m in targets) {
      deleteRoomMessage(m);
    }
  }

  /// Export current room history as a plain-text file into the download
  /// directory. Returns the written path, or null on failure.
  String? exportRoomHistory() {
    if (downloadDir.trim().isEmpty) return null;
    try {
      final dir = Directory(downloadDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final safeRoom = room.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final file = File(
        '${dir.path}/shuttle-chat-${safeRoom.isEmpty ? 'room' : safeRoom}-$stamp.txt',
      );
      final messages = roomMessages.where((m) => m.room == room).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      final out = StringBuffer();
      out.writeln('Shuttle chat history · room: $room');
      out.writeln('Exported: ${DateTime.now().toLocal().toIso8601String()}');
      out.writeln('');
      for (final m in messages) {
        final at = DateTime.fromMillisecondsSinceEpoch(
          m.at > 0 ? m.at : DateTime.now().millisecondsSinceEpoch,
        ).toLocal().toIso8601String();
        final who = m.isSend
            ? (deviceName.isEmpty ? 'Me' : deviceName)
            : m.senderName;
        if (m.kind == 'text') {
          out.writeln('[$at] $who: ${m.text}');
        } else {
          final files = m.files
              .map((f) => '${f.name} (${formatBytes(f.size)})')
              .join(', ');
          out.writeln(
            '[$at] $who: [file] $files${m.status.isEmpty ? '' : ' · ${m.status}'}',
          );
        }
      }
      file.writeAsStringSync(out.toString(), flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  void respondIncoming(
    String transferId,
    bool accept, {
    bool trustDevice = false,
  }) {
    final idx = _incomingQueue.indexWhere((r) => r.transferId == transferId);
    if (idx < 0) return;
    final req = _incomingQueue.removeAt(idx);
    _core?.respond(transferId, accept);
    if (accept && trustDevice && req.from.id.trim().isNotEmpty) {
      trustedDevices[req.from.id.trim()] = req.from.name;
      _persistTrustedDevices();
    }
    notifyListeners();
  }

  Future<void> saveSettings({
    String? name,
    String? dir,
    bool? accept,
    int? connections,
    String? room,
    String? scanMode,
    bool? organizeBySender,
    int? maxReceiveBytes,
  }) async {
    if (name != null && name.trim().isNotEmpty) deviceName = name.trim();
    if (dir != null && dir.trim().isNotEmpty) downloadDir = dir.trim();
    if (scanMode != null) {
      this.scanMode = normalizeScanMode(scanMode, platform: _platformId());
    }
    if (room != null && room.trim().isNotEmpty) {
      final newRoom = room.trim();
      if (newRoom != this.room) {
        this.room = newRoom;
        if (_visibleRoom != null) {
          _visibleRoom = newRoom;
          _markRoomReadInternal(newRoom);
        }
      }
    }
    if (accept != null) autoAccept = accept;
    if (connections != null) maxConnections = connections;
    if (organizeBySender != null) this.organizeBySender = organizeBySender;
    if (maxReceiveBytes != null) {
      this.maxReceiveBytes = maxReceiveBytes < 0 ? 0 : maxReceiveBytes;
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('deviceName', deviceName);
    await prefs.setString('downloadDir', downloadDir);
    await prefs.setString('room', this.room);
    await prefs.setBool('autoAccept', autoAccept);
    await prefs.setInt('maxConnections', maxConnections);
    await prefs.setString('scanMode', this.scanMode);
    await prefs.setBool('organizeBySender', this.organizeBySender);
    await prefs.setInt('maxReceiveBytes', this.maxReceiveBytes);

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
    _roomPersistTimer?.cancel();
    _persistRoomMessages();
    _transferPersistTimer?.cancel();
    _persistTransferHistory();
    if (Platform.isAndroid && _backgroundTransferActive) {
      _backgroundTransferActive = false;
      try {
        _backgroundChannel.invokeMethod<void>('setActive', {'active': false});
      } catch (_) {}
    }
    _sub?.cancel();
    _core?.dispose();
    _core = null;
    super.dispose();
  }
}
