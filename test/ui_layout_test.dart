import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/l10n/app_localizations.dart';
import 'package:shuttle/state/app_state.dart';
import 'package:shuttle/ui/home_page.dart';

AppState _populatedState() {
  final state = AppState()
    ..ready = true
    ..running = true
    ..deviceId = '9f328a30-1b55-4572-aeb3-939b98d496aa'
    ..deviceName = 'Studio Laptop'
    ..room = 'shuttle'
    ..scanning = false
    ..scanTimedOut = false
    ..downloadDir = '/tmp';
  state.peers.addAll([
    PeerInfo(
      id: 'peer-1',
      name: 'Pixel 9 Pro',
      platform: 'android',
      tcpPort: 53319,
      addresses: const ['192.168.1.24', '10.0.0.24'],
      lastSeen: 1,
      online: true,
      room: 'shuttle',
      capabilities: const ['text', 'room', 'folder'],
    ),
    PeerInfo(
      id: 'peer-2',
      name: 'Living Room Mac mini',
      platform: 'macos',
      tcpPort: 53319,
      addresses: const ['192.168.1.31'],
      lastSeen: 1,
      online: false,
    ),
  ]);
  state.transfers.addAll([
    TransferInfo(
      id: 't1',
      direction: 'send',
      peerId: 'peer-1',
      peerName: 'Pixel 9 Pro',
      status: 'active',
      totalBytes: 200 * 1024 * 1024,
      doneBytes: 80 * 1024 * 1024,
      speed: 12 * 1024 * 1024,
      files: [
        TransferFileInfo(
          id: 0,
          name: 'Design-review.zip',
          size: 200 * 1024 * 1024,
          done: 80 * 1024 * 1024,
          path: '/tmp/Design-review.zip',
          status: 'active',
        ),
      ],
      error: null,
      startedAt: 1700000000000,
      finishedAt: 0,
      room: '',
      roomMsgId: '',
    ),
    TransferInfo(
      id: 't2',
      direction: 'receive',
      peerId: 'peer-2',
      peerName: 'Living Room Mac mini',
      status: 'done',
      totalBytes: 12 * 1024 * 1024,
      doneBytes: 12 * 1024 * 1024,
      speed: 0,
      files: [
        TransferFileInfo(
          id: 0,
          name: 'photo.jpg',
          size: 12 * 1024 * 1024,
          done: 12 * 1024 * 1024,
          path: '/tmp/photo.jpg',
          status: 'done',
        ),
      ],
      error: null,
      startedAt: 1700000000000,
      finishedAt: 1700000005000,
      room: '',
      roomMsgId: '',
    ),
  ]);
  state.texts.addAll([
    TextInfo(
      id: 'x1',
      direction: 'send',
      peerId: 'peer-1',
      peerName: 'Pixel 9 Pro',
      status: 'sent',
      text: 'Design review at 4pm — bring the new mockups.',
      error: null,
      at: 1700000000000,
    ),
    TextInfo(
      id: 'x2',
      direction: 'receive',
      peerId: 'peer-2',
      peerName: 'Living Room Mac mini',
      status: 'received',
      text: '收到，等会儿见。',
      error: null,
      at: 1700000005000,
    ),
  ]);
  state.roomMessages.addAll([
    RoomMessage(
      id: 'm1',
      room: 'shuttle',
      kind: 'text',
      direction: 'receive',
      senderId: 'peer-1',
      senderName: 'Pixel 9 Pro',
      text: 'Hello everyone! Sending the new design draft now.',
      status: 'received',
      at: 1700000000000,
    ),
    RoomMessage(
      id: 'm2',
      room: 'shuttle',
      kind: 'text',
      direction: 'send',
      senderId: 'me',
      senderName: 'Studio Laptop',
      text: '收到，我看看。',
      status: 'sent',
      at: 1700000005000,
    ),
    RoomMessage(
      id: 'm3',
      room: 'shuttle',
      kind: 'file',
      direction: 'send',
      senderId: 'me',
      senderName: 'Studio Laptop',
      files: [RoomFileInfo(name: 'Design-review.zip', size: 5 * 1024 * 1024)],
      status: 'done',
      at: 1700000010000,
    ),
    RoomMessage(
      id: 'm4',
      room: 'shuttle',
      kind: 'text',
      direction: 'send',
      senderId: 'me',
      senderName: 'Studio Laptop',
      text: 'Let me know when the transfer finishes on your side.',
      status: 'sent',
      at: 1700000015000,
    ),
  ]);
  return state;
}

Widget _app(AppState state) {
  return ChangeNotifierProvider<AppState>.value(
    value: state,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const HomePage(),
    ),
  );
}

void _setSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('phone layout uses bottom navigation and populated pages', (
    tester,
  ) async {
    _setSurface(tester, const Size(411, 891));
    final state = _populatedState();
    await tester.pumpWidget(_app(state));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Studio Laptop'), findsOneWidget);
    expect(find.text('Staging area'), findsOneWidget);
    expect(find.text('Pixel 9 Pro'), findsOneWidget);

    await tester.tap(find.text('Transfers'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('To Pixel 9 Pro'), findsOneWidget);

    await tester.tap(find.text('Text'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('Design review at 4pm — bring the new mockups.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Chat room'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('Hello everyone! Sending the new design draft now.'),
      findsOneWidget,
    );
    expect(find.text('shuttle'), findsWidgets);
  });

  testWidgets('tablet and desktop layout use a sidebar and multi-column grid', (
    tester,
  ) async {
    _setSurface(tester, const Size(1280, 800));
    final state = _populatedState();
    await tester.pumpWidget(_app(state));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Devices'), findsOneWidget);
    expect(find.text('Staging area'), findsOneWidget);
    expect(find.text('Transfers'), findsOneWidget);
    expect(find.text('Text'), findsOneWidget);
    expect(find.text('Chat room'), findsOneWidget);

    // Both device cards fit side by side in the wider layout.
    final first = tester.getTopLeft(find.text('Pixel 9 Pro'));
    final second = tester.getTopLeft(find.text('Living Room Mac mini'));
    expect((first.dy - second.dy).abs(), lessThan(8));

    await tester.tap(find.text('Chat room').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('Hello everyone! Sending the new design draft now.'),
      findsOneWidget,
    );
    expect(find.text('1 online in room'), findsOneWidget);
  });

  testWidgets('medium desktop width uses compact rail without overflow', (
    tester,
  ) async {
    _setSurface(tester, const Size(800, 600));
    final state = _populatedState();
    await tester.pumpWidget(_app(state));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('Studio Laptop'), findsOneWidget);
    expect(find.byTooltip('About'), findsOneWidget);
    await tester.tap(find.byTooltip('Transfers'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('To Pixel 9 Pro'), findsOneWidget);
  });
}
