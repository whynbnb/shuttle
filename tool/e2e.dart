import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/bridge/shuttle_core.dart';

void _dumpReceiverLog(String dirA) {
  final recvLog = File('$dirA/log.txt');
  if (recvLog.existsSync()) {
    stdout.writeln('--- receiver log ---');
    stdout.write(recvLog.readAsStringSync());
    stdout.writeln('--- end receiver log ---');
  }
}

/// End-to-end proof: two Shuttle cores on distinct ports discover each other and
/// transfer a multi-chunk file. Run from the project root:
///
///   dart run tool/e2e.dart
Future<void> main() async {
  final root = Directory.current.path;
  final tmp = Directory.systemTemp.path;
  final dirA = '$tmp/shuttle_e2e/recv';
  final dirB = '$tmp/shuttle_e2e/send';
  for (final d in [dirA, dirB]) {
    final dir = Directory(d);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
  }
  Directory('$dirA/dl').createSync(recursive: true);

  // Seed "remembered peers" so the two cores find each other over loopback
  // deterministically (independent of any local-network privacy prompts).
  File('$dirA/peers.json').writeAsStringSync(
    jsonEncode([
      {
        'id': 'sender-unknown',
        'name': 'sender',
        'platform': 'linux',
        'tcp_port': 53321,
        'discovery_port': 53318,
        'addresses': ['127.0.0.1'],
      },
    ]),
  );
  File('$dirB/peers.json').writeAsStringSync(
    jsonEncode([
      {
        'id': 'receiver-unknown',
        'name': 'receiver',
        'platform': 'linux',
        'tcp_port': 53322,
        'discovery_port': 53320,
        'addresses': ['127.0.0.1'],
      },
    ]),
  );

  final proc = await Process.start('dart', [
    'run',
    'tool/e2e_worker.dart',
    dirA,
    '53322',
    '53320',
  ], workingDirectory: root);
  proc.stdout.transform(utf8.decoder).listen((s) => stdout.write('[recv] $s'));
  proc.stderr.transform(utf8.decoder).listen((s) => stderr.write('[recv!] $s'));

  var recvId = '';
  for (var i = 0; i < 80; i++) {
    final f = File('$dirA/id.txt');
    if (f.existsSync()) {
      recvId = f.readAsStringSync().trim();
      if (recvId.isNotEmpty) break;
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
  if (recvId.isEmpty) {
    stdout.writeln('E2E FAIL: receiver core did not start');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  stdout.writeln('receiver id=$recvId');

  final core = ShuttleCore.load();
  final textEvents = <Map<String, dynamic>>[];
  core.events.listen((e) {
    if (e['type'] == 'text') {
      textEvents.add(Map<String, dynamic>.from(e['text'] as Map));
    }
    if (e['type'] == 'peers') return;
    stdout.writeln(
      '[sender event] ${e['type']}: '
      '${e['message'] ?? (e['transfer'] is Map ? e['transfer']['status'] : '')}',
    );
  });
  core.start(
    CoreConfig(
      deviceName: 'E2E-Sender',
      downloadDir: dirB,
      tcpPort: 53321,
      discoveryPort: 53318,
      dataDir: dirB,
      platform: 'linux',
    ),
  );
  if (!core.scanNow()) {
    stdout.writeln('E2E FAIL: manual scan trigger rejected');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  PeerInfo? peer;
  for (var i = 0; i < 40; i++) {
    final match = core.getPeers().where((p) => p.id == recvId && p.online);
    if (match.isNotEmpty) {
      peer = match.first;
      break;
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
  if (peer == null) {
    stdout.writeln('E2E FAIL: peer not discovered');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  stdout.writeln(
    'discovered: ${peer.name} @ ${peer.addresses} :${peer.tcpPort}',
  );

  // 10 MB payload => 3 chunks of 4 MiB, transferred in parallel.
  final payload = File('$dirB/payload.bin');
  final size = 10 * 1024 * 1024;
  final bytes = List<int>.generate(size, (i) => (i * 31 + 7) % 256);
  payload.writeAsBytesSync(bytes);

  final started = DateTime.now();
  final tid = core.send(peer.id, [payload.path]);
  if (tid == null) {
    stdout.writeln('E2E FAIL: send rejected');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  var done = false;
  for (var i = 0; i < 160; i++) {
    final t = core.getTransfers().where((x) => x.id == tid);
    if (t.isNotEmpty) {
      final tr = t.first;
      if (tr.isDone) {
        done = true;
        break;
      }
      if (tr.isError) {
        stdout.writeln('E2E FAIL: transfer error: ${tr.error}');
        _dumpReceiverLog(dirA);
        proc.kill(ProcessSignal.sigkill);
        exit(1);
      }
    }
    await Future.delayed(const Duration(milliseconds: 250));
  }
  if (!done) {
    stdout.writeln('E2E FAIL: transfer timed out');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final elapsed = DateTime.now().difference(started);

  // Wait for the receiver to finalize.
  final received = File('$dirA/dl/payload.bin');
  for (var i = 0; i < 60; i++) {
    if (received.existsSync() && received.lengthSync() == size) break;
    await Future.delayed(const Duration(milliseconds: 250));
  }
  if (!received.existsSync() || received.lengthSync() != size) {
    stdout.writeln('E2E FAIL: received file missing/short');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  _dumpReceiverLog(dirA);
  final got = received.readAsBytesSync();
  var mismatch = -1;
  for (var i = 0; i < size; i++) {
    if (got[i] != bytes[i]) {
      mismatch = i;
      break;
    }
  }
  if (mismatch >= 0) {
    stdout.writeln('E2E FAIL: byte mismatch at $mismatch');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  final mbps = (size / (1024 * 1024)) / (elapsed.inMilliseconds / 1000);
  stdout.writeln(
    'E2E: ${(size / 1024 / 1024).toStringAsFixed(0)} MB verified in '
    '${elapsed.inMilliseconds} ms (${mbps.toStringAsFixed(1)} MB/s)',
  );

  // ---- scenario 2: a folder with nested files ----
  final folder = Directory('$dirB/sample')..createSync(recursive: true);
  Directory('${folder.path}/sub').createSync(recursive: true);
  File('${folder.path}/a.txt').writeAsStringSync('hello shuttle' * 1000);
  File('${folder.path}/sub/b.bin')
      .writeAsBytesSync(List<int>.generate(200000, (i) => i % 256));
  final folderId = core.send(peer.id, [folder.path]);
  if (folderId == null || !await _waitDone(core, folderId)) {
    stdout.writeln('E2E FAIL: folder transfer failed');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final aOut = File('$dirA/dl/sample/a.txt');
  final bOut = File('$dirA/dl/sample/sub/b.bin');
  if (!aOut.existsSync() ||
      !bOut.existsSync() ||
      aOut.lengthSync() != File('${folder.path}/a.txt').lengthSync() ||
      bOut.lengthSync() != File('${folder.path}/sub/b.bin').lengthSync()) {
    stdout.writeln('E2E FAIL: folder files missing/short');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  stdout.writeln('E2E PASS: file + folder transfers verified');

  // ---- scenario 3: text / clipboard message ----
  final payloadText =
      'hello shuttle 齐达\n${DateTime.now().toIso8601String()}\n中文测试';
  final textId = core.sendText(peer.id, payloadText);
  if (textId == null) {
    stdout.writeln('E2E FAIL: text send rejected');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final receivedText = File('$dirA/received_text.txt');
  var textOk = false;
  for (var i = 0; i < 40; i++) {
    if (receivedText.existsSync() &&
        receivedText.readAsStringSync() == payloadText) {
      textOk = true;
      break;
    }
    await Future.delayed(const Duration(milliseconds: 250));
  }
  if (!textOk) {
    stdout.writeln('E2E FAIL: text not received intact');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  stdout.writeln('E2E PASS: file + folder + text transfers verified');

  // ---- scenario 4: duplicate basenames + zero-byte file ----
  final d1 = Directory('$dirB/one')..createSync(recursive: true);
  final d2 = Directory('$dirB/two')..createSync(recursive: true);
  final f1 = File('${d1.path}/dup.txt')..writeAsStringSync('first copy');
  final f2 = File('${d2.path}/dup.txt')..writeAsStringSync('second copy');
  final empty = File('$dirB/empty.bin')..writeAsBytesSync(const []);
  final dupId = core.send(peer.id, [f1.path, f2.path, empty.path]);
  if (dupId == null || !await _waitDone(core, dupId)) {
    stdout.writeln('E2E FAIL: duplicate/empty transfer failed');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final out1 = File('$dirA/dl/dup.txt');
  final out2 = File('$dirA/dl/dup (2).txt');
  final outEmpty = File('$dirA/dl/empty.bin');
  if (!out1.existsSync() ||
      out1.readAsStringSync() != 'first copy' ||
      !out2.existsSync() ||
      out2.readAsStringSync() != 'second copy' ||
      !outEmpty.existsSync() ||
      outEmpty.lengthSync() != 0) {
    stdout.writeln('E2E FAIL: duplicate names or empty file not handled');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  // ---- scenario 5: early errors are reported as events, not dropped ----
  final badTextId = core.sendText('missing-peer-id', 'boom');
  if (badTextId == null) {
    stdout.writeln('E2E FAIL: text send rejected synchronously');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  var badTextSeen = false;
  for (var i = 0; i < 40; i++) {
    final hit = textEvents.where((t) => t['id'] == badTextId);
    if (hit.isNotEmpty) {
      badTextSeen =
          hit.first['status'] == 'error' &&
          (hit.first['error']?.toString().contains('device not found') ??
              false);
      break;
    }
    await Future.delayed(const Duration(milliseconds: 100));
  }
  if (!badTextSeen) {
    stdout.writeln('E2E FAIL: missing-peer text error event not received');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final badFileId = core.send('missing-peer-id', [payload.path]);
  if (badFileId == null) {
    stdout.writeln('E2E FAIL: file send rejected synchronously');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  var badFileSeen = false;
  for (var i = 0; i < 40; i++) {
    final hit = core.getTransfers().where((t) => t.id == badFileId);
    if (hit.isNotEmpty && hit.first.status == 'error') {
      badFileSeen = true;
      break;
    }
    await Future.delayed(const Duration(milliseconds: 100));
  }
  if (!badFileSeen) {
    stdout.writeln('E2E FAIL: missing-peer file error transfer not recorded');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  // ---- scenario 6: chat room text + reliable room file ----
  if (peer.room != 'shuttle') {
    stdout.writeln('E2E FAIL: peer room not advertised: ${peer.room}');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final roomTextId = core.sendRoomText('shuttle', 'hello room 中文');
  if (roomTextId == null) {
    stdout.writeln('E2E FAIL: room text rejected');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final roomTextFile = File('$dirA/received_room_text.txt');
  var roomTextOk = false;
  for (var i = 0; i < 60; i++) {
    if (roomTextFile.existsSync() &&
        roomTextFile.readAsStringSync() == 'shuttle|hello room 中文') {
      roomTextOk = true;
      break;
    }
    await Future.delayed(const Duration(milliseconds: 100));
  }
  if (!roomTextOk) {
    stdout.writeln('E2E FAIL: room text not received intact');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final roomFile = File('$dirB/roomfile.bin');
  final roomBytes = List<int>.generate(100000, (i) => (i * 13 + 3) % 256);
  roomFile.writeAsBytesSync(roomBytes);
  final roomMsgId = core.sendRoomFiles('shuttle', [roomFile.path]);
  if (roomMsgId == null) {
    stdout.writeln('E2E FAIL: room file rejected');
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  var roomFileOk = false;
  for (var i = 0; i < 200; i++) {
    final related = core
        .getTransfers()
        .where((t) => t.roomMsgId == roomMsgId)
        .toList();
    if (related.isNotEmpty && related.every((t) => t.isDone)) {
      roomFileOk = related.every((t) => t.room == 'shuttle');
      break;
    }
    if (related.any((t) => t.isError)) {
      stdout.writeln(
        'E2E FAIL: room file error: ${related.map((t) => t.error).toList()}',
      );
      proc.kill(ProcessSignal.sigkill);
      exit(1);
    }
    await Future.delayed(const Duration(milliseconds: 100));
  }
  final roomOut = File('$dirA/dl/roomfile.bin');
  if (!roomFileOk ||
      !roomOut.existsSync() ||
      roomOut.lengthSync() != roomBytes.length) {
    stdout.writeln('E2E FAIL: room file not delivered');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }
  final gotRoom = roomOut.readAsBytesSync();
  for (var i = 0; i < roomBytes.length; i++) {
    if (gotRoom[i] != roomBytes[i]) {
      stdout.writeln('E2E FAIL: room file mismatch at $i');
      proc.kill(ProcessSignal.sigkill);
      exit(1);
    }
  }

  // ---- scenario 7: deletion propagates to online room members ----
  core.deleteRoomMessage('shuttle', roomTextId);
  core.deleteRoomMessage('shuttle', roomMsgId);
  final deletedFile = File('$dirA/deleted_room_msgs.txt');
  var deletedOk = false;
  for (var i = 0; i < 60; i++) {
    if (deletedFile.existsSync()) {
      final lines = deletedFile
          .readAsStringSync()
          .split('\n')
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.contains('shuttle|$roomTextId') &&
          lines.contains('shuttle|$roomMsgId')) {
        deletedOk = true;
        break;
      }
    }
    await Future.delayed(const Duration(milliseconds: 100));
  }
  if (!deletedOk) {
    stdout.writeln('E2E FAIL: room delete not propagated');
    _dumpReceiverLog(dirA);
    proc.kill(ProcessSignal.sigkill);
    exit(1);
  }

  stdout.writeln('E2E PASS: edge cases + chat room + delete sync verified');
  proc.kill(ProcessSignal.sigkill);
  exit(0);
}

Future<bool> _waitDone(ShuttleCore core, String id) async {
  for (var i = 0; i < 160; i++) {
    final t = core.getTransfers().where((x) => x.id == id);
    if (t.isNotEmpty) {
      if (t.first.isDone) return true;
      if (t.first.isError) {
        stdout.writeln('  transfer error: ${t.first.error}');
        return false;
      }
    }
    await Future.delayed(const Duration(milliseconds: 250));
  }
  return false;
}
