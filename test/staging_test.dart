import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shuttle/l10n/app_localizations.dart';
import 'package:shuttle/state/app_state.dart';
import 'package:shuttle/ui/staging_panel.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('shuttle_staging_test_');
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  test(
    'stagePaths dedupes, measures folders and ignores missing paths',
    () async {
      final file = File('${temp.path}/report.txt')..writeAsStringSync('hello');
      final dir = Directory('${temp.path}/photos')..createSync();
      File('${dir.path}/a.bin').writeAsBytesSync([1, 2, 3, 4]);
      Directory('${dir.path}/nested').createSync();
      File('${dir.path}/nested/b.bin').writeAsBytesSync([5, 6]);

      final state = AppState();
      final added = await state.stagePaths([
        file.path,
        file.path,
        dir.path,
        '${temp.path}/missing.txt',
      ]);
      expect(added, 2);
      expect(state.stagedItems.length, 2);
      expect(state.stagedItems.first.name, 'report.txt');
      expect(state.stagedItems.first.size, 5);
      expect(state.stagedItems.first.isDirectory, isFalse);
      expect(state.stagedItems.last.name, 'photos');
      expect(state.stagedItems.last.isDirectory, isTrue);
      expect(state.stagedItems.last.size, 6);
      expect(state.stagedTotalBytes, 11);
      expect(state.stagedPaths, [file.path, dir.path]);

      expect(await state.stagePaths([file.path]), 0);

      state.removeStagedItem(file.path);
      expect(state.stagedPaths, [dir.path]);
      state.clearStagedItems();
      expect(state.stagedItems, isEmpty);
    },
  );

  testWidgets('staging area shows empty drop zone and staged files', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final file = File('${temp.path}/design.zip')
      ..writeAsBytesSync(List.filled(2048, 1));
    final state = AppState()
      ..ready = true
      ..running = true;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (context, _) =>
                SingleChildScrollView(child: StagingArea(state: state)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Staging area'), findsOneWidget);
    expect(find.text('Drop files or folders here'), findsOneWidget);
    expect(find.text('Add files'), findsOneWidget);

    await tester.runAsync(() => state.stagePaths([file.path]));
    await tester.pump();
    expect(find.text('Drop files or folders here'), findsNothing);
    expect(find.text('design.zip'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(find.text('Send to device…'), findsOneWidget);
    expect(find.text('Send to chat room'), findsOneWidget);

    await tester.tap(find.byTooltip('Remove'));
    await tester.pump();
    expect(find.text('design.zip'), findsNothing);
    expect(find.text('Drop files or folders here'), findsOneWidget);
  });
}
