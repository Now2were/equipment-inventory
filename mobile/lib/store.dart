import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

typedef DbRecord = Map<String, Object?>;
const kinds = {'PC': 'Компьютер', 'Laptop': 'Ноутбук', 'Printer': 'Принтер'};
const conditions = {
  'active': 'Исправно',
  'repair': 'В ремонте',
  'written_off': 'Списано',
};
const refs = {
  'manufacturers': 'Производители',
  'models': 'Модели',
  'rooms': 'Кабинеты',
  'custodians': 'Ответственные',
};

class RuleError implements Exception {
  final String message;
  RuleError(this.message);
  @override
  String toString() => message;
}

int parseMoney(String text) {
  final value = text.trim().replaceAll(' ', '').replaceAll(',', '.');
  if (!RegExp(r'^\d{1,12}(\.\d{1,2})?$').hasMatch(value)) {
    throw RuleError(
      'Введите неотрицательную стоимость, не более двух знаков после запятой.',
    );
  }
  final parts = value.split('.');
  return int.parse(parts.first) * 100 +
      (parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0')));
}

String money(int cents) =>
    '${cents ~/ 100},${(cents % 100).toString().padLeft(2, '0')} ₽';

String friendly(Object error) {
  final message = error.toString();
  if (message.contains('UNIQUE constraint failed')) {
    return 'Такая запись уже существует. Проверьте номер или название.';
  }
  if (message.contains('FOREIGN KEY constraint failed')) {
    return 'Связанная запись не найдена. Обновите справочники.';
  }
  if (message.contains('closed inventory')) return 'Проверка уже закрыта.';
  if (error is DatabaseException) {
    return 'Не удалось сохранить данные. Проверьте поля и повторите.';
  }
  return error is RuleError
      ? error.message
      : 'Операция не выполнена. Повторите действие.';
}

class InventoryStore {
  final Database db;
  InventoryStore._(this.db);

  static Future<InventoryStore> open({
    String? path,
    DatabaseFactory? factory,
    bool demo = true,
  }) async {
    final f = factory ?? databaseFactory;
    final file =
        path ?? p.join(await f.getDatabasesPath(), 'mobile_inventory.sqlite');
    final db = await f.openDatabase(
      file,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, version) async {
          await script(db, await rootBundle.loadString('assets/schema.sql'));
          if (demo) {
            await script(db, await rootBundle.loadString('assets/demo.sql'));
          }
        },
      ),
    );
    return InventoryStore._(db);
  }

  static Future<void> script(DatabaseExecutor db, String sql) async {
    var pending = '';
    for (final line in sql.split('\n')) {
      if (line.trim().startsWith('--') || line.trim().isEmpty) continue;
      pending += '$line\n';
      final trigger = pending.trimLeft().startsWith('CREATE TRIGGER');
      if ((!trigger && line.trimRight().endsWith(';')) ||
          (trigger && line.trimRight().endsWith('END;'))) {
        await db.execute(pending);
        pending = '';
      }
    }
    if (pending.trim().isNotEmpty) throw RuleError('Незавершённый SQL-скрипт.');
  }

  Future<List<DbRecord>> assets({String search = '', String? kind}) async {
    final rows = await db.rawQuery('''
      SELECT a.*, m.name AS model, m.kind, r.code AS room, c.name AS custodian
      FROM assets a JOIN models m ON m.id=a.model_id
      JOIN rooms r ON r.id=a.room_id JOIN custodians c ON c.id=a.custodian_id
      ORDER BY a.inventory_no''');
    final term = search.trim().toLowerCase();
    return rows
        .where(
          (r) =>
              (kind == null || r['kind'] == kind) &&
              ('${r['inventory_no']} ${r['model']}'.toLowerCase().contains(
                term,
              )),
        )
        .toList();
  }

  Future<List<DbRecord>> references(String table) async {
    if (!refs.containsKey(table)) throw RuleError('Неизвестный справочник.');
    return db.query(table, orderBy: 'id');
  }

  Future<int> addReference(String table, DbRecord values) async {
    if (!refs.containsKey(table)) throw RuleError('Неизвестный справочник.');
    final fields = switch (table) {
      'rooms' => ['code', 'title'],
      'models' => ['name', 'kind', 'manufacturer_id'],
      _ => ['name'],
    };
    for (final key in fields) {
      if ((values[key]?.toString().trim() ?? '').isEmpty) {
        throw RuleError('Заполните все обязательные поля.');
      }
    }
    return db.insert(table, values);
  }

  Future<int> addAsset(
    String number,
    int model,
    int room,
    int custodian,
    int cost,
    String condition,
  ) async {
    if (number.trim().isEmpty || number != number.trim()) {
      throw RuleError('Укажите номер без пробелов по краям.');
    }
    if (cost < 0 || !conditions.containsKey(condition)) {
      throw RuleError('Проверьте стоимость и состояние.');
    }
    return db.insert('assets', {
      'inventory_no': number,
      'model_id': model,
      'room_id': room,
      'custodian_id': custodian,
      'cost_kopecks': cost,
      'condition': condition,
    });
  }

  Future<void> move(int assetId, int room, String note) => db.transaction((
    tx,
  ) async {
    final data = await tx.query('assets', where: 'id=?', whereArgs: [assetId]);
    if (data.isEmpty) throw RuleError('Карточка не найдена.');
    final row = data.single;
    if (row['condition'] == 'written_off') {
      throw RuleError('Списанную технику перемещать нельзя.');
    }
    if (row['room_id'] == room) {
      throw RuleError('Оборудование уже находится в этом кабинете.');
    }
    await tx.insert('movements', {
      'asset_id': assetId,
      'from_room_id': row['room_id'],
      'to_room_id': room,
      'moved_at': DateTime.now().toIso8601String(),
      'note': note.trim(),
    });
    await tx.update(
      'assets',
      {'room_id': room},
      where: 'id=?',
      whereArgs: [assetId],
    );
  });

  Future<List<DbRecord>> movements() => db.rawQuery('''
    SELECT m.*, a.inventory_no, r.code AS old_room, n.code AS new_room
    FROM movements m JOIN assets a ON a.id=m.asset_id
    JOIN rooms r ON r.id=m.from_room_id JOIN rooms n ON n.id=m.to_room_id
    ORDER BY m.id DESC''');

  Future<List<DbRecord>> inventories() =>
      db.query('inventories', orderBy: 'id DESC');

  Future<int> start(String title) => db.transaction((tx) async {
    if (title.trim().isEmpty) throw RuleError('Введите название проверки.');
    final assets = await tx.query(
      'assets',
      where: "condition <> 'written_off'",
    );
    if (assets.isEmpty) {
      throw RuleError('Нет несписанного оборудования для проверки.');
    }
    final id = await tx.insert('inventories', {
      'title': title.trim(),
      'status': 'open',
      'started_at': DateTime.now().toIso8601String(),
    });
    for (final row in assets) {
      await tx.insert('inventory_items', {
        'inventory_id': id,
        'asset_id': row['id'],
        'expected_room_id': row['room_id'],
        'expected_custodian_id': row['custodian_id'],
        'expected_condition': row['condition'],
      });
    }
    return id;
  });

  static Future<void> requireOpen(DatabaseExecutor tx, int id) async {
    final rows = await tx.query('inventories', where: 'id=?', whereArgs: [id]);
    if (rows.isEmpty) throw RuleError('Проверка не найдена.');
    if (rows.single['status'] != 'open') {
      throw RuleError('Проверка уже закрыта.');
    }
  }

  Future<void> mark(
    int inventory,
    int asset, {
    int? room,
    String? condition,
    bool missing = false,
  }) => db.transaction((tx) async {
    await requireOpen(tx, inventory);
    if (!missing && (room == null || !conditions.containsKey(condition))) {
      throw RuleError('Укажите фактический кабинет и состояние.');
    }
    final changed = await tx.update(
      'inventory_items',
      {
        'presence': missing ? 'missing' : 'found',
        'observed_room_id': missing ? null : room,
        'observed_condition': missing ? null : condition,
        'checked_at': DateTime.now().toIso8601String(),
      },
      where: 'inventory_id=? AND asset_id=?',
      whereArgs: [inventory, asset],
    );
    if (changed != 1) throw RuleError('Позиция не входит в эту проверку.');
  });

  Future<void> closeInventory(int id) => db.transaction((tx) async {
    await requireOpen(tx, id);
    final pending = Sqflite.firstIntValue(
      await tx.rawQuery(
        "SELECT COUNT(*) FROM inventory_items WHERE inventory_id=? AND presence='unchecked'",
        [id],
      ),
    )!;
    if (pending > 0) {
      throw RuleError('Остались непроверенные позиции: $pending.');
    }
    await tx.update(
      'inventories',
      {'status': 'closed', 'closed_at': DateTime.now().toIso8601String()},
      where: 'id=?',
      whereArgs: [id],
    );
  });

  Future<List<DbRecord>> report(int id) => db.rawQuery(
    '''
    SELECT i.*, a.inventory_no, m.name AS model, r.code AS expected_room,
      n.code AS observed_room, c.name AS custodian,
      CASE WHEN i.presence='unchecked' THEN 'Не проверено'
        WHEN i.presence='missing' THEN 'Отсутствует'
        WHEN i.expected_room_id<>i.observed_room_id
          AND i.expected_condition<>i.observed_condition THEN 'Кабинет и состояние'
        WHEN i.expected_room_id<>i.observed_room_id THEN 'Кабинет'
        WHEN i.expected_condition<>i.observed_condition THEN 'Состояние'
        ELSE 'Совпадает' END AS result
    FROM inventory_items i JOIN assets a ON a.id=i.asset_id JOIN models m ON m.id=a.model_id
    JOIN rooms r ON r.id=i.expected_room_id
    JOIN custodians c ON c.id=i.expected_custodian_id
    LEFT JOIN rooms n ON n.id=i.observed_room_id
    WHERE i.inventory_id=? ORDER BY a.inventory_no''',
    [id],
  );

  Future<String> csv(int id) async {
    final rows = await report(id);
    if (rows.isEmpty) throw RuleError('В проверке нет позиций.');
    String cell(Object? value) {
      var s = value?.toString() ?? '';
      if (RegExp(r'^[=+@-]').hasMatch(s)) s = "'$s";
      return '"${s.replaceAll('"', '""')}"';
    }

    const keys = [
      'inventory_no',
      'model',
      'expected_room',
      'observed_room',
      'expected_condition',
      'observed_condition',
      'custodian',
      'result',
    ];
    const labels = [
      'Номер',
      'Модель',
      'Учётный кабинет',
      'Фактический кабинет',
      'Учётное состояние',
      'Фактическое состояние',
      'Ответственный',
      'Результат',
    ];
    return '\uFEFF${labels.map(cell).join(';')}\r\n${rows.map((r) => keys.map((k) => cell(k.endsWith('condition') ? conditions[r[k]] : r[k])).join(';')).join('\r\n')}\r\n';
  }
}
