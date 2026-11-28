import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/database_helper.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';
import 'package:ordermeja/kasir/data/pin_hasher.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/capture_error.dart';

final DateTime _now = DateTime(2026, 11, 19, 10, 0);

class _Line {
  const _Line(this.menuId, this.name, this.qty, this.price);

  final String menuId;
  final String name;
  final int qty;
  final int price;
}

OrderModel _order(
  String id, {
  DateTime? at,
  String status = OrderStatus.pending,
  String method = PaymentMethod.cash,
  bool isSynced = false,
  List<_Line> lines = const <_Line>[_Line('m1', 'Nasi Goreng', 2, 18000)],
}) {
  final List<OrderItemModel> items = <OrderItemModel>[
    for (int i = 0; i < lines.length; i++)
      OrderItemModel(
        id: '${id}_item$i',
        orderId: id,
        menuId: lines[i].menuId,
        menuName: lines[i].name,
        qty: lines[i].qty,
        price: lines[i].price,
        notes: i == 0 ? 'pedas' : '',
      ),
  ];
  return OrderModel(
    id: id,
    tableNumber: 'MEJA_04',
    totalAmount: items.fold<int>(0, (int sum, OrderItemModel e) => sum + e.subtotal),
    paymentMethod: method,
    status: status,
    createdAt: at ?? _now,
    isSynced: isSynced,
    items: items,
  );
}

MenuModel _menu(String id, String name, String category, int price, {bool available = true}) {
  return MenuModel(
    id: id,
    name: name,
    category: category,
    price: price,
    isAvailable: available,
  );
}

Future<int> _count(DatabaseHelper db, String table) async {
  final Database raw = await db.database;
  final List<Map<String, Object?>> rows =
      await raw.rawQuery('SELECT COUNT(*) AS c FROM $table');
  return (rows.first['c'] as num).toInt();
}

void main() {
  sqfliteFfiInit();

  late DatabaseHelper db;

  setUp(() {
    db = DatabaseHelper(
      databaseFactory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
      now: () => _now,
    );
  });

  tearDown(() => db.close());

  group('Skema', () {
    test('5 tabel sesuai spec, versi 1, foreign key aktif', () async {
      final Database raw = await db.database;
      final List<Map<String, Object?>> tables = await raw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%'",
      );
      expect(
        tables.map((Map<String, Object?> r) => r['name']).toSet(),
        equals(<Object?>{'kasir_config', 'menus', 'tables', 'orders', 'order_items'}),
      );
      final List<Map<String, Object?>> version =
          await raw.rawQuery('PRAGMA user_version');
      expect(version.first['user_version'], DatabaseHelper.schemaVersion);
      expect(DatabaseHelper.schemaVersion, 1);
      final List<Map<String, Object?>> fk =
          await raw.rawQuery('PRAGMA foreign_keys');
      expect(fk.first['foreign_keys'], 1);
    });

    test('kolom setiap tabel persis sesuai spec', () async {
      final Database raw = await db.database;
      const Map<String, List<String>> expected = <String, List<String>>{
        'kasir_config': <String>['id', 'warung_id', 'warung_name', 'pin_code', 'qris_image_path'],
        'menus': <String>['id', 'name', 'category', 'price', 'image_path', 'is_available', 'updated_at'],
        'tables': <String>['id', 'warung_id', 'table_number', 'qr_payload'],
        'orders': <String>[
          'id', 'table_number', 'total_amount', 'payment_method',
          'payment_proof_path', 'status', 'created_at', 'is_synced',
        ],
        'order_items': <String>['id', 'order_id', 'menu_id', 'menu_name', 'qty', 'price', 'notes'],
      };
      for (final MapEntry<String, List<String>> entry in expected.entries) {
        final List<Map<String, Object?>> info =
            await raw.rawQuery('PRAGMA table_info(${entry.key})');
        expect(
          info.map((Map<String, Object?> r) => r['name']).toList(),
          equals(entry.value),
          reason: 'tabel ${entry.key}',
        );
      }
    });

    test('warung_id default WARUNG_01 bila tidak diisi', () async {
      final Database raw = await db.database;
      await raw.rawInsert(
        'INSERT INTO kasir_config (id, warung_name, pin_code) VALUES (1, ?, ?)',
        <Object?>['X', 'a:b'],
      );
      final List<Map<String, Object?>> rows =
          await raw.query('kasir_config');
      expect(rows.single['warung_id'], 'WARUNG_01');
    });

    test('CHECK constraint menolak status dan metode bayar tidak sah', () async {
      final Database raw = await db.database;
      Future<void> insert(String status, String method) async {
        await raw.insert('orders', <String, Object?>{
          'id': 'x$status$method',
          'table_number': 'M1',
          'total_amount': 1,
          'payment_method': method,
          'status': status,
          'created_at': _now.toIso8601String(),
        });
      }

      expect(await captureError(() => insert('DONE', 'CASH')), isNotNull);
      expect(await captureError(() => insert('PENDING', 'DEBIT')), isNotNull);
      await insert('PENDING', 'CASH'); // kontrol: yang sah tetap bisa
    });

    test('foreign key: item yatim ditolak, hapus order menghapus item (cascade)', () async {
      final Database raw = await db.database;
      expect(
        await captureError(
          () => raw.insert('order_items', <String, Object?>{
            'id': 'i1',
            'order_id': 'tidak-ada',
            'menu_id': 'm',
            'menu_name': 'n',
            'qty': 1,
            'price': 1,
          }),
        ),
        isNotNull,
      );
      await db.insertOrder(_order('o1'));
      expect(await _count(db, 'order_items'), 1);
      await raw.delete('orders', where: 'id = ?', whereArgs: <Object?>['o1']);
      expect(await _count(db, 'order_items'), 0);
    });

    test('data bertahan setelah ditutup dan dibuka kembali (berkas nyata)', () async {
      final Directory dir = await Directory.systemTemp.createTemp('ordermeja_db_');
      final String path = '${dir.path}/kasir.db';
      try {
        final DatabaseHelper first =
            DatabaseHelper(databaseFactory: databaseFactoryFfi, path: path, now: () => _now);
        await first.saveConfig(
          KasirConfig(
            warungId: 'WARUNG_01',
            warungName: 'Warung Bu Siti',
            pinCode: PinHasher.hash('123456'),
          ),
        );
        await first.insertMenu(_menu('m1', 'Nasi Goreng', 'Makanan', 18000));
        await first.insertOrder(_order('o1'));
        await first.close();

        final DatabaseHelper second =
            DatabaseHelper(databaseFactory: databaseFactoryFfi, path: path, now: () => _now);
        expect((await second.getConfig())?.warungName, 'Warung Bu Siti');
        expect(await second.getMenus(), hasLength(1));
        expect((await second.getOrder('o1'))?.items, hasLength(1));
        final Database raw = await second.database;
        final List<Map<String, Object?>> version =
            await raw.rawQuery('PRAGMA user_version');
        expect(version.first['user_version'], 1);
        await second.close();
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('pembukaan bersamaan hanya membuka satu koneksi dan semuanya selesai', () async {
      final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
        db.getConfig(),
        db.getMenus(),
        db.getTables(),
        db.getTodayOrders(),
        db.getTodayRevenue(),
      ]);
      expect(results, hasLength(5));
    });
  });

  group('Penanganan error', () {
    test('kegagalan membuka database menjadi KasirException berbahasa Indonesia, lalu bisa dicoba lagi', () async {
      final DatabaseHelper broken = DatabaseHelper(
        databaseFactory: databaseFactoryFfi,
        path: '/proc/tidak_ada/x.db',
      );
      final Object first = await captureError(broken.getConfig);
      expect(first, isA<KasirException>());
      expect((first as KasirException).message.startsWith('Gagal'), isTrue);
      expect(first.cause, isNotNull);
      // Tidak macet pada kegagalan pertama.
      expect(await captureError(broken.getMenus), isA<KasirException>());
      await broken.close();
    });
  });

  group('Konfigurasi toko', () {
    test('kosong di awal; simpan lalu baca', () async {
      expect(await db.getConfig(), isNull);
      final String pin = PinHasher.hash('123456');
      await db.saveConfig(
        KasirConfig(warungId: 'WARUNG_01', warungName: 'Warung Bu Siti', pinCode: pin),
      );
      final KasirConfig? config = await db.getConfig();
      expect(config?.warungId, 'WARUNG_01');
      expect(config?.warungName, 'Warung Bu Siti');
      expect(config?.pinCode, pin);
      expect(config?.qrisImagePath, isNull);
    });

    test('simpan ulang menggantikan baris (selalu satu baris)', () async {
      await db.saveConfig(const KasirConfig(warungId: 'A', warungName: 'Satu', pinCode: 'x:y'));
      await db.saveConfig(const KasirConfig(warungId: 'B', warungName: 'Dua', pinCode: 'x:y'));
      expect(await _count(db, 'kasir_config'), 1);
      expect((await db.getConfig())?.warungName, 'Dua');
    });

    test('updateQrisImagePath: false tanpa config; set dan hapus path', () async {
      expect(await db.updateQrisImagePath('/data/qris.png'), isFalse);
      await db.saveConfig(const KasirConfig(warungId: 'A', warungName: 'W', pinCode: 'x:y'));
      expect(await db.updateQrisImagePath('/data/qris.png'), isTrue);
      expect((await db.getConfig())?.qrisImagePath, '/data/qris.png');
      expect(await db.updateQrisImagePath(null), isTrue);
      expect((await db.getConfig())?.qrisImagePath, isNull);
    });

    test('PIN di database tidak pernah plaintext', () async {
      const String pin = '482913';
      await db.saveConfig(
        KasirConfig(warungId: 'A', warungName: 'W', pinCode: PinHasher.hash(pin)),
      );
      final Database raw = await db.database;
      final List<Map<String, Object?>> rows =
          await raw.rawQuery('SELECT pin_code FROM kasir_config');
      final String stored = rows.single['pin_code']! as String;
      expect(stored, isNot(equals(pin)));
      expect(RegExp(r'^[0-9a-f]{32}:[0-9a-f]{64}$').hasMatch(stored), isTrue);
    });
  });

  group('Menu (CRUD)', () {
    test('insert mengisi updatedAt; get dan getMenus mengembalikan data', () async {
      final MenuModel saved = await db.insertMenu(_menu('m1', 'Nasi Goreng', 'Makanan', 18000));
      expect(saved.updatedAt, _now.toIso8601String());
      final MenuModel? read = await db.getMenu('m1');
      expect(read, equals(saved));
      expect(await db.getMenu('tidak-ada'), isNull);
    });

    test('urutan: kategori lalu nama, tanpa membedakan huruf besar/kecil', () async {
      await db.insertMenu(_menu('1', 'soto', 'Makanan', 1));
      await db.insertMenu(_menu('2', 'Bakso', 'makanan', 1));
      await db.insertMenu(_menu('3', 'Teh', 'Minuman', 1));
      await db.insertMenu(_menu('4', 'Air', 'Minuman', 1));
      final List<MenuModel> menus = await db.getMenus();
      expect(
        menus.map((MenuModel m) => m.name).toList(),
        equals(<String>['Bakso', 'soto', 'Air', 'Teh']),
      );
    });

    test('onlyAvailable menyaring menu habis', () async {
      await db.insertMenu(_menu('1', 'Ada', 'A', 1));
      await db.insertMenu(_menu('2', 'Habis', 'A', 1, available: false));
      expect(await db.getMenus(), hasLength(2));
      final List<MenuModel> available = await db.getMenus(onlyAvailable: true);
      expect(available.single.id, '1');
    });

    test('insert id ganda ditolak dengan KasirException', () async {
      await db.insertMenu(_menu('1', 'A', 'K', 1));
      expect(await captureError(() => db.insertMenu(_menu('1', 'B', 'K', 2))), isA<KasirException>());
      expect((await db.getMenu('1'))?.name, 'A');
    });

    test('update mengganti baris; false bila id tidak ada; image_path bisa dikosongkan', () async {
      await db.insertMenu(
        const MenuModel(id: '1', name: 'A', category: 'K', price: 1, imagePath: '/foto.jpg'),
      );
      expect(
        await db.updateMenu(const MenuModel(id: '1', name: 'A2', category: 'K2', price: 2)),
        isTrue,
      );
      final MenuModel? read = await db.getMenu('1');
      expect(read?.name, 'A2');
      expect(read?.price, 2);
      expect(read?.imagePath, isNull);
      expect(
        await db.updateMenu(const MenuModel(id: 'x', name: 'A', category: 'K', price: 1)),
        isFalse,
      );
    });

    test('setMenuAvailability dan delete', () async {
      await db.insertMenu(_menu('1', 'A', 'K', 1));
      expect(await db.setMenuAvailability('1', isAvailable: false), isTrue);
      expect((await db.getMenu('1'))?.isAvailable, isFalse);
      expect(await db.setMenuAvailability('x', isAvailable: true), isFalse);
      expect(await db.deleteMenu('1'), isTrue);
      expect(await db.deleteMenu('1'), isFalse);
      expect(await db.getMenus(), isEmpty);
    });

    test('getMenusByIds: id tak ada diabaikan, duplikat digabung, daftar besar di-chunk', () async {
      for (int i = 0; i < 1200; i++) {
        await db.insertMenu(_menu('m$i', 'Menu $i', 'K', i));
      }
      final List<MenuModel> some = await db.getMenusByIds(<String>['m1', 'm2', 'm1', 'tidak-ada']);
      expect(some.map((MenuModel m) => m.id).toSet(), equals(<String>{'m1', 'm2'}));
      expect(some, hasLength(2));
      final List<MenuModel> many = await db.getMenusByIds(
        <String>[for (int i = 0; i < 1200; i++) 'm$i'],
      );
      expect(many, hasLength(1200));
      expect(await db.getMenusByIds(const <String>[]), isEmpty);
    });
  });

  group('Meja', () {
    test('replaceTables mengganti seluruh daftar dan mempertahankan urutan', () async {
      await db.replaceTables(<KasirTable>[
        const KasirTable(id: 't1', warungId: 'W', tableNumber: 'MEJA_01', qrPayload: 'ORDERMEJA|W|MEJA_01'),
        const KasirTable(id: 't2', warungId: 'W', tableNumber: 'MEJA_02', qrPayload: 'ORDERMEJA|W|MEJA_02'),
      ]);
      expect((await db.getTables()).map((KasirTable t) => t.tableNumber).toList(),
          equals(<String>['MEJA_01', 'MEJA_02']));
      await db.replaceTables(<KasirTable>[
        const KasirTable(id: 't9', warungId: 'W', tableNumber: 'MEJA_10', qrPayload: 'ORDERMEJA|W|MEJA_10'),
        const KasirTable(id: 't3', warungId: 'W', tableNumber: 'MEJA_03', qrPayload: 'ORDERMEJA|W|MEJA_03'),
      ]);
      final List<KasirTable> tables = await db.getTables();
      expect(tables.map((KasirTable t) => t.id).toList(), equals(<String>['t9', 't3']));
    });

    test('replaceTables atomik: id ganda membatalkan seluruh penggantian', () async {
      await db.replaceTables(<KasirTable>[
        const KasirTable(id: 'lama', warungId: 'W', tableNumber: 'MEJA_01', qrPayload: 'p'),
      ]);
      final Object error = await captureError(
        () => db.replaceTables(<KasirTable>[
          const KasirTable(id: 'x', warungId: 'W', tableNumber: 'A', qrPayload: 'p'),
          const KasirTable(id: 'x', warungId: 'W', tableNumber: 'B', qrPayload: 'p'),
        ]),
      );
      expect(error, isA<KasirException>());
      expect((await db.getTables()).single.id, 'lama');
    });
  });

  group('Pesanan: transaksi insert', () {
    test('order dan semua itemnya tersimpan; getOrder mengembalikan item berurutan', () async {
      final OrderModel order = _order(
        'o1',
        lines: const <_Line>[
          _Line('m1', 'Nasi Goreng', 2, 18000),
          _Line('m2', 'Es Teh', 1, 5000),
        ],
      );
      await db.insertOrder(order);
      final OrderModel? read = await db.getOrder('o1');
      expect(read, isNotNull);
      expect(read!.totalAmount, 41000);
      expect(read.items.map((OrderItemModel i) => i.menuName).toList(),
          equals(<String>['Nasi Goreng', 'Es Teh']));
      expect(read.items.first.notes, 'pedas');
      expect(read, equals(order));
      expect(await db.orderExists('o1'), isTrue);
      expect(await db.orderExists('x'), isFalse);
      expect(await db.getOrder('x'), isNull);
    });

    test('id ganda: DuplicateOrderException dan tidak ada data tambahan', () async {
      await db.insertOrder(_order('o1'));
      final Object error = await captureError(() => db.insertOrder(_order('o1')));
      expect(error, isA<DuplicateOrderException>());
      expect(await _count(db, 'orders'), 1);
      expect(await _count(db, 'order_items'), 1);
    });

    test('atomik: item gagal di tengah membatalkan seluruh pesanan (rollback)', () async {
      final OrderModel base = _order(
        'o1',
        lines: const <_Line>[_Line('m1', 'A', 1, 1000), _Line('m2', 'B', 1, 2000)],
      );
      // Dua item berbagi id yang sama sehingga insert item kedua melanggar PRIMARY KEY.
      final OrderModel bad = OrderModel(
        id: base.id,
        tableNumber: base.tableNumber,
        totalAmount: base.totalAmount,
        paymentMethod: base.paymentMethod,
        status: base.status,
        createdAt: base.createdAt,
        items: <OrderItemModel>[
          base.items[0],
          OrderItemModel(
            id: base.items[0].id,
            orderId: 'o1',
            menuId: 'm2',
            menuName: 'B',
            qty: 1,
            price: 2000,
          ),
        ],
      );
      expect(await captureError(() => db.insertOrder(bad)), isA<KasirException>());
      expect(await db.orderExists('o1'), isFalse);
      expect(await _count(db, 'orders'), 0);
      expect(await _count(db, 'order_items'), 0);
    });

    test('validasi: total tidak cocok, tanpa item, item beda order', () async {
      final OrderModel ok = _order('o1');
      final OrderModel wrongTotal = ok.copyWith(totalAmount: ok.totalAmount + 1);
      expect(await captureError(() => db.insertOrder(wrongTotal)), isA<KasirException>());

      final OrderModel noItems = ok.copyWith(items: const <OrderItemModel>[], totalAmount: 0);
      expect(await captureError(() => db.insertOrder(noItems)), isA<KasirException>());

      final OrderModel foreign = ok.copyWith(
        items: <OrderItemModel>[
          const OrderItemModel(
            id: 'z',
            orderId: 'order-lain',
            menuId: 'm1',
            menuName: 'Nasi',
            qty: 2,
            price: 18000,
          ),
        ],
      );
      expect(await captureError(() => db.insertOrder(foreign)), isA<KasirException>());
      expect(await _count(db, 'orders'), 0);
      expect(await _count(db, 'order_items'), 0);
    });

    test('created_at disimpan waktu lokal (tanpa Z) walau input UTC', () async {
      final DateTime localNoon = DateTime(2026, 11, 19, 12);
      await db.insertOrder(_order('o1', at: localNoon.toUtc()));
      final Database raw = await db.database;
      final List<Map<String, Object?>> rows =
          await raw.rawQuery('SELECT created_at FROM orders');
      final String stored = rows.single['created_at']! as String;
      expect(stored.endsWith('Z'), isFalse);
      expect(DateTime.parse(stored), localNoon);
    });
  });

  group('Pesanan: update status (hanya alur sah)', () {
    test('PENDING -> COOKING -> READY -> COMPLETED berhasil', () async {
      await db.insertOrder(_order('o1'));
      for (final String next in <String>['COOKING', 'READY', 'COMPLETED']) {
        await db.updateOrderStatus('o1', next);
        expect(await db.getOrderStatus('o1'), next);
      }
    });

    test('tidak boleh loncat', () async {
      await db.insertOrder(_order('o1'));
      for (final String target in <String>['READY', 'COMPLETED']) {
        final Object error = await captureError(() => db.updateOrderStatus('o1', target));
        expect(error, isA<InvalidStatusTransitionException>());
        expect(await db.getOrderStatus('o1'), 'PENDING');
      }
    });

    test('tidak boleh mundur atau diam di tempat', () async {
      await db.insertOrder(_order('o1', status: OrderStatus.ready));
      for (final String target in <String>['PENDING', 'COOKING', 'READY']) {
        expect(
          await captureError(() => db.updateOrderStatus('o1', target)),
          isA<InvalidStatusTransitionException>(),
          reason: 'target $target',
        );
      }
      expect(await db.getOrderStatus('o1'), 'READY');
    });

    test('COMPLETED adalah status akhir', () async {
      await db.insertOrder(_order('o1', status: OrderStatus.completed));
      expect(
        await captureError(() => db.updateOrderStatus('o1', 'PENDING')),
        isA<InvalidStatusTransitionException>(),
      );
      expect(await db.getOrderStatus('o1'), 'COMPLETED');
    });

    test('status asing ditolak; id tak dikenal -> OrderNotFoundException', () async {
      await db.insertOrder(_order('o1'));
      expect(
        await captureError(() => db.updateOrderStatus('o1', 'DONE')),
        isA<InvalidStatusTransitionException>(),
      );
      expect(
        await captureError(() => db.updateOrderStatus('tidak-ada', 'COOKING')),
        isA<OrderNotFoundException>(),
      );
      expect(await db.getOrderStatus('tidak-ada'), isNull);
    });

    test('pesan error menyebut status dalam Bahasa Indonesia', () async {
      await db.insertOrder(_order('o1'));
      final Object error = await captureError(() => db.updateOrderStatus('o1', 'READY'));
      expect((error as KasirException).message.contains('Menunggu'), isTrue);
      expect(error.message.contains('Siap diambil'), isTrue);
    });
  });

  group('Pesanan hari ini', () {
    test('batas hari lokal tepat: 00:00:00.000 masuk, 24:00 berikutnya tidak', () async {
      await db.insertOrder(_order('kemarin_akhir', at: DateTime(2026, 11, 18, 23, 59, 59, 999)));
      await db.insertOrder(_order('hari_awal', at: DateTime(2026, 11, 19)));
      await db.insertOrder(_order('hari_tengah', at: DateTime(2026, 11, 19, 12)));
      await db.insertOrder(_order('hari_akhir', at: DateTime(2026, 11, 19, 23, 59, 59, 999)));
      await db.insertOrder(_order('besok_awal', at: DateTime(2026, 11, 20)));
      final List<OrderModel> today = await db.getTodayOrders();
      expect(
        today.map((OrderModel o) => o.id).toList(),
        equals(<String>['hari_akhir', 'hari_tengah', 'hari_awal']), // terbaru dulu
      );
    });

    test('waktu UTC yang jatuh pada hari ini (lokal) ikut terhitung', () async {
      await db.insertOrder(_order('utc', at: DateTime(2026, 11, 19, 12).toUtc()));
      expect((await db.getTodayOrders()).map((OrderModel o) => o.id), contains('utc'));
    });

    test('getOrdersForDay untuk hari lain; item ikut terbawa', () async {
      await db.insertOrder(_order('kemarin', at: DateTime(2026, 11, 18, 15)));
      await db.insertOrder(_order('hari_ini'));
      final List<OrderModel> yesterday = await db.getOrdersForDay(DateTime(2026, 11, 18, 3));
      expect(yesterday.single.id, 'kemarin');
      expect(yesterday.single.items, hasLength(1));
      expect(await db.getOrdersForDay(DateTime(2026, 11, 1)), isEmpty);
    });

    test('tanpa pesanan menghasilkan daftar kosong', () async {
      expect(await db.getTodayOrders(), isEmpty);
    });
  });

  group('Omzet hari ini', () {
    test('SUM total hanya status COOKING, READY, COMPLETED hari ini', () async {
      await db.insertOrder(_order('p', lines: const <_Line>[_Line('m', 'x', 1, 10000)]));
      await db.insertOrder(
        _order('c', status: OrderStatus.cooking, lines: const <_Line>[_Line('m', 'x', 1, 20000)]),
      );
      await db.insertOrder(
        _order('r', status: OrderStatus.ready, lines: const <_Line>[_Line('m', 'x', 1, 30000)]),
      );
      await db.insertOrder(
        _order('d', status: OrderStatus.completed, lines: const <_Line>[_Line('m', 'x', 1, 40000)]),
      );
      await db.insertOrder(
        _order(
          'kemarin',
          at: DateTime(2026, 11, 18, 12),
          status: OrderStatus.completed,
          lines: const <_Line>[_Line('m', 'x', 1, 99999)],
        ),
      );
      expect(await db.getTodayRevenue(), 90000); // PENDING dan kemarin tidak dihitung
      expect(await db.getRevenueForDay(DateTime(2026, 11, 18)), 99999);
    });

    test('kosong menghasilkan 0 dan PENDING saja menghasilkan 0', () async {
      expect(await db.getTodayRevenue(), 0);
      await db.insertOrder(_order('p'));
      expect(await db.getTodayRevenue(), 0);
    });

    test('naik setelah status berubah dari PENDING ke COOKING', () async {
      await db.insertOrder(_order('o1')); // 36000
      expect(await db.getTodayRevenue(), 0);
      await db.updateOrderStatus('o1', OrderStatus.cooking);
      expect(await db.getTodayRevenue(), 36000);
    });

    test('batas hari lokal berlaku juga untuk omzet (00:00:00.000 masuk, 24:00 tidak)', () async {
      OrderModel done(String id, DateTime at, int price) => _order(
            id,
            at: at,
            status: OrderStatus.completed,
            lines: <_Line>[_Line('m', 'x', 1, price)],
          );
      await db.insertOrder(done('kemarin_akhir', DateTime(2026, 11, 18, 23, 59, 59, 999), 1));
      await db.insertOrder(done('hari_awal', DateTime(2026, 11, 19), 10));
      await db.insertOrder(done('hari_akhir', DateTime(2026, 11, 19, 23, 59, 59, 999), 100));
      await db.insertOrder(done('besok_awal', DateTime(2026, 11, 20), 1000));
      expect(await db.getTodayRevenue(), 110);
    });

    test('daftar status omzet konsisten dengan aturan OrderStatus', () {
      expect(
        DatabaseHelper.revenueStatuses.toSet(),
        equals(OrderStatus.flow.where(OrderStatus.countsTowardRevenue).toSet()),
      );
    });
  });

  group('Menu terlaris hari ini', () {
    Future<void> seed() async {
      await db.insertOrder(
        _order('o1', lines: const <_Line>[
          _Line('nasi', 'Nasi', 3, 1000),
          _Line('bakso', 'Bakso', 4, 1000),
          _Line('kopi', 'Kopi', 1, 1000),
        ]),
      );
      await db.insertOrder(
        _order('o2', status: OrderStatus.completed, lines: const <_Line>[
          _Line('nasi', 'Nasi', 2, 1000),
          _Line('soto', 'Soto', 4, 1000),
          _Line('esteh', 'Es Teh', 1, 1000),
          _Line('mie', 'Mie', 1, 1000),
          _Line('roti', 'Roti', 1, 1000),
        ]),
      );
      await db.insertOrder(
        _order('kemarin', at: DateTime(2026, 11, 18, 12), lines: const <_Line>[_Line('roti', 'Roti', 50, 1000)]),
      );
    }

    test('SUM qty menurun, seri berdasarkan nama, top 5, hanya hari ini', () async {
      await seed();
      final List<TopMenu> top = await db.getTopMenusToday();
      expect(
        top.map((TopMenu t) => '${t.menuName}:${t.totalQty}').toList(),
        equals(<String>['Nasi:5', 'Bakso:4', 'Soto:4', 'Es Teh:1', 'Kopi:1']),
      );
      expect(top, hasLength(5));
    });

    test('limit dapat diubah; pesanan PENDING ikut dihitung (spec tidak memfilter status)', () async {
      await seed(); // o1 berstatus PENDING
      final List<TopMenu> top = await db.getTopMenusToday(limit: 2);
      expect(top.map((TopMenu t) => t.menuName).toList(), equals(<String>['Nasi', 'Bakso']));
    });

    test('batas hari lokal berlaku juga untuk menu terlaris', () async {
      await db.insertOrder(
        _order('kemarin_akhir', at: DateTime(2026, 11, 18, 23, 59, 59, 999), lines: const <_Line>[_Line('a', 'Kemarin', 9, 1)]),
      );
      await db.insertOrder(
        _order('hari_awal', at: DateTime(2026, 11, 19), lines: const <_Line>[_Line('b', 'Hari Awal', 2, 1)]),
      );
      await db.insertOrder(
        _order('besok_awal', at: DateTime(2026, 11, 20), lines: const <_Line>[_Line('c', 'Besok', 9, 1)]),
      );
      final List<TopMenu> top = await db.getTopMenusToday();
      expect(top.map((TopMenu t) => t.menuName).toList(), equals(<String>['Hari Awal']));
    });

    test('hari lain dan hari kosong', () async {
      await seed();
      final List<TopMenu> yesterday = await db.getTopMenusForDay(DateTime(2026, 11, 18));
      expect(yesterday.single.menuName, 'Roti');
      expect(yesterday.single.totalQty, 50);
      expect(await db.getTopMenusForDay(DateTime(2026, 1, 1)), isEmpty);
    });
  });

  group('Sinkronisasi', () {
    test('getUnsyncedOrders: hanya is_synced = 0, terlama dulu, lengkap dengan item', () async {
      await db.insertOrder(_order('b', at: DateTime(2026, 11, 19, 11)));
      await db.insertOrder(_order('a', at: DateTime(2026, 11, 18, 9)));
      await db.insertOrder(_order('sudah', at: DateTime(2026, 11, 19, 8), isSynced: true));
      final List<OrderModel> pending = await db.getUnsyncedOrders();
      expect(pending.map((OrderModel o) => o.id).toList(), equals(<String>['a', 'b']));
      expect(pending.first.items, hasLength(1));
      expect(await db.countUnsyncedOrders(), 2);
    });

    test('markSynced per order, idempoten, false untuk id tak dikenal', () async {
      await db.insertOrder(_order('o1'));
      await db.insertOrder(_order('o2'));
      expect(await db.markSynced('o1'), isTrue);
      expect((await db.getUnsyncedOrders()).map((OrderModel o) => o.id).toList(), equals(<String>['o2']));
      expect(await db.markSynced('o1'), isTrue); // kedua kali tidak merusak
      expect(await db.countUnsyncedOrders(), 1);
      expect(await db.markSynced('tidak-ada'), isFalse);
      expect((await db.getOrder('o1'))?.isSynced, isTrue);
      expect(await db.markSynced('o2'), isTrue);
      expect(await db.getUnsyncedOrders(), isEmpty);
    });

    test('perubahan status tidak mengubah is_synced', () async {
      await db.insertOrder(_order('o1'));
      await db.markSynced('o1');
      await db.updateOrderStatus('o1', OrderStatus.cooking);
      expect((await db.getOrder('o1'))?.isSynced, isTrue);
    });
  });
}
