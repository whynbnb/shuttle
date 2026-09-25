import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shuttle/bridge/models.dart';
import 'package:shuttle/l10n/app_localizations.dart';
import 'package:shuttle/state/app_state.dart';
import 'package:shuttle/ui/settings_sheet.dart';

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

  testWidgets('settings sheet can be closed with the close button', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();

    await tester.pumpWidget(MaterialApp(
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
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsNothing);
  });

  testWidgets('settings sheet can be dismissed by tapping the scrim', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState();

    await tester.pumpWidget(MaterialApp(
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
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close), findsNothing);
  });
}
