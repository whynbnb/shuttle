import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Automated resilience test:
///   1. Sender queues a large room file, receiver starts downloading.
///   2. Receiver is killed mid-transfer (after resume state was persisted).
///   3. Sender also gets killed while waiting (persistent outbox must survive).
///   4. Both restart; sender resumes the same outbox job and receiver resumes
///      from its persisted chunk bitmap until the file is byte-for-byte equal.
///
/// Run from the project root after building the release core:
///   dart run tool/e2e_reconnect.dart
Future<void> main() async {
  final root = Directory.current.path;
  final tmp = Directory.systemTemp.createTempSync('shuttle_reconnect_');
  final senderData = Directory('${tmp.path}/sender_data')
    ..createSync(recursive: true);
  final receiverData = Directory('${tmp.path}/receiver_data')
    ..createSync(recursive: true);
  final receiverDl = Directory('${tmp.path}/receiver_dl')
    ..createSync(recursive: true);
  final sourceDir = Directory('${tmp.path}/source')
    ..createSync(recursive: true);
  final source = File('${sourceDir.path}/resume_payload.bin');

  const senderTcp = 54331;
  const senderDisc = 54330;
  const receiverTcp = 54333;
  const receiverDisc = 54332;
  final children = <Process>[];

  Future<void> cleanup() async {
    for (final p in children) {
      try {
        p.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }

  void fail(String msg) {
    stdout.writeln('E2E FAIL: $msg');
    cleanup();
    exit(1);
  }

  // 512 MB gives enough time to interrupt mid-transfer while the receiver's
  // first-chunk checkpoint is on disk.
  const totalSize = 512 * 1024 * 1024;
  stdout.writeln('creating 512 MB test payload…');
  {
    final raf = source.openSync(mode: FileMode.write);
    final block = Uint8List(1024 * 1024);
    for (var i = 0; i < block.length; i++) {
      block[i] = (i * 31 + 7) & 0xff;
    }
    for (var n = 0; n < totalSize ~/ block.length; n++) {
      raf.writeFromSync(block);
    }
    raf.closeSync();
  }

  void seedKnownPeer(Directory dataDir, int discPort, int tcpPort) {
    File('${dataDir.path}/peers.json').writeAsStringSync(
      jsonEncode([
        {
          'id': 'seed-other',
          'name': 'Other',
          'platform': 'linux',
          'tcp_port': tcpPort,
          'discovery_port': discPort,
          'addresses': ['127.0.0.1'],
          'room': 'shuttle',
          'capabilities': [],
        },
      ]),
    );
  }

  seedKnownPeer(senderData, receiverDisc, receiverTcp);
  seedKnownPeer(receiverData, senderDisc, senderTcp);

  // Spawn helper that returns the real Process.
  Future<Process> spawnWorker(String role, String mode) async {
    final p = await Process.start('dart', [
      'run',
      'tool/e2e_reconnect_worker.dart',
      role,
      role == 'sender' ? senderData.path : receiverData.path,
      role == 'sender' ? senderData.path : receiverDl.path,
      '${role == 'sender' ? senderTcp : receiverTcp}',
      '${role == 'sender' ? senderDisc : receiverDisc}',
      mode,
      if (role == 'sender') source.path,
    ], workingDirectory: root);
    children.add(p);
    p.stdout.transform(utf8.decoder).listen((s) {
      for (final line in s.split('\n')) {
        if (line.trim().isNotEmpty) stdout.writeln('[$role] $line');
      }
    });
    p.stderr.transform(utf8.decoder).listen((s) {
      for (final line in s.split('\n')) {
        if (line.trim().isNotEmpty) stderr.writeln('[$role!] $line');
      }
    });
    return p;
  }

  Future<Map<String, dynamic>?> readJson(File f) async {
    try {
      if (!f.existsSync()) return null;
      final v = jsonDecode(f.readAsStringSync());
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> waitFor(
    bool Function() check, {
    Duration timeout = const Duration(seconds: 30),
    int intervalMs = 25,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (check()) return true;
      await Future.delayed(Duration(milliseconds: intervalMs));
    }
    return false;
  }

  bool filesEqual(File a, File b) {
    if (a.lengthSync() != b.lengthSync()) return false;
    final ra = a.openSync();
    final rb = b.openSync();
    const chunk = 1024 * 1024;
    final ba = Uint8List(chunk);
    final bb = Uint8List(chunk);
    try {
      while (true) {
        final na = ra.readIntoSync(ba);
        final nb = rb.readIntoSync(bb);
        if (na != nb) return false;
        if (na == 0) return true;
        for (var i = 0; i < na; i++) {
          if (ba[i] != bb[i]) return false;
        }
      }
    } finally {
      ra.closeSync();
      rb.closeSync();
    }
  }

  try {
    stdout.writeln('starting receiver (first run)…');
    var receiverProc = await spawnWorker('receiver', 'first');
    if (!await waitFor(
      () => File('${receiverData.path}/receiver_ready.txt').existsSync(),
    )) {
      fail('receiver did not become ready');
    }

    stdout.writeln('starting sender (first run)…');
    var senderProc = await spawnWorker('sender', 'first');
    if (!await waitFor(
      () => File('${senderData.path}/sender_msg.txt').existsSync(),
      timeout: const Duration(seconds: 30),
    )) {
      fail('sender did not queue room file');
    }

    final resumeDir = Directory('${receiverData.path}/resume');
    final totalChunks = (totalSize / (4 * 1024 * 1024)).ceil();
    int chunksPersisted() {
      if (!resumeDir.existsSync()) return 0;
      var count = 0;
      for (final f in resumeDir.listSync().whereType<File>()) {
        if (!f.path.endsWith('.json')) continue;
        try {
          final raw = jsonDecode(f.readAsStringSync());
          if (raw is Map && raw['files'] is Map) {
            for (final arr in (raw['files'] as Map).values) {
              if (arr is List) {
                for (final b in arr) {
                  if (b == true) count++;
                }
              }
            }
          }
        } catch (_) {}
      }
      return count;
    }

    var interruptedChunks = 0;
    var interrupted = false;
    final killDeadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(killDeadline)) {
      final receiverState = await readJson(
        File('${receiverData.path}/receiver_state.json'),
      );
      if (receiverState != null && receiverState['status'] == 'done') {
        fail('transfer finished before it could be interrupted');
      }
      final chunks = chunksPersisted();
      if (chunks > 0 && chunks < totalChunks) {
        interruptedChunks = chunks;
        interrupted = true;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 3));
    }
    if (!interrupted) fail('could not catch receiver mid-transfer');
    stdout.writeln(
      'killing receiver mid-transfer after $interruptedChunks/$totalChunks chunks…',
    );
    receiverProc.kill(ProcessSignal.sigkill);
    await receiverProc.exitCode;

    final senderStateFile = File('${senderData.path}/sender_state.json');
    final waiting = await waitFor(() {
      final st = senderStateFile.existsSync()
          ? (jsonDecode(senderStateFile.readAsStringSync())
                as Map<String, dynamic>)
          : null;
      return st != null && st['status'] == 'waiting';
    }, timeout: const Duration(seconds: 12));
    if (!waiting) {
      stdout.writeln(
        'WARN: sender did not report waiting before kill; continuing',
      );
    } else {
      stdout.writeln('sender entered waiting state');
    }
    stdout.writeln('killing sender while outbox job is pending…');
    senderProc.kill(ProcessSignal.sigkill);
    await senderProc.exitCode;

    final hasResume =
        resumeDir.existsSync() &&
        resumeDir.listSync().whereType<File>().any(
          (f) => f.path.endsWith('.json'),
        );
    if (!hasResume) fail('receiver did not persist resume bitmap before kill');
    stdout.writeln('resume checkpoint found on disk');

    stdout.writeln('restarting receiver…');
    receiverProc = await spawnWorker('receiver', 'restart');
    if (!await waitFor(
      () => File('${receiverData.path}/receiver_ready.txt').existsSync(),
    )) {
      fail('receiver restart failed');
    }

    stdout.writeln('restarting sender (outbox auto-resume)…');
    senderProc = await spawnWorker('sender', 'restart');

    if (!await waitFor(
      () => File('${receiverData.path}/receiver_done.txt').existsSync(),
      timeout: const Duration(seconds: 60),
    )) {
      fail('resumed transfer did not complete on receiver');
    }
    if (!await waitFor(
      () => File('${senderData.path}/sender_done.txt').existsSync(),
      timeout: const Duration(seconds: 20),
    )) {
      fail('sender did not observe resumed transfer completion');
    }

    final firstActiveDoneFile = File(
      '${senderData.path}/sender_first_active_done.txt',
    );
    final firstActiveDone = firstActiveDoneFile.existsSync()
        ? int.tryParse(firstActiveDoneFile.readAsStringSync().trim()) ?? 0
        : 0;
    if (firstActiveDone <= 0) {
      fail(
        'resumed sender did not start from receiver existing chunks (done=$firstActiveDone)',
      );
    }
    stdout.writeln(
      'sender resumed from $firstActiveDone already-received bytes',
    );

    final received = receiverDl
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last == 'resume_payload.bin')
        .toList();
    if (received.isEmpty) fail('received payload not found');
    if (!filesEqual(source, received.first)) {
      fail('resumed payload differs from source');
    }
    final outboxFile = File('${senderData.path}/room_outbox.json');
    if (outboxFile.existsSync()) {
      final raw = outboxFile.readAsStringSync().trim();
      if (raw.isNotEmpty && raw != '[]') {
        fail('outbox job still present after completion: $raw');
      }
    }
    stdout.writeln('E2E PASS: reconnect + persistent outbox + resume verified');
    receiverProc.kill(ProcessSignal.sigkill);
    senderProc.kill(ProcessSignal.sigkill);
    await cleanup();
    exit(0);
  } catch (e) {
    fail('$e');
  }
}
