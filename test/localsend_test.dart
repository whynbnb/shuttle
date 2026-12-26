import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shuttle/bridge/localsend_core.dart';
import 'package:shuttle/l10n/app_localizations.dart';
import 'package:shuttle/state/localsend_controller.dart';
import 'package:shuttle/ui/localsend_page.dart';

class _FakeLocalSendBackend implements LocalSendBackend {
  bool opened = false;
  bool closed = false;
  Map<String, dynamic> lastOpenConfig = const {};
  Map<String, dynamic>? sentPeer;
  List<String>? sentPaths;
  String? respondedId;
  bool? respondedAccept;
  String? addedAddress;
  late Map<String, dynamic> snapshot;

  _FakeLocalSendBackend() {
    snapshot = {
      'ok': true,
      'running': true,
      'alias': 'Test Laptop',
      'fingerprint': 'a' * 64,
      'port': 53317,
      'downloadDir': '/tmp/localsend-downloads',
      'peers': [
        {
          'fingerprint': 'peer-fp',
          'alias': 'Phone',
          'deviceModel': 'Pixel',
          'deviceType': 'mobile',
          'address': '192.168.1.20',
          'port': 53317,
          'protocol': 'https',
          'download': false,
          'lastSeen': 1,
        },
      ],
      'incoming': null,
      'transfers': <Map<String, dynamic>>[],
    };
  }

  @override
  Map<String, dynamic> open(Map<String, dynamic> config) {
    opened = true;
    lastOpenConfig = Map<String, dynamic>.from(config);
    return {
      'ok': true,
      'running': true,
      'alias': config['alias'],
      'fingerprint': 'a' * 64,
      'port': 53317,
      'downloadDir': config['downloadDir'],
    };
  }

  @override
  void close() => closed = true;

  @override
  Map<String, dynamic> poll() => snapshot;

  @override
  Map<String, dynamic> send(String peer, List<String> paths) {
    sentPeer = {'peer': peer};
    sentPaths = paths;
    return {'ok': true};
  }

  @override
  Map<String, dynamic> respond(String requestId, bool accept) {
    respondedId = requestId;
    respondedAccept = accept;
    return {'ok': true};
  }

  @override
  Map<String, dynamic> cancel(String id) => {'ok': true};

  @override
  Map<String, dynamic> addPeer(String address, {int? port}) {
    addedAddress = address;
    return {'ok': true};
  }
}

LocalSendConfig _config() => const LocalSendConfig(
  alias: 'Test Laptop',
  dataDir: '/tmp/shuttle-data',
  downloadDir: '/tmp/localsend-downloads',
  platform: 'macos',
  deviceType: 'desktop',
  deviceModel: 'macOS',
);

Widget _wrap(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: child,
);

void main() {
  testWidgets(
    'LocalSend page starts, receives and closes its isolated backend',
    (tester) async {
      final backend = _FakeLocalSendBackend();
      await tester.pumpWidget(
        _wrap(
          LocalSendCompatPage(config: _config(), backendFactory: () => backend),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(backend.opened, isTrue);
      expect(backend.lastOpenConfig['alias'], 'Test Laptop');
      expect(find.text('LocalSend compatibility'), findsOneWidget);
      expect(find.textContaining('Isolated LocalSend v2'), findsOneWidget);
      expect(find.text('a' * 64), findsOneWidget);
      expect(find.text('Phone'), findsOneWidget);
      expect(find.text('Pixel · 192.168.1.20:53317'), findsOneWidget);

      // Manual address entry forwards to the native backend.
      await tester.tap(find.byTooltip('Add by address'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '192.168.1.30');
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(backend.addedAddress, '192.168.1.30');

      // Incoming request becomes visible on poll and can be accepted.
      backend.snapshot['incoming'] = {
        'requestId': 'req-1',
        'alias': 'Tablet',
        'deviceModel': 'iPad',
        'deviceType': 'mobile',
        'fingerprint': 'peer-fp2',
        'files': [
          {
            'id': 'f1',
            'fileName': 'photo.jpg',
            'size': 2048,
            'fileType': 'image/jpeg',
          },
        ],
        'totalSize': 2048,
        'createdAt': 1,
      };
      backend.snapshot['transfers'] = [
        {
          'id': 't1',
          'direction': 'receive',
          'peerAlias': 'Tablet',
          'fileName': 'photo.jpg',
          'size': 2048,
          'done': 2048,
          'status': 'completed',
          'error': null,
          'path': '/tmp/localsend-downloads/photo.jpg',
          'updatedAt': 2,
        },
      ];
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text('Incoming LocalSend request'), findsOneWidget);
      expect(
        find.textContaining('Tablet wants to send 1 file(s)'),
        findsOneWidget,
      );
      expect(find.text('Received from Tablet'), findsOneWidget);

      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(backend.respondedId, 'req-1');
      expect(backend.respondedAccept, isTrue);

      // Popping/replacing the page closes the native LocalSend core completely.
      await tester.pumpWidget(_wrap(const SizedBox.shrink()));
      await tester.pump();
      expect(backend.closed, isTrue);
    },
  );

  testWidgets('LocalSend page adapts to a narrow phone layout', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final backend = _FakeLocalSendBackend();
    backend.snapshot['incoming'] = {
      'requestId': 'req-phone',
      'alias': 'Very Long LocalSend Device Name',
      'deviceModel': 'A Model With A Long Name',
      'deviceType': 'mobile',
      'fingerprint': 'peer-fp3',
      'files': [
        {
          'id': 'f1',
          'fileName': 'a-rather-long-file-name-for-testing.pdf',
          'size': 1048576,
          'fileType': 'application/pdf',
        },
      ],
      'totalSize': 1048576,
      'createdAt': 1,
    };
    backend.snapshot['transfers'] = [
      {
        'id': 't1',
        'direction': 'send',
        'peerAlias': 'Very Long LocalSend Device Name',
        'fileName': 'another-very-long-file-name-for-overflow-testing.zip',
        'size': 4096,
        'done': 1024,
        'status': 'active',
        'error': null,
        'path': '',
        'updatedAt': 2,
      },
    ];
    await tester.pumpWidget(
      _wrap(
        LocalSendCompatPage(config: _config(), backendFactory: () => backend),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.text('LocalSend compatibility'), findsOneWidget);
    expect(find.text('Incoming LocalSend request'), findsOneWidget);
    expect(find.byTooltip('Send files to Phone'), findsOneWidget);
    await tester.pumpWidget(_wrap(const SizedBox.shrink()));
    await tester.pump();
    expect(backend.closed, isTrue);
  });

  testWidgets('LocalSend page shows backend startup errors with retry', (
    tester,
  ) async {
    // Use a dedicated fake with a failing open implementation.
    await tester.pumpWidget(
      _wrap(
        LocalSendCompatPage(
          config: _config(),
          backendFactory: () => _FailingBackend(),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.text('Could not start LocalSend compatibility'),
      findsOneWidget,
    );
    expect(find.text('port in use'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });
}

class _FailingBackend implements LocalSendBackend {
  bool closed = false;

  @override
  void close() => closed = true;
  @override
  Map<String, dynamic> addPeer(String address, {int? port}) => {'ok': false};
  @override
  Map<String, dynamic> cancel(String id) => {'ok': false};
  @override
  Map<String, dynamic> open(Map<String, dynamic> config) => {
    'ok': false,
    'error': 'port in use',
  };
  @override
  Map<String, dynamic> poll() => {'ok': true, 'running': false};
  @override
  Map<String, dynamic> respond(String requestId, bool accept) => {'ok': false};
  @override
  Map<String, dynamic> send(String peer, List<String> paths) => {'ok': false};
}
