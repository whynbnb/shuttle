import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// ---------------------------------------------------------------------------
// C ABI signatures for the isolated LocalSend compatibility core.
// These symbols live in the same native library as Shuttle but do not share
// runtime, sockets or state with the main Shuttle core.
// ---------------------------------------------------------------------------

typedef _LsOpenC = Pointer<Utf8> Function(Pointer<Utf8> config);
typedef _LsOpenDart = Pointer<Utf8> Function(Pointer<Utf8> config);

typedef _LsVoidC = Void Function();
typedef _LsVoidDart = void Function();

typedef _LsPollC = Pointer<Utf8> Function();
typedef _LsPollDart = Pointer<Utf8> Function();

typedef _LsPayloadC = Pointer<Utf8> Function(Pointer<Utf8> payload);
typedef _LsPayloadDart = Pointer<Utf8> Function(Pointer<Utf8> payload);

typedef _LsFreeC = Void Function(Pointer<Utf8>);
typedef _LsFreeDart = void Function(Pointer<Utf8>);

const _decoder = JsonDecoder();

abstract class LocalSendBackend {
  Map<String, dynamic> open(Map<String, dynamic> config);
  void close();
  Map<String, dynamic> poll();
  Map<String, dynamic> send(String peer, List<String> paths);
  Map<String, dynamic> respond(String requestId, bool accept);
  Map<String, dynamic> cancel(String id);
  Map<String, dynamic> addPeer(String address, {int? port});
}

/// Real FFI backend. Loaded only when the LocalSend compatibility page opens.
class LocalSendCore implements LocalSendBackend {
  final DynamicLibrary _lib;

  late final _LsOpenDart _openFn = _lib.lookupFunction<_LsOpenC, _LsOpenDart>(
    'localsend_open',
  );
  late final _LsVoidDart _closeFn = _lib.lookupFunction<_LsVoidC, _LsVoidDart>(
    'localsend_close',
  );
  late final _LsPollDart _pollFn = _lib.lookupFunction<_LsPollC, _LsPollDart>(
    'localsend_poll',
  );
  late final _LsPayloadDart _sendFn = _lib
      .lookupFunction<_LsPayloadC, _LsPayloadDart>('localsend_send');
  late final _LsPayloadDart _respondFn = _lib
      .lookupFunction<_LsPayloadC, _LsPayloadDart>('localsend_respond');
  late final _LsPayloadDart _cancelFn = _lib
      .lookupFunction<_LsPayloadC, _LsPayloadDart>('localsend_cancel');
  late final _LsPayloadDart _addPeerFn = _lib
      .lookupFunction<_LsPayloadC, _LsPayloadDart>('localsend_add_peer');
  late final _LsFreeDart _free = _lib.lookupFunction<_LsFreeC, _LsFreeDart>(
    'shuttle_string_free',
  );

  LocalSendCore._(this._lib);

  static LocalSendCore load() => LocalSendCore._(_open());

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
        'rust/shuttle_core/target/debug/libshuttle_core.so',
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
      'Unable to load LocalSend compatibility native library:\n'
      '${errors.join('\n')}',
    );
  }

  Map<String, dynamic> _takeJson(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return {'ok': false, 'error': 'native call failed'};
    try {
      final raw = ptr.toDartString();
      _free(ptr);
      final value = _decoder.convert(raw);
      if (value is Map<String, dynamic>) return value;
      return {'ok': false, 'error': 'invalid native response'};
    } catch (e) {
      return {'ok': false, 'error': e.toString()};
    }
  }

  Map<String, dynamic> _call(_LsPayloadDart fn, Object payload) {
    final encoded = jsonEncode(payload).toNativeUtf8();
    try {
      return _takeJson(fn(encoded));
    } finally {
      malloc.free(encoded);
    }
  }

  @override
  Map<String, dynamic> open(Map<String, dynamic> config) {
    final encoded = jsonEncode(config).toNativeUtf8();
    try {
      return _takeJson(_openFn(encoded));
    } finally {
      malloc.free(encoded);
    }
  }

  @override
  void close() => _closeFn();

  @override
  Map<String, dynamic> poll() => _takeJson(_pollFn());

  @override
  Map<String, dynamic> send(String peer, List<String> paths) =>
      _call(_sendFn, {'peer': peer, 'paths': paths});

  @override
  Map<String, dynamic> respond(String requestId, bool accept) =>
      _call(_respondFn, {'requestId': requestId, 'accept': accept});

  @override
  Map<String, dynamic> cancel(String id) => _call(_cancelFn, {'id': id});

  @override
  Map<String, dynamic> addPeer(String address, {int? port}) =>
      _call(_addPeerFn, {'address': address, if (port != null) 'port': port});
}
