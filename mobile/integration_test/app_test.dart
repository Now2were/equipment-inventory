import 'dart:io';

import 'package:equipment_mobile/main.dart';
import 'package:equipment_mobile/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android: references, asset, movement, inventory, CSV and persistence',
    (tester) async {
      final dir = await getDatabasesPath();
      final file = '$dir/integration.sqlite';
      await deleteDatabase(file);
      var store = await InventoryStore.open(path: file);
      await tester.pumpWidget(InventoryApp(store: store));
      await tester.pumpAndSettle();
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();
      Future<void> shot(String name) async {
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 400)),
        );
        await tester.pumpAndSettle();
        final bytes = await binding.takeScreenshot(name);
        final folder = Directory('$dir/qa');
        await folder.create(recursive: true);
        await File('${folder.path}/$name.png').writeAsBytes(bytes);
      }

      Future<void> tapKey(String key) async {
        final finder = find.byKey(ValueKey(key));
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 350)),
        );
        await tester.pumpAndSettle();
      }

      Future<void> input(String key, String text) async {
        final finder = find.byKey(ValueKey('field-$key'));
        await tester.scrollUntilVisible(
          finder,
          150,
          scrollable: find
              .descendant(
                of: find.byType(Editor),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.ensureVisible(finder);
        await tester.enterText(finder, text);
        await tester.pumpAndSettle();
      }

      await shot('01-equipment');
      await tester.enterText(find.byKey(const ValueKey('search')), 'ИНВ-004');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('asset-ИНВ-004')), findsOneWidget);
      expect(find.byKey(const ValueKey('asset-ИНВ-001')), findsNothing);
      await tester.tap(find.text('История').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Техника').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('search')))
            .controller!
            .text,
        'ИНВ-004',
      );
      expect(find.byKey(const ValueKey('asset-ИНВ-004')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('search')), '');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Справочники').last);
      await tester.pumpAndSettle();
      await tapKey('add-reference');
      await input('code', '305');
      await input('title', 'Аудитория');
      await tapKey('form-save');
      expect(
        (await store.references('rooms')).any((r) => r['code'] == '305'),
        isTrue,
      );
      await shot('02-references');
      await tester.tap(find.text('Техника').last);
      await tester.pumpAndSettle();
      await tapKey('add-equipment');
      await input('number', 'МОБ-001');
      await input('cost', '74990,50');
      await shot('03-new-asset');
      await tapKey('form-save');
      expect(
        (await store.assets(search: 'МОБ-001')).single['cost_kopecks'],
        7499050,
      );
      await tapKey('add-equipment');
      await input('number', 'МОБ-001');
      await tapKey('form-save');
      expect(find.byKey(const ValueKey('form-error')), findsOneWidget);
      await shot('04-validation');
      await tester.tap(find.byTooltip('Отмена'));
      await tester.pumpAndSettle();
      await tapKey('move-ИНВ-001');
      await tapKey('field-room');
      await tester.tap(find.text('201 · Мастерская').last);
      await tester.pumpAndSettle();
      await input('note', 'Проверка мобильной версии');
      await tapKey('form-save');
      expect((await store.assets(search: 'ИНВ-001')).single['room'], '201');
      await tester.tap(find.text('История').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Проверка мобильной версии'), findsOneWidget);
      await shot('05-history');
      await tester.tap(find.text('Проверки').last);
      await tester.pumpAndSettle();
      await tapKey('new-check');
      await input('title', 'Мобильная проверка');
      await tapKey('form-save');
      final id = (await store.inventories()).first['id'] as int;
      await tapKey('check-$id');
      await tapKey('close-check');
      expect(find.textContaining('Остались непроверенные'), findsOneWidget);
      await tapKey('found-ИНВ-001');
      await tapKey('field-room');
      await tester.tap(find.text('101 · Лаборатория А').last);
      await tester.pumpAndSettle();
      await tapKey('field-condition');
      await tester.tap(find.text('В ремонте').last);
      await tester.pumpAndSettle();
      await shot('06-observation');
      await tapKey('form-save');
      expect(find.text('Кабинет и состояние'), findsOneWidget);
      await tapKey('missing-ИНВ-002');
      for (final row in await store.report(id)) {
        if (row['presence'] == 'unchecked') {
          await store.mark(
            id,
            row['asset_id'] as int,
            room: row['expected_room_id'] as int,
            condition: row['expected_condition'] as String,
          );
        }
      }
      // Reload the actual screen after preparing the remaining independent rows.
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapKey('check-$id');
      await shot('07-inventory');
      await tapKey('close-check');
      await tapKey('confirm-close');
      expect(find.text('Проверка завершена'), findsOneWidget);
      expect(find.byKey(const ValueKey('close-check')), findsNothing);
      await shot('08-closed');
      await tapKey('export-csv');
      expect(find.text('Результаты CSV'), findsOneWidget);
      await shot('09-csv');
      await File('$dir/qa/results.csv').writeAsString(await store.csv(id));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await store.db.close();
      store = await InventoryStore.open(path: file);
      expect(
        (await store.assets(search: 'МОБ-001')).single['cost_kopecks'],
        7499050,
      );
      expect((await store.inventories()).first['status'], 'closed');
      await tester.pumpWidget(InventoryApp(store: store));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await shot('10-reopened');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await store.db.close();
    },
  );
}
