import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:equipment_mobile/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late InventoryStore store;
  setUp(
    () async => store = await InventoryStore.open(
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    ),
  );
  tearDown(() async => store.db.close());

  test('Demo schema, foreign keys and integrity', () async {
    expect(await store.assets(), hasLength(8));
    expect(await store.report(1), hasLength(7));
    expect(
      (await store.db.rawQuery('PRAGMA integrity_check')).single.values.single,
      'ok',
    );
    expect(
      (await store.db.rawQuery('PRAGMA foreign_keys')).single.values.single,
      1,
    );
  });
  test('Money is exact and invalid inputs are rejected', () {
    expect(parseMoney('74 990,50'), 7499050);
    expect(parseMoney('0.01'), 1);
    for (final value in ['-1', 'NaN', '1.001', 'Infinity', '1e4', '']) {
      expect(() => parseMoney(value), throwsA(isA<RuleError>()));
    }
  });
  test('Search by Cyrillic model and type', () async {
    expect(await store.assets(search: 'ноутБУК', kind: 'Laptop'), hasLength(2));
    expect(await store.assets(search: 'ИНВ-004'), hasLength(1));
  });
  test('Duplicate and blank asset numbers are rejected', () async {
    await expectLater(
      store.addAsset('ИНВ-001', 1, 1, 1, 100, 'active'),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      store.addAsset(' ', 1, 1, 1, 100, 'active'),
      throwsA(isA<RuleError>()),
    );
    expect(await store.assets(), hasLength(8));
  });
  test('Negative cost and unknown foreign key are rejected', () async {
    await expectLater(
      store.addAsset('X', 1, 1, 1, -1, 'active'),
      throwsA(isA<RuleError>()),
    );
    await expectLater(
      store.addAsset('X', 999, 1, 1, 1, 'active'),
      throwsA(isA<DatabaseException>()),
    );
  });
  test('Movement updates asset and history atomically', () async {
    await store.move(1, 3, 'На обслуживание');
    expect((await store.assets(search: 'ИНВ-001')).single['room'], '201');
    expect((await store.movements()).first['old_room'], '101');
    expect((await store.movements()).first['new_room'], '201');
  });
  test('Failed movement rolls back both records', () async {
    final before = (await store.movements()).length;
    await expectLater(
      store.move(1, 999, ''),
      throwsA(isA<DatabaseException>()),
    );
    expect((await store.assets(search: 'ИНВ-001')).single['room'], '101');
    expect(await store.movements(), hasLength(before));
  });
  test('Written-off and same-room movements are rejected', () async {
    await expectLater(store.move(8, 1, ''), throwsA(isA<RuleError>()));
    await expectLater(store.move(1, 1, ''), throwsA(isA<RuleError>()));
  });
  test('Snapshot excludes written-off and later-added assets', () async {
    final id = await store.start('Снимок');
    await store.addAsset('NEW', 1, 1, 1, 123, 'active');
    await store.move(1, 3, '');
    final rows = await store.report(id);
    expect(rows, hasLength(7));
    expect(rows.first['expected_room'], '101');
    expect(rows.any((r) => r['inventory_no'] == 'ИНВ-008'), false);
  });
  test('Observation preserves the asset and finds both differences', () async {
    await store.mark(1, 1, room: 3, condition: 'repair');
    expect((await store.report(1)).first['result'], 'Кабинет и состояние');
    final asset = (await store.assets(search: 'ИНВ-001')).single;
    expect(asset['room'], '101');
    expect(asset['condition'], 'active');
  });
  test('Missing can be corrected while open', () async {
    await store.mark(1, 1, missing: true);
    expect((await store.report(1)).first['result'], 'Отсутствует');
    await store.mark(1, 1, room: 1, condition: 'active');
    expect((await store.report(1)).first['result'], 'Совпадает');
  });
  test('Incomplete inventory cannot close', () async {
    await expectLater(store.closeInventory(1), throwsA(isA<RuleError>()));
    expect((await store.inventories()).single['status'], 'open');
  });
  test('Closed inventory cannot change through API or SQL', () async {
    await store.mark(1, 6, room: 2, condition: 'active');
    await store.closeInventory(1);
    await expectLater(
      store.mark(1, 1, missing: true),
      throwsA(isA<RuleError>()),
    );
    await expectLater(
      store.db.rawUpdate(
        "UPDATE inventory_items SET presence='missing' WHERE inventory_id=1",
      ),
      throwsA(isA<DatabaseException>()),
    );
    expect((await store.inventories()).single['status'], 'closed');
  });
  test('Unknown positions and invalid observations rejected', () async {
    await expectLater(
      store.mark(1, 999, missing: true),
      throwsA(isA<RuleError>()),
    );
    await expectLater(store.mark(1, 1), throwsA(isA<RuleError>()));
  });
  test('Empty inventory and blank title rejected', () async {
    await expectLater(store.start(' '), throwsA(isA<RuleError>()));
    await store.db.rawUpdate("UPDATE assets SET condition='written_off'");
    await expectLater(store.start('Пустая'), throwsA(isA<RuleError>()));
  });
  test('All four reference types support insert and validation', () async {
    final maker = await store.addReference('manufacturers', {'name': 'Орион'});
    await store.addReference('models', {
      'manufacturer_id': maker,
      'name': 'Орион 16',
      'kind': 'PC',
      'ram_gb': 16,
    });
    await store.addReference('rooms', {'code': '305', 'title': 'Аудитория'});
    await store.addReference('custodians', {'name': 'Ответственный В'});
    await expectLater(
      store.addReference('rooms', {'code': '', 'title': ''}),
      throwsA(isA<RuleError>()),
    );
    await expectLater(
      store.references('assets; DROP TABLE assets'),
      throwsA(isA<RuleError>()),
    );
  });
  test('CSV contains BOM, escaped cells and formula protection', () async {
    await store.addAsset('=1+1', 1, 1, 1, 100, 'active');
    final id = await store.start('CSV');
    final csv = await store.csv(id);
    expect(csv.startsWith('\uFEFF'), true);
    expect(
      csv,
      contains(
        '"'
        "'"
        '=1+1"',
      ),
    );
    expect(csv, contains('"Учётный кабинет";"Фактический кабинет"'));
    expect(csv.split('\r\n'), hasLength(10));
  });
  test('Data survives a database close and reopen', () async {
    final dir = await Directory.systemTemp.createTemp('mobile-inventory-');
    InventoryStore? local;
    try {
      local = await InventoryStore.open(
        path: '${dir.path}/data.sqlite',
        factory: databaseFactoryFfi,
        demo: false,
      );
      await local.addReference('rooms', {'code': '305', 'title': 'Аудитория'});
      await local.db.close();
      local = await InventoryStore.open(
        path: '${dir.path}/data.sqlite',
        factory: databaseFactoryFfi,
      );
      expect((await local.references('rooms')).single['code'], '305');
      expect(await local.assets(), isEmpty);
    } finally {
      await local?.db.close();
      await dir.delete(recursive: true);
    }
  });
}
