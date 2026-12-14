import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/bridge/shuttle_core.dart';

/// Worker for tool/e2e_reconnect.dart.
/// Args: role(sender|receiver) dataDir downloadDir tcpPort discoveryPort mode(first|restart) [sourcePath]
Future<void> main(List<String> args) async {
  final role = args[0];
  final dataDir = args[1];
  final downloadDir = args[2];
  final tcpPort = int.parse(args[3]);
  final discoveryPort = int.parse(args[4]);
  final mode = args[5];
  final sourcePath = args.length > 6 ? args[6] : '';

  Directory(dataDir).createSync(recursive: true);
  Directory(downloadDir).createSync(recursive: true);
  final stateFile = File('$dataDir/${role}_state.json');
  final readyFile = File('$dataDir/${role}_ready.txt');
  final doneFile = File('$dataDir/${role}_done.txt');

  final core = ShuttleCore.load();
  var sentRoomFile = false;
  var recordedFirstActive = false;

  void writeJson(File f, Object value) {
    try {
      f.writeAsStringSync(jsonEncode(value), flush: true);
    } catch (_) {}
  }

  core.events.listen((e) {
    if (e['type'] == 'transfer') {
      final t = Map<String, dynamic>.from(e['transfer'] as Map);
      if ((t['room'] as String? ?? '').isEmpty) return;
      writeJson(stateFile, t);
      final status = t['status'] as String? ?? '';
      final direction = t['direction'] as String? ?? '';
      if (role == 'receiver' && direction == 'receive' && status == 'done') {
        try {
          doneFile.writeAsStringSync(
            '${t['id']}|${t['room_msg_id']}',
            flush: true,
          );
        } catch (_) {}
      }
      if (role == 'sender' && direction == 'send') {
        if (mode == 'restart' && !recordedFirstActive && status == 'active') {
          recordedFirstActive = true;
          try {
            File('$dataDir/sender_first_active_done.txt')
                .writeAsStringSync('${t['done_bytes'] ?? 0}');
          } catch (_) {}
        }
        if (status == 'done') {
          try {
            doneFile.writeAsStringSync(
              '${t['id']}|${t['room_msg_id']}',
              flush: true,
            );
          } catch (_) {}
        }
      }
    } else if (e['type'] == 'log') {
      stdout.writeln('[$role] ${e['level']}: ${e['message']}');
    }
  });

  final res = core.start(
    CoreConfig(
      deviceName: role == 'sender' ? 'Reconnect-Sender' : 'Reconnect-Receiver',
      downloadDir: downloadDir,
      tcpPort: tcpPort,
      discoveryPort: discoveryPort,
      dataDir: dataDir,
      platform: 'linux',
      room: 'shuttle',
      scanMode: 'always',
      autoAccept: true,
    ),
  );
  if (res['ok'] != true) {
    stderr.writeln('[$role] start failed: $res');
    exit(1);
  }
  try {
    readyFile.writeAsStringSync(res['deviceId']?.toString() ?? '', flush: true);
  } catch (_) {}

  if (role == 'sender' && mode == 'first') {
    // Wait until the receiver is online in the room before starting the send.
    PeerInfo? target;
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(deadline)) {
      final matches = core
          .getPeers()
          .where(
            (p) => p.online && p.room == 'shuttle' && p.id != res['deviceId'],
          )
          .toList();
      if (matches.isNotEmpty) {
        target = matches.first;
        break;
      }
      core.scanNow();
      await Future.delayed(const Duration(milliseconds: 200));
    }
    if (target == null) {
      stderr.writeln('[sender] no online receiver in room');
      exit(2);
    }
    if (!sentRoomFile) {
      sentRoomFile = true;
      final msgId = core.sendRoomFiles('shuttle', [sourcePath]);
      if (msgId == null) {
        stderr.writeln('[sender] sendRoomFiles failed');
        exit(3);
      }
      try {
        File('$dataDir/sender_msg.txt').writeAsStringSync(msgId);
      } catch (_) {}
      stdout.writeln('[sender] queued room file msg=$msgId');
    }
  }

  await Future.delayed(const Duration(seconds: 120));
  exit(0);
}
