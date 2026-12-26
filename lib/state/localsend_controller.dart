import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../bridge/localsend_core.dart';

/// Configuration passed to the isolated LocalSend compatibility core.
class LocalSendConfig {
  final String alias;
  final String dataDir;
  final String downloadDir;
  final String platform;
  final String deviceType;
  final String deviceModel;

  const LocalSendConfig({
    required this.alias,
    required this.dataDir,
    required this.downloadDir,
    required this.platform,
    required this.deviceType,
    required this.deviceModel,
  });

  Map<String, dynamic> toJson() => {
    'alias': alias,
    'dataDir': dataDir,
    'downloadDir': downloadDir,
    'deviceType': deviceType,
    'deviceModel': deviceModel,
  };
}

typedef LocalSendBackendFactory = LocalSendBackend Function();

/// Owns the lifecycle of the LocalSend compatibility backend. The native side
/// is started when the page opens and closed synchronously when it is disposed.
class LocalSendController extends ChangeNotifier {
  final LocalSendConfig config;
  final LocalSendBackendFactory _backendFactory;

  LocalSendBackend? _backend;
  Timer? _timer;
  Map<String, dynamic> _snapshot = const {};
  String? _error;
  String _lastEncoded = '';
  bool _disposed = false;

  LocalSendController({
    required this.config,
    LocalSendBackendFactory? backendFactory,
  }) : _backendFactory = backendFactory ?? LocalSendCore.load;

  bool get running => _snapshot['running'] == true;
  String? get error => _error;
  String get fingerprint => _snapshot['fingerprint']?.toString() ?? '';
  int get port => (_snapshot['port'] as num?)?.toInt() ?? 53317;
  String get downloadDir =>
      _snapshot['downloadDir']?.toString() ?? config.downloadDir;

  List<Map<String, dynamic>> get peers => _listOfMaps(_snapshot['peers']);

  Map<String, dynamic>? get incoming {
    final value = _snapshot['incoming'];
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  List<Map<String, dynamic>> get transfers =>
      _listOfMaps(_snapshot['transfers']);

  static List<Map<String, dynamic>> _listOfMaps(Object? value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  void start() {
    _stopBackend();
    _error = null;
    _snapshot = const {};
    _lastEncoded = '';
    try {
      final backend = _backendFactory();
      _backend = backend;
      final result = backend.open(config.toJson());
      if (result['ok'] != true) {
        _error = result['error']?.toString() ?? 'failed to start';
        _stopBackend();
        _notify();
        return;
      }
      _snapshot = result;
      _lastEncoded = jsonEncode(_snapshot);
      _timer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => _poll(),
      );
    } catch (e) {
      _error = e.toString();
      _stopBackend();
    }
    _notify();
  }

  void retry() => start();

  void _poll() {
    if (_disposed || _backend == null) return;
    try {
      final next = _backend!.poll();
      final encoded = jsonEncode(next);
      if (encoded != _lastEncoded) {
        _lastEncoded = encoded;
        _snapshot = next;
        _notify();
      }
    } catch (e) {
      _error = e.toString();
      _stopBackend();
      _notify();
    }
  }

  Map<String, dynamic> sendFiles(String peer, List<String> paths) {
    final backend = _backend;
    if (backend == null) return {'ok': false, 'error': 'not running'};
    final result = backend.send(peer, paths);
    if (result['ok'] == true) _poll();
    return result;
  }

  Map<String, dynamic> respond(String requestId, bool accept) {
    final backend = _backend;
    if (backend == null) return {'ok': false, 'error': 'not running'};
    final result = backend.respond(requestId, accept);
    if (result['ok'] == true) _poll();
    return result;
  }

  Map<String, dynamic> cancel(String id) {
    final backend = _backend;
    if (backend == null) return {'ok': false, 'error': 'not running'};
    final result = backend.cancel(id);
    if (result['ok'] == true) _poll();
    return result;
  }

  Map<String, dynamic> addPeer(String address, {int? port}) {
    final backend = _backend;
    if (backend == null) return {'ok': false, 'error': 'not running'};
    return backend.addPeer(address, port: port);
  }

  void _stopBackend() {
    _timer?.cancel();
    _timer = null;
    final backend = _backend;
    _backend = null;
    if (backend != null) {
      try {
        backend.close();
      } catch (_) {
        // The native close is best-effort; nothing else to do here.
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopBackend();
    super.dispose();
  }
}
