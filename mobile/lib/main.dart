import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const InventoryApp());
}

class InventoryApp extends StatelessWidget {
  final InventoryStore? store;
  const InventoryApp({super.key, this.store});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Учёт оборудования',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: const Color(0xfff3f5f9),
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff245dcc)),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
        filled: true,
        fillColor: Colors.white,
      ),
    ),
    home: Home(store: store),
  );
}

class Field {
  final String key, label, initial;
  final Map<String, String>? options;
  final bool optional, numeric;
  Field(
    this.key,
    this.label, {
    this.initial = '',
    this.options,
    this.optional = false,
    this.numeric = false,
  });
}

class Editor extends StatefulWidget {
  final String title;
  final List<Field> fields;
  final Future<void> Function(Map<String, String>) save;
  const Editor({
    super.key,
    required this.title,
    required this.fields,
    required this.save,
  });
  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  final form = GlobalKey<FormState>();
  late final controls = {
    for (final f in widget.fields)
      if (f.options == null) f.key: TextEditingController(text: f.initial),
  };
  late final values = {
    for (final f in widget.fields)
      if (f.options != null)
        f.key: f.options!.containsKey(f.initial)
            ? f.initial
            : f.options!.keys.first,
  };
  bool busy = false;
  String? error;
  @override
  void dispose() {
    for (final c in controls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (busy || !form.currentState!.validate()) return;
    setState(() => busy = true);
    try {
      await widget.save({
        for (final f in widget.fields)
          f.key: controls[f.key]?.text.trim() ?? values[f.key]!,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = friendly(e);
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .83,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: 'Отмена',
                  onPressed: busy ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Expanded(
            child: Form(
              key: form,
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: [
                  for (final f in widget.fields)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: f.options == null
                          ? TextFormField(
                              key: ValueKey('field-${f.key}'),
                              controller: controls[f.key],
                              keyboardType: f.numeric
                                  ? const TextInputType.numberWithOptions(
                                      decimal: true,
                                    )
                                  : TextInputType.text,
                              decoration: InputDecoration(labelText: f.label),
                              validator: (v) =>
                                  !f.optional && (v?.trim().isEmpty ?? true)
                                  ? 'Обязательное поле'
                                  : null,
                            )
                          : DropdownButtonFormField<String>(
                              key: ValueKey('field-${f.key}'),
                              initialValue: values[f.key],
                              isExpanded: true,
                              decoration: InputDecoration(labelText: f.label),
                              items: [
                                for (final e in f.options!.entries)
                                  DropdownMenuItem(
                                    value: e.key,
                                    child: Text(
                                      e.value,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (v) => values[f.key] = v!,
                            ),
                    ),
                ],
              ),
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                error!,
                key: const ValueKey('form-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('form-save'),
                onPressed: busy ? null : save,
                child: Text(busy ? 'Сохранение…' : 'Сохранить'),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

Future<bool?> edit(
  BuildContext context,
  String title,
  List<Field> fields,
  Future<void> Function(Map<String, String>) save,
) => showModalBottomSheet<bool>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => SafeArea(
    top: false,
    child: Editor(title: title, fields: fields, save: save),
  ),
);

class Home extends StatefulWidget {
  final InventoryStore? store;
  const Home({super.key, this.store});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  InventoryStore? store;
  bool loading = true;
  int tab = 0;
  String ref = 'rooms', search = '';
  final searchController = TextEditingController();
  String? kind, error;
  List<DbRecord> equipment = [], checks = [], reference = [], history = [];
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      store ??= widget.store ?? await InventoryStore.open();
      final a = await store!.assets(),
          c = await store!.inventories(),
          r = await store!.references(ref),
          h = await store!.movements();
      if (mounted) {
        setState(() {
          equipment = a;
          checks = c;
          reference = r;
          history = h;
          loading = false;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = friendly(e);
          loading = false;
        });
      }
    }
  }

  Future<void> act(Future<void> Function() task) async {
    try {
      await task();
      await load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendly(e))));
      }
    }
  }

  Future<Map<String, String>> options(String table) async {
    final rows = await store!.references(table);
    if (rows.isEmpty) throw RuleError('Заполните справочник «${refs[table]}».');
    return {
      for (final r in rows)
        '${r['id']}': table == 'rooms'
            ? '${r['code']} · ${r['title']}'
            : '${r['name']}',
    };
  }

  Future<void> addEquipment() async {
    final m = await options('models'),
        r = await options('rooms'),
        c = await options('custodians');
    if (!mounted) return;
    await edit(
      context,
      'Добавить оборудование',
      [
        Field('number', 'Инвентарный номер'),
        Field('model', 'Модель', options: m),
        Field('room', 'Кабинет', options: r),
        Field('custodian', 'Ответственный', options: c),
        Field('cost', 'Стоимость, руб.', initial: '0', numeric: true),
        Field('condition', 'Состояние', options: conditions),
      ],
      (v) async {
        await store!.addAsset(
          v['number']!,
          int.parse(v['model']!),
          int.parse(v['room']!),
          int.parse(v['custodian']!),
          parseMoney(v['cost']!),
          v['condition']!,
        );
      },
    );
  }

  Future<void> move(DbRecord row) async {
    if (row['condition'] == 'written_off') {
      throw RuleError('Списанную технику перемещать нельзя.');
    }
    final rooms = await options('rooms');
    if (!mounted) return;
    await edit(context, 'Переместить ${row['inventory_no']}', [
      Field(
        'room',
        'Новый кабинет',
        options: rooms,
        initial: '${row['room_id']}',
      ),
      Field('note', 'Примечание', optional: true),
    ], (v) => store!.move(row['id'] as int, int.parse(v['room']!), v['note']!));
  }

  Future<void> addReference() async {
    final table = ref;
    List<Field> fields;
    if (table == 'rooms') {
      fields = [
        Field('code', 'Номер кабинета'),
        Field('title', 'Название кабинета'),
      ];
    } else if (table == 'models') {
      final makers = await options('manufacturers');
      fields = [
        Field('manufacturer_id', 'Производитель', options: makers),
        Field('name', 'Название модели'),
        Field('kind', 'Тип устройства', options: kinds),
        for (final e in {
          'cpu_mhz': 'Частота, МГц',
          'ram_gb': 'Память, ГБ',
          'disk_gb': 'Накопитель, ГБ',
          'screen_inch': 'Экран, дюймы',
        }.entries)
          Field(e.key, e.value, optional: true, numeric: true),
        Field(
          'color',
          'Цветная печать',
          options: {'': 'Не применимо', '0': 'Нет', '1': 'Да'},
        ),
      ];
    } else {
      fields = [
        Field(
          'name',
          table == 'custodians' ? 'ФИО или обозначение' : 'Название',
        ),
      ];
    }
    if (!mounted) return;
    await edit(context, 'Добавить: ${refs[table]}', fields, (values) async {
      final DbRecord row = {};
      for (final e in values.entries) {
        if ([
          'manufacturer_id',
          'cpu_mhz',
          'ram_gb',
          'disk_gb',
          'color',
        ].contains(e.key)) {
          if (e.value.isEmpty) {
            row[e.key] = null;
            continue;
          }
          final n = int.tryParse(e.value);
          if (n == null || (e.key != 'color' && n <= 0)) {
            throw RuleError(
              'Характеристики должны быть положительными целыми числами.',
            );
          }
          row[e.key] = n;
        } else if (e.key == 'screen_inch') {
          final n = e.value.isEmpty
              ? null
              : double.tryParse(e.value.replaceAll(',', '.'));
          if (e.value.isNotEmpty && (n == null || !n.isFinite || n <= 0)) {
            throw RuleError('Проверьте диагональ экрана.');
          }
          row[e.key] = n;
        } else {
          row[e.key] = e.value;
        }
      }
      await store!.addReference(table, row);
    });
  }

  Widget blank(String t) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(t, textAlign: TextAlign.center),
    ),
  );
  Widget equipmentPage() {
    final rows = equipment
        .where(
          (r) =>
              (kind == null || r['kind'] == kind) &&
              '${r['inventory_no']} ${r['model']}'.toLowerCase().contains(
                search.toLowerCase().trim(),
              ),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            key: const ValueKey('search'),
            controller: searchController,
            decoration: const InputDecoration(
              labelText: 'Номер или модель',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => search = v),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: DropdownButtonFormField<String>(
            key: const ValueKey('kind'),
            initialValue: kind ?? '',
            decoration: const InputDecoration(labelText: 'Тип техники'),
            items: [
              const DropdownMenuItem(value: '', child: Text('Все типы')),
              for (final e in kinds.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) => setState(() => kind = v == '' ? null : v),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Найдено: ${rows.length}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              FilledButton.icon(
                key: const ValueKey('add-equipment'),
                onPressed: () => act(addEquipment),
                icon: const Icon(Icons.add),
                label: const Text('Добавить'),
              ),
            ],
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? blank('Оборудование не найдено')
              : ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final r in rows)
                      Card(
                        child: ListTile(
                          key: ValueKey('asset-${r['inventory_no']}'),
                          onTap: () => showDialog<void>(
                            context: context,
                            builder: (c) => AlertDialog(
                              title: Text('${r['inventory_no']}'),
                              content: Text(
                                '${r['model']}\nКабинет: ${r['room']}\nОтветственный: ${r['custodian']}\n'
                                '${conditions[r['condition']]}\n${money(r['cost_kopecks'] as int)}',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(c),
                                  child: const Text('Закрыть'),
                                ),
                              ],
                            ),
                          ),
                          leading: CircleAvatar(
                            child: Icon(
                              r['kind'] == 'Printer'
                                  ? Icons.print_outlined
                                  : r['kind'] == 'Laptop'
                                  ? Icons.laptop
                                  : Icons.desktop_windows_outlined,
                            ),
                          ),
                          title: Text(
                            '${r['inventory_no']}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            '${r['model']}\nКаб. ${r['room']} · ${conditions[r['condition']]}',
                          ),
                          isThreeLine: true,
                          trailing: IconButton(
                            key: ValueKey('move-${r['inventory_no']}'),
                            tooltip: 'Переместить',
                            onPressed: () => act(() => move(r)),
                            icon: const Icon(Icons.drive_file_move_outline),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget checksPage() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Проверки: ${checks.length}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            FilledButton.icon(
              key: const ValueKey('new-check'),
              onPressed: () => act(() async {
                await edit(
                  context,
                  'Новая проверка',
                  [
                    Field(
                      'title',
                      'Название проверки',
                      initial: 'Проверка кабинетов',
                    ),
                  ],
                  (v) async {
                    await store!.start(v['title']!);
                  },
                );
              }),
              icon: const Icon(Icons.add),
              label: const Text('Создать'),
            ),
          ],
        ),
      ),
      Expanded(
        child: checks.isEmpty
            ? blank('Создайте первую проверку')
            : ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final r in checks)
                    Card(
                      child: ListTile(
                        key: ValueKey('check-${r['id']}'),
                        leading: Icon(
                          r['status'] == 'closed'
                              ? Icons.task_alt
                              : Icons.fact_check_outlined,
                        ),
                        title: Text('${r['title']}'),
                        subtitle: Text(
                          '№${r['id']} · ${r['status'] == 'closed' ? 'Завершена' : 'Открыта'}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  CheckScreen(store: store!, check: r),
                            ),
                          );
                          await load();
                        },
                      ),
                    ),
                ],
              ),
      ),
    ],
  );
  Widget referencesPage() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: DropdownButtonFormField<String>(
          key: const ValueKey('reference-type'),
          initialValue: ref,
          decoration: const InputDecoration(labelText: 'Справочник'),
          items: [
            for (final e in refs.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: (v) async {
            setState(() => ref = v!);
            await load();
          },
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const ValueKey('add-reference'),
            onPressed: () => act(addReference),
            icon: const Icon(Icons.add),
            label: const Text('Добавить запись'),
          ),
        ),
      ),
      Expanded(
        child: reference.isEmpty
            ? blank('Справочник пока пуст')
            : ListView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final r in reference)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: Text('${r[ref == 'rooms' ? 'code' : 'name']}'),
                        subtitle: ref == 'rooms'
                            ? Text('${r['title']}')
                            : ref == 'models'
                            ? Text(
                                '${kinds[r['kind']]} · ${r['ram_gb'] ?? '—'} ГБ',
                              )
                            : null,
                      ),
                    ),
                ],
              ),
      ),
    ],
  );
  Widget historyPage() => history.isEmpty
      ? blank('История перемещений пока пуста')
      : ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final r in history)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.swap_horiz),
                  title: Text('${r['inventory_no']}'),
                  subtitle: Text(
                    '${r['old_room']} → ${r['new_room']} · ${r['note']}\n'
                    '${r['moved_at'].toString().replaceFirst('T', ' ').split('.').first}',
                  ),
                ),
              ),
          ],
        );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Учёт оборудования'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: load,
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: 'О программе',
          onPressed: () => showAboutDialog(
            context: context,
            applicationName: 'Учёт оборудования',
            applicationVersion: 'Android 1.0.0',
            children: [
              const Text(
                'Автономная мобильная версия. База хранится в приложении '
                'и не синхронизируется с Windows. Первый запуск создаёт вымышленные учебные данные.',
              ),
            ],
          ),
          icon: const Icon(Icons.info_outline),
        ),
      ],
    ),
    body: SafeArea(
      child: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(error!),
                  TextButton(onPressed: load, child: const Text('Повторить')),
                ],
              ),
            )
          : [equipmentPage, checksPage, referencesPage, historyPage][tab](),
    ),
    bottomNavigationBar: NavigationBar(
      selectedIndex: tab,
      onDestinationSelected: (i) => setState(() => tab = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.devices), label: 'Техника'),
        NavigationDestination(
          icon: Icon(Icons.fact_check_outlined),
          label: 'Проверки',
        ),
        NavigationDestination(
          icon: Icon(Icons.folder_outlined),
          label: 'Справочники',
        ),
        NavigationDestination(icon: Icon(Icons.history), label: 'История'),
      ],
    ),
  );
}

class CheckScreen extends StatefulWidget {
  final InventoryStore store;
  final DbRecord check;
  const CheckScreen({super.key, required this.store, required this.check});
  @override
  State<CheckScreen> createState() => _CheckScreenState();
}

class _CheckScreenState extends State<CheckScreen> {
  List<DbRecord> items = [];
  bool loading = true, closed = false, busy = false;
  String? error;
  int get id => widget.check['id'] as int;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final rows = await widget.store.report(id),
          checks = await widget.store.inventories();
      if (mounted) {
        setState(() {
          items = rows;
          closed =
              checks.firstWhere((r) => r['id'] == id)['status'] == 'closed';
          loading = false;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = friendly(e);
          loading = false;
        });
      }
    }
  }

  Future<void> act(Future<void> Function() task) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await task();
      await load();
    } catch (e) {
      if (mounted) setState(() => error = friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> found(DbRecord row) async {
    final rooms = await widget.store.references('rooms');
    if (!mounted) return;
    final done = await edit(
      context,
      'Найдено: ${row['inventory_no']}',
      [
        Field(
          'room',
          'Фактический кабинет',
          options: {
            for (final r in rooms) '${r['id']}': '${r['code']} · ${r['title']}',
          },
          initial: '${row['observed_room_id'] ?? row['expected_room_id']}',
        ),
        Field(
          'condition',
          'Фактическое состояние',
          options: conditions,
          initial: '${row['observed_condition'] ?? row['expected_condition']}',
        ),
      ],
      (v) => widget.store.mark(
        id,
        row['asset_id'] as int,
        room: int.parse(v['room']!),
        condition: v['condition'],
      ),
    );
    if (done == true) await load();
  }

  Future<void> closeCheck() async {
    final pending = items.where((r) => r['presence'] == 'unchecked').length;
    if (pending > 0) {
      throw RuleError('Остались непроверенные позиции: $pending.');
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Завершить проверку?'),
        content: const Text(
          'Результаты можно будет просмотреть и выгрузить. Изменять их будет нельзя.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('confirm-close'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Завершить'),
          ),
        ],
      ),
    );
    if (yes == true) await widget.store.closeInventory(id);
  }

  Future<void> export() async {
    final csv = await widget.store.csv(id);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => SizedBox(
        height: MediaQuery.sizeOf(c).height * .8,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            20 + MediaQuery.viewPaddingOf(c).bottom,
          ),
          child: Column(
            children: [
              Text('Результаты CSV', style: Theme.of(c).textTheme.titleLarge),
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('UTF-8 · разделитель «;»'),
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: SelectableText(
                    csv,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: csv));
                    },
                    child: const Text('Копировать'),
                  ),
                  FilledButton(
                    key: const ValueKey('share-csv'),
                    onPressed: () async {
                      try {
                        await SharePlus.instance.share(
                          ShareParams(
                            files: [
                              XFile.fromData(
                                Uint8List.fromList(utf8.encode(csv)),
                                mimeType: 'text/csv',
                              ),
                            ],
                            fileNameOverrides: ['inventory_$id.csv'],
                            subject: 'Результаты инвентаризации',
                          ),
                        );
                      } catch (e) {
                        if (c.mounted) {
                          ScaffoldMessenger.of(c).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Не удалось открыть обмен. Используйте «Копировать».',
                              ),
                            ),
                          );
                        }
                      }
                    },
                    child: const Text('Поделиться файлом'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('${widget.check['title']}'),
      actions: [
        IconButton(
          key: const ValueKey('export-csv'),
          tooltip: 'CSV',
          onPressed: loading ? null : () => act(export),
          icon: const Icon(Icons.ios_share),
        ),
      ],
    ),
    body: SafeArea(
      child: loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        closed ? 'Проверка завершена' : 'Проверка открыта',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Позиций: ${items.length} · Не проверено: ${items.where((r) => r['presence'] == 'unchecked').length}\n'
                        'Расхождений: ${items.where((r) => !['Совпадает', 'Не проверено'].contains(r['result'])).length}',
                      ),
                      if (error != null)
                        Text(
                          error!,
                          key: const ValueKey('check-error'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: items.length,
                    itemBuilder: (c, i) {
                      final r = items[i];
                      final mismatch = ![
                        'Совпадает',
                        'Не проверено',
                      ].contains(r['result']);
                      return Card(
                        color: mismatch ? const Color(0xfffff0dc) : null,
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${r['inventory_no']} · ${r['model']}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Кабинет: ${r['expected_room']} → ${r['observed_room'] ?? '—'}',
                              ),
                              Text('${r['result']}'),
                              if (!closed)
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    TextButton(
                                      key: ValueKey(
                                        'found-${r['inventory_no']}',
                                      ),
                                      onPressed: busy
                                          ? null
                                          : () => act(() => found(r)),
                                      child: const Text('Найдено'),
                                    ),
                                    TextButton(
                                      key: ValueKey(
                                        'missing-${r['inventory_no']}',
                                      ),
                                      onPressed: busy
                                          ? null
                                          : () => act(
                                              () => widget.store.mark(
                                                id,
                                                r['asset_id'] as int,
                                                missing: true,
                                              ),
                                            ),
                                      child: const Text('Отсутствует'),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (!closed)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        key: const ValueKey('close-check'),
                        onPressed: busy ? null : () => act(closeCheck),
                        child: const Text('Завершить проверку'),
                      ),
                    ),
                  ),
              ],
            ),
    ),
  );
}
