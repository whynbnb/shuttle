import 'dart:async';
import 'dart:io';

import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/bridge/shuttle_core.dart';

/// Receiver side of the end-to-end test. Started by tool/e2e.dart.
Future<void> main(List<String> args) async {
  final dir = args[0];
  final tcp = int.parse(args[1]);
  final disc = int.parse(args[2]);
  final dl = Directory('$dir/dl')..createSync(recursive: true);

  final core = ShuttleCore.load();
  final logFile = File('$dir/log.txt');
  void log(String s) {
    logFile.writeAsStringSync('$s\n', mode: FileMode.append, flush: true);
  }

  log('worker boot pid=$pid');
  Timer.periodic(const Duration(seconds: 1), (_) => log('heartbeat'));

  core.events.listen((e) {
    log('event ${e['type']}');
    if (e['type'] != 'peers') {
      log('  detail ${e['message'] ?? e['transfer']?['status'] ?? ''}');
    }
    if (e['type'] == 'log') {
      stdout.writeln('receiver log: ${e['message']}');
    }
    if (e['type'] == 'text') {
      final t = e['text'] as Map<String, dynamic>;
      if (t['direction'] == 'receive') {
        final room = t['room'] as String? ?? '';
        if (room.isNotEmpty) {
          File('$dir/received_room_text.txt')
              .writeAsStringSync('$room|${t['text'] ?? ''}');
          stdout.writeln('receiver got room text');
        } else {
          File('$dir/received_text.txt')
              .writeAsStringSync(t['text'] as String? ?? '');
          stdout.writeln('receiver got text');
        }
      }
    }
    if (e['type'] == 'transfer') {
      final t = e['transfer'] as Map<String, dynamic>;
      if (t['direction'] == 'receive' &&
          (t['status'] == 'done' || t['status'] == 'error')) {
        File('$dir/status.txt')
            .writeAsStringSync('${t['status']}|${t['error'] ?? ''}');
        stdout.writeln('receiver transfer ${t['status']}');
      }
    }
    if (e['type'] == 'room_delete') {
      File('$dir/deleted_room_msgs.txt').writeAsStringSync(
        '${e['room']}|${e['id']}\n',
        mode: FileMode.append,
        flush: true,
      );
      stdout.writeln('receiver got room delete');
    }
  });

  final res = core.start(
    CoreConfig(
      deviceName: 'E2E-Receiver',
      downloadDir: dl.path,
      tcpPort: tcp,
      discoveryPort: disc,
      dataDir: dir,
      platform: 'linux',
    ),
  );
  File('$dir/id.txt').writeAsStringSync(res['deviceId']?.toString() ?? '');
  stdout.writeln('receiver started id=${res['deviceId']}');

  await Future.delayed(const Duration(seconds: 90));
  exit(0);
}
