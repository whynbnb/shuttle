import 'dart:io';

import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/bridge/shuttle_core.dart';

/// Sends a file to an already-running receiver (by id) for debugging.
Future<void> main(List<String> args) async {
  final recvId = args[0];
  final payload = args[1];
  final dir = '${Directory.systemTemp.path}/shuttle_sendonly';
  Directory(dir).createSync(recursive: true);
  File('$dir/peers.json').writeAsStringSync(
      '[{"id":"x","name":"r","platform":"linux","tcp_port":53322,'
      '"discovery_port":53318,"addresses":["127.0.0.1"]}]');

  final core = ShuttleCore.load();
  core.events.listen((e) {
    if (e['type'] != 'peers') {
      stdout.writeln('[send] ${e['type']}: ${e['message'] ?? ''}');
    }
  });
  core.start(CoreConfig(
    deviceName: 'E2E-Sender',
    downloadDir: dir,
    tcpPort: 53321,
    discoveryPort: 53318,
    dataDir: dir,
    platform: 'linux',
  ));

  PeerInfo? peer;
  for (var i = 0; i < 40; i++) {
    final m = core.getPeers().where((p) => p.id == recvId && p.online);
    if (m.isNotEmpty) {
      peer = m.first;
      break;
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
  if (peer == null) {
    stdout.writeln('no peer found');
    exit(1);
  }
  final id = core.send(peer.id, [payload]);
  for (var i = 0; i < 120; i++) {
    final t = core.getTransfers().where((x) => x.id == id);
    if (t.isNotEmpty && (t.first.isDone || t.first.isError)) {
      stdout.writeln('transfer ${t.first.status} ${t.first.error ?? ''}');
      break;
    }
    await Future.delayed(const Duration(milliseconds: 250));
  }
  await Future.delayed(const Duration(seconds: 3));
  exit(0);
}
