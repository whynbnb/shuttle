import 'package:flutter_test/flutter_test.dart';
import 'package:shuttle/bridge/models.dart';

void main() {
  test('formatBytes renders human readable sizes', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1024), '1.0 KB');
    expect(formatBytes(1024 * 1024), '1.0 MB');
    expect(formatBytes(3 * 1024 * 1024 * 1024), '3.0 GB');
  });

  test('TransferInfo progress is bounded', () {
    final t = TransferInfo(
      id: 'x',
      direction: 'send',
      peerId: 'p',
      peerName: 'Peer',
      status: 'active',
      totalBytes: 100,
      doneBytes: 250,
      speed: 0,
      files: const [],
      error: null,
      startedAt: 0,
      finishedAt: 0,
    );
    expect(t.progress, 1.0);
    expect(t.isSend, true);
  });

  test('PeerInfo parses core JSON', () {
    final p = PeerInfo.fromJson({
      'id': 'abc',
      'name': 'Laptop',
      'platform': 'macos',
      'tcp_port': 53319,
      'addresses': ['192.168.1.5'],
      'last_seen': 1,
      'online': true,
    });
    expect(p.name, 'Laptop');
    expect(p.addresses.single, '192.168.1.5');
    expect(p.online, true);
  });
}
