import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'models.dart';

// ---------------------------------------------------------------------------
// C ABI signatures
// ---------------------------------------------------------------------------

typedef _NativeEventCb = Void Function(Pointer<Utf8>, IntPtr);

typedef _InitC = Int32 Function(IntPtr cb);
typedef _InitDart = int Function(int cb);

typedef _StartC = Pointer<Utf8> Function(Pointer<Utf8> config);
typedef _StartDart = Pointer<Utf8> Function(Pointer<Utf8> config);

typedef _StopC = Void Function();
typedef _StopDart = void Function();

typedef _NoArgJsonC = Pointer<Utf8> Function();
typedef _NoArgJsonDart = Pointer<Utf8> Function();

typedef _NoArgIntC = Int32 Function();
typedef _NoArgIntDart = int Function();

typedef _SendC = Pointer<Utf8> Function(Pointer<Utf8> payload);
typedef _SendDart = Pointer<Utf8> Function(Pointer<Utf8> payload);

typedef _StrArgC = Int32 Function(Pointer<Utf8>);
typedef _StrArgDart = int Function(Pointer<Utf8>);

typedef _RespondC = Int32 Function(Pointer<Utf8>, Int32);
typedef _RespondDart = int Function(Pointer<Utf8>, int);

typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

const _decoder = JsonDecoder();

class ShuttleCore {
  final DynamicLibrary _lib;

  late final _InitDart _init = _lib.lookupFunction<_InitC, _InitDart>(
    'shuttle_init',
  );
  late final _StartDart _start = _lib.lookupFunction<_StartC, _StartDart>(
    'shuttle_start',
  );
  late final _StopDart _stop = _lib.lookupFunction<_StopC, _StopDart>(
    'shuttle_stop',
  );
  late final _NoArgJsonDart _getPeers = _lib
      .lookupFunction<_NoArgJsonC, _NoArgJsonDart>('shuttle_get_peers');
  late final _NoArgJsonDart _getTransfers = _lib
      .lookupFunction<_NoArgJsonC, _NoArgJsonDart>('shuttle_get_transfers');
  late final _SendDart _send = _lib.lookupFunction<_SendC, _SendDart>(
    'shuttle_send',
  );
  late final _SendDart _sendText = _lib.lookupFunction<_SendC, _SendDart>(
    'shuttle_send_text',
  );
  late final _SendDart _sendRoomText = _lib.lookupFunction<_SendC, _SendDart>(
    'shuttle_send_room_text',
  );
  late final _SendDart _sendRoomFiles = _lib.lookupFunction<_SendC, _SendDart>(
    'shuttle_send_room_files',
  );
  late final _SendDart _deleteRoomMessage = _lib
      .lookupFunction<_SendC, _SendDart>('shuttle_delete_room_message');
  late final _StrArgDart _cancel = _lib.lookupFunction<_StrArgC, _StrArgDart>(
    'shuttle_cancel',
  );
  late final _RespondDart _respond = _lib
      .lookupFunction<_RespondC, _RespondDart>('shuttle_respond');
  late final _StrArgDart _setDeviceName = _lib
      .lookupFunction<_StrArgC, _StrArgDart>('shuttle_set_device_name');
  late final _StrArgDart _setConfig = _lib
      .lookupFunction<_StrArgC, _StrArgDart>('shuttle_set_config');
  late final _NoArgIntDart _scanNow = _lib
      .lookupFunction<_NoArgIntC, _NoArgIntDart>('shuttle_scan_now');
  late final _SendDart _addPeer = _lib.lookupFunction<_SendC, _SendDart>(
    'shuttle_add_peer',
  );
  late final _NoArgJsonDart _localAddresses = _lib
      .lookupFunction<_NoArgJsonC, _NoArgJsonDart>('shuttle_local_addresses');
  late final _FreeDart _free = _lib.lookupFunction<_FreeC, _FreeDart>(
    'shuttle_string_free',
  );

  NativeCallable<_NativeEventCb>? _callable;
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  ShuttleCore._(this._lib);

  Stream<Map<String, dynamic>> get events => _events.stream;

  static ShuttleCore load() {
    final core = ShuttleCore._(_open());
    core._registerCallback();
    return core;
  }

  static DynamicLibrary _open() {
    final candidates = <String>[];
    if (Platform.isMacOS) {
      candidates.addAll([
        '@executable_path/../Frameworks/libshuttle_core.dylib',
        'libshuttle_core.dylib',
        'rust/shuttle_core/target/release/libshuttle_core.dylib',
        'rust/shuttle_core/target/debug/libshuttle_core.dylib',
      ]);
    } else if (Platform.isWindows) {
      candidates.addAll([
        'shuttle_core.dll',
        r'rust\shuttle_core\target\release\shuttle_core.dll',
      ]);
    } else if (Platform.isAndroid) {
      candidates.add('libshuttle_core.so');
    } else if (Platform.isIOS) {
      candidates.add('libshuttle_core.a');
    } else {
      candidates.addAll([
        'libshuttle_core.so',
        'rust/shuttle_core/target/release/libshuttle_core.so',
      ]);
    }

    final errors = <String>[];
    for (final path in candidates) {
      try {
        return DynamicLibrary.open(path);
      } catch (e) {
        errors.add('$path: $e');
      }
    }
    try {
      return DynamicLibrary.executable();
    } catch (e) {
      errors.add('executable: $e');
    }
    throw StateError(
      'Unable to load shuttle_core native library:\n${errors.join('\n')}',
    );
  }

  void _registerCallback() {
    _callable = NativeCallable<_NativeEventCb>.listener(_onEvent);
    _init(_callable!.nativeFunction.address);
  }

  void _onEvent(Pointer<Utf8> ptr, int ctx) {
    if (ptr == nullptr) return;
    try {
      final raw = ptr.toDartString();
      if (raw.isNotEmpty && !_events.isClosed) {
        final decoded = _decoder.convert(raw);
        if (decoded is Map<String, dynamic>) _events.add(decoded);
      }
    } catch (_) {
      // ignore malformed events
    } finally {
      // The native side transfers ownership of the string to us.
      _free(ptr);
    }
  }

  Map<String, dynamic>? _takeJson(Pointer<Utf8> res) {
    if (res == nullptr) return null;
    final out = res.toDartString();
    _free(res);
    try {
      final v = _decoder.convert(out);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  // ---- public API ----

  Map<String, dynamic> start(CoreConfig config) {
    final p = jsonEncode(config.toJson()).toNativeUtf8();
    final res = _start(p);
    malloc.free(p);
    return _takeJson(res) ?? {'ok': false, 'error': 'native start failed'};
  }

  void stop() => _stop();

  List<PeerInfo> getPeers() {
    final res = _getPeers();
    if (res == nullptr) return [];
    final raw = res.toDartString();
    _free(res);
    try {
      final list = _decoder.convert(raw);
      if (list is List) {
        return list
            .whereType<Map<String, dynamic>>()
            .map(PeerInfo.fromJson)
            .toList();
      }
    } catch (_) {
      // ignore malformed snapshot
    }
    return [];
  }

  List<TransferInfo> getTransfers() {
    final res = _getTransfers();
    if (res == nullptr) return [];
    final raw = res.toDartString();
    _free(res);
    try {
      final list = _decoder.convert(raw);
      if (list is List) {
        return list
            .whereType<Map<String, dynamic>>()
            .map(TransferInfo.fromJson)
            .toList();
      }
    } catch (_) {
      // ignore malformed snapshot
    }
    return [];
  }

  String? send(String targetId, List<String> files) {
    final payload = jsonEncode({'targetId': targetId, 'files': files});
    final p = payload.toNativeUtf8();
    final res = _send(p);
    malloc.free(p);
    final map = _takeJson(res);
    if (map != null && map['ok'] == true) return map['transferId'] as String?;
    return null;
  }

  String? sendText(String targetId, String text) {
    final payload = jsonEncode({'targetId': targetId, 'text': text});
    final p = payload.toNativeUtf8();
    final res = _sendText(p);
    malloc.free(p);
    final map = _takeJson(res);
    if (map != null && map['ok'] == true) return map['id'] as String?;
    return null;
  }

  String? sendRoomText(String room, String text) {
    final payload = jsonEncode({'room': room, 'text': text});
    final p = payload.toNativeUtf8();
    final res = _sendRoomText(p);
    malloc.free(p);
    final map = _takeJson(res);
    if (map != null && map['ok'] == true) return map['id'] as String?;
    return null;
  }

  String? sendRoomFiles(String room, List<String> files) {
    final payload = jsonEncode({'room': room, 'files': files});
    final p = payload.toNativeUtf8();
    final res = _sendRoomFiles(p);
    malloc.free(p);
    final map = _takeJson(res);
    if (map != null && map['ok'] == true) return map['msgId'] as String?;
    return null;
  }

  void deleteRoomMessage(String room, String msgId) {
    final payload = jsonEncode({'room': room, 'msgId': msgId});
    final p = payload.toNativeUtf8();
    final res = _deleteRoomMessage(p);
    malloc.free(p);
    _takeJson(res);
  }

  void cancel(String transferId) {
    final p = transferId.toNativeUtf8();
    _cancel(p);
    malloc.free(p);
  }

  void respond(String transferId, bool accept) {
    final p = transferId.toNativeUtf8();
    _respond(p, accept ? 1 : 0);
    malloc.free(p);
  }

  void setDeviceName(String name) {
    final p = name.toNativeUtf8();
    _setDeviceName(p);
    malloc.free(p);
  }

  bool scanNow() => _scanNow() == 0;

  List<String> getLocalAddresses() {
    final res = _localAddresses();
    if (res == nullptr) return const [];
    final raw = res.toDartString();
    _free(res);
    try {
      final decoded = _decoder.convert(raw);
      if (decoded is Map<String, dynamic>) {
        return ((decoded['addresses'] as List?) ?? [])
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Map<String, dynamic> addPeer(String address) {
    final payload = jsonEncode({'address': address});
    final p = payload.toNativeUtf8();
    final res = _addPeer(p);
    malloc.free(p);
    return _takeJson(res) ?? {'ok': false, 'error': 'native add peer failed'};
  }

  void setConfig(CoreConfig config) {
    final p = jsonEncode(config.toJson()).toNativeUtf8();
    _setConfig(p);
    malloc.free(p);
  }

  void dispose() {
    // Stop the native side first so it can never invoke the native callback
    // after we close the NativeCallable.
    _stop();
    _callable?.close();
    _callable = null;
    if (!_events.isClosed) {
      _events.close();
    }
  }
}
