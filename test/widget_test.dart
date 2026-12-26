import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/l10n/app_localizations.dart';
import 'package:shuttle/l10n/app_localizations_en.dart';
import 'package:shuttle/l10n/app_localizations_zh.dart';
import 'package:shuttle/pairing.dart';
import 'package:shuttle/state/app_state.dart';
import 'package:shuttle/ui/about_dialog.dart';
import 'package:shuttle/ui/settings_sheet.dart';

void main() {
  test('app display name follows locale', () {
    expect(AppLocalizationsEn().appName, 'Shuttle');
    expect(AppLocalizationsZh().appName, '齐达');
  });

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

  test('device name guards against loopback placeholders', () {
    expect(isUsableDeviceName('Pixel 7'), isTrue);
    expect(isUsableDeviceName('Tom\'s Phone'), isTrue);
    expect(isUsableDeviceName(''), isFalse);
    expect(isUsableDeviceName('   '), isFalse);
    expect(isUsableDeviceName('localhost'), isFalse);
    expect(isUsableDeviceName('LOCALHOST.localdomain'), isFalse);
    expect(isUsableDeviceName('127.0.0.1'), isFalse);
    expect(isUsableDeviceName('::1'), isFalse);
  });

  test('scan mode accepts all tiers and uses platform defaults', () {
    expect(normalizeScanMode(null), 'medium');
    expect(normalizeScanMode(null, platform: 'android'), 'medium');
    expect(normalizeScanMode(null, platform: 'ios'), 'medium');
    expect(normalizeScanMode(null, platform: 'macos'), 'fast');
    expect(normalizeScanMode(null, platform: 'windows'), 'fast');
    expect(normalizeScanMode(null, platform: 'linux'), 'fast');
    expect(normalizeScanMode('unknown', platform: 'macos'), 'fast');
    expect(normalizeScanMode('ALWAYS'), 'always');
    expect(normalizeScanMode('FAST'), 'fast');
    expect(normalizeScanMode(' medium '), 'medium');
    expect(normalizeScanMode(' slow '), 'slow');
  });

  test('PeerInfo parses compatibility fields and tolerates legacy JSON', () {
    final modern = PeerInfo.fromJson({
      'id': 'p1',
      'name': 'Peer',
      'platform': 'linux',
      'tcp_port': 53319,
      'addresses': ['127.0.0.1'],
      'version': 1,
      'capabilities': ['text', 'room_delete', 'future_cap'],
    });
    expect(modern.protocolVersion, 1);
    expect(modern.supportsCapability('text'), isTrue);
    expect(modern.supportsCapability('unknown'), isFalse);

    final legacy = PeerInfo.fromJson({
      'id': 'old',
      'name': 'Old',
      'tcp_port': 53319,
      'addresses': ['127.0.0.1'],
    });
    expect(legacy.protocolVersion, 0);
    expect(legacy.capabilities, isEmpty);
    expect(legacy.room, '');
  });

  test('room message delete updates local history counts', () {
    final state = AppState();
    state.room = 'team';
    final msg = RoomMessage(
      id: 'm1',
      room: 'team',
      kind: 'text',
      direction: 'receive',
      senderId: 'peer',
      senderName: 'Peer',
      text: 'hello',
      status: 'received',
      at: 1,
    );
    state.roomMessages.add(msg);
    expect(state.roomMessageCount, 1);
    state.deleteRoomMessage(msg);
    expect(state.roomMessageCount, 0);
    expect(state.roomUnreadCount, 0);
  });

  test('RoomMessage and CoreConfig preserve chat room fields', () {
    final msg = RoomMessage(
      id: 'm1',
      room: 'team',
      kind: 'file',
      direction: 'send',
      senderId: 'me',
      senderName: 'Laptop',
      files: [RoomFileInfo(name: 'a.txt', size: 12, path: '/tmp/a.txt')],
      status: 'waiting',
      at: 1000,
    );
    final restored = RoomMessage.fromJson(msg.toJson());
    expect(restored.id, 'm1');
    expect(restored.room, 'team');
    expect(restored.kind, 'file');
    expect(restored.files.single.name, 'a.txt');
    expect(restored.status, 'waiting');
    final cfg = CoreConfig(
      deviceName: 'Laptop',
      downloadDir: '/tmp',
      dataDir: '/tmp/data',
      platform: 'macos',
      room: 'team',
    );
    expect(cfg.toJson()['room'], 'team');
    final p = PeerInfo.fromJson({
      'id': 'p',
      'name': 'Phone',
      'platform': 'android',
      'tcp_port': 1,
      'addresses': ['127.0.0.1'],
      'last_seen': 1,
      'online': true,
      'room': 'team',
    });
    expect(p.room, 'team');
  });

  test('TransferInfo survives history JSON roundtrip', () {
    final t = TransferInfo(
      id: 't1',
      direction: 'send',
      peerId: 'p1',
      peerName: 'Peer',
      status: 'error',
      totalBytes: 100,
      doneBytes: 50,
      speed: 0,
      files: [
        TransferFileInfo(
          id: 0,
          name: 'a.txt',
          size: 100,
          done: 50,
          path: '/tmp/a.txt',
          status: 'active',
        ),
      ],
      error: 'connection lost',
      startedAt: 10,
      finishedAt: 20,
      room: 'team',
      roomMsgId: 'm1',
    );
    final restored = TransferInfo.fromJson(t.toJson());
    expect(restored.id, 't1');
    expect(restored.peerName, 'Peer');
    expect(restored.status, 'error');
    expect(restored.error, 'connection lost');
    expect(restored.room, 'team');
    expect(restored.roomMsgId, 'm1');
    expect(restored.files.single.name, 'a.txt');
    expect(restored.files.single.done, 50);
  });

  test('pairing payload roundtrips and validates', () {
    final raw = encodePairingPayload(
      addresses: ['192.168.1.5', '10.0.0.5', '192.168.1.5'],
      port: 53318,
      name: 'Laptop',
      room: 'team',
    );
    final parsed = parsePairingPayload(raw);
    expect(parsed, isNotNull);
    expect(parsed!.addresses, ['192.168.1.5', '10.0.0.5']);
    expect(parsed.port, 53318);
    expect(parsed.name, 'Laptop');
    expect(parsed.room, 'team');
    expect(parsePairingPayload('not json'), isNull);
    expect(
      parsePairingPayload('{"t":"other","v":1,"addresses":["1.2.3.4"]}'),
      isNull,
    );
    expect(
      parsePairingPayload(
        '{"t":"shuttle-pair","v":1,"addresses":[],"port":53318}',
      ),
      isNull,
    );
    expect(
      parsePairingPayload(
        '{"t":"shuttle-pair","v":1,"addresses":["1.2.3.4"],"port":0}',
      ),
      isNull,
    );
    expect(addressWithPort('192.168.1.5', 53318), '192.168.1.5:53318');
    expect(addressWithPort('fe80::1', 53318), '[fe80::1]:53318');
  });

  test('room history export writes a readable text file', () {
    final dir = Directory.systemTemp.createTempSync('shuttle_export_test_');
    final state = AppState()
      ..downloadDir = dir.path
      ..deviceName = 'Laptop'
      ..room = 'team';
    state.roomMessages.addAll([
      RoomMessage(
        id: 'm1',
        room: 'team',
        kind: 'text',
        direction: 'send',
        senderId: 'me',
        senderName: 'Laptop',
        text: 'hello',
        status: 'sent',
        at: 1000,
      ),
      RoomMessage(
        id: 'm2',
        room: 'team',
        kind: 'file',
        direction: 'receive',
        senderId: 'p1',
        senderName: 'Phone',
        files: [RoomFileInfo(name: 'a.txt', size: 12, path: '/tmp/a.txt')],
        status: 'done',
        at: 2000,
      ),
    ]);
    final path = state.exportRoomHistory();
    expect(path, isNotNull);
    final content = File(path!).readAsStringSync();
    expect(content, contains('room: team'));
    expect(content, contains('Laptop: hello'));
    expect(content, contains('hello'));
    expect(content, contains('a.txt (12 B)'));
    dir.deleteSync(recursive: true);
  });

  test('CoreConfig includes trusted devices', () {
    final cfg = CoreConfig(
      deviceName: 'Laptop',
      downloadDir: '/tmp',
      dataDir: '/tmp/data',
      platform: 'macos',
      trustedDevices: const ['peer-1', 'peer-2'],
    );
    final json = cfg.toJson();
    expect(json['trusted_devices'], ['peer-1', 'peer-2']);
    expect(json['organize_by_sender'], false);
    expect(json['max_receive_bytes'], 0);
    final cfg2 = CoreConfig(
      deviceName: 'Laptop',
      downloadDir: '/tmp',
      dataDir: '/tmp/data',
      platform: 'macos',
      organizeBySender: true,
      maxReceiveBytes: 100 * 1024 * 1024,
    );
    expect(cfg2.toJson()['organize_by_sender'], true);
    expect(cfg2.toJson()['max_receive_bytes'], 100 * 1024 * 1024);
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

  testWidgets('settings sheet can be closed with the close button', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showSettingsSheet(context, state),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsOneWidget);
    expect(find.text('About Shuttle'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsNothing);
  });

  testWidgets('about dialog shows version, repository, license and credit', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Shuttle',
      packageName: 'dev.shuttle.shuttle',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showShuttleAboutDialog(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('About Shuttle'), findsOneWidget);
    expect(find.text('Shuttle'), findsWidgets);
    expect(find.text('Version 1.0.0 (1)'), findsOneWidget);
    expect(find.text('GitHub repository'), findsOneWidget);
    expect(find.text('https://github.com/whynbnb/shuttle'), findsOneWidget);
    expect(find.text('GNU General Public License v3.0'), findsOneWidget);
    expect(find.text('Rust core · Flutter UI'), findsOneWidget);
    expect(
      find.text(
        'Vibe-coded with DeepSeek V4.1 Flash 1214 / OpenCode / HITL.',
      ),
      findsOneWidget,
    );
    expect(find.text('Open GitHub'), findsOneWidget);
    expect(find.text('Copy link'), findsOneWidget);
  });

  testWidgets('settings sheet can be dismissed by tapping the scrim', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showSettingsSheet(context, state),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsNothing);
  });
}
