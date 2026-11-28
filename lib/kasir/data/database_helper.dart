import 'dart:async';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../shared/models/menu_model.dart';
import '../../shared/models/order_item_model.dart';
import '../../shared/models/order_model.dart';
import 'kasir_data_types.dart';

/// Akses SQLite Kasir (sqflite). Semua method melempar [KasirException]
/// berpesan Bahasa Indonesia; tidak ada exception database mentah yang bocor.
class DatabaseHelper {
  DatabaseHelper({
    DatabaseFactory? databaseFactory,
    String? path,
    DateTime Function()? now,
  })  : _factoryOverride = databaseFactory,
        _pathOverride = path,
        _now = now ?? DateTime.now;

  /// Versi skema saat ini.
  static const int schemaVersion = 1;

  /// Nama berkas database.
  static const String fileName = 'ordermeja_kasir.db';

  /// Status yang dihitung sebagai omzet (PENDING tidak dihitung).
  static const List<String> revenueStatuses = <String>[
    OrderStatus.cooking,
    OrderStatus.ready,
    OrderStatus.completed,
  ];

  final DatabaseFactory? _factoryOverride;
  final String? _pathOverride;
  final DateTime Function() _now;

  Database? _db;
  Future<Database>? _opening;

  // ===========================================================================
  // Koneksi dan skema
  // ===========================================================================

  /// Database terbuka (dibuka malas, aman dipanggil bersamaan).
  Future<Database> get database async {
    final Database? ready = _db;
    if (ready != null) {
      return ready;
    }
    final Future<Database> pending = _opening ??= _open();
    try {
      final Database opened = await pending;
      _db = opened;
      return opened;
    } catch (_) {
      if (identical(_opening, pending)) {
        _opening = null; // izinkan percobaan ulang
      }
      rethrow;
    }
  }

  Future<void> close() async {
    final Database? db = _db;
    _db = null;
    _opening = null;
    await db?.close();
  }

  Future<Database> _open() async {
    final DatabaseFactory factory = _factoryOverride ?? databaseFactory;
    final String dbPath =
        _pathOverride ?? p.join(await factory.getDatabasesPath(), fileName);
    return factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: _onConfigure,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      ),
    );
  }

  Future<void> _onConfigure(Database db) async {
    await db.execute('PRAGMA foreign_keys = ON');
  }

  Future<void> _onCreate(Database db, int version) async {
    final Batch batch = db.batch();
    batch.execute('''
CREATE TABLE kasir_config (
  id INTEGER PRIMARY KEY,
  warung_id TEXT NOT NULL DEFAULT 'WARUNG_01',
  warung_name TEXT NOT NULL,
  pin_code TEXT NOT NULL,
  qris_image_path TEXT
)''');
    batch.execute('''
CREATE TABLE menus (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  category TEXT NOT NULL,
  price INTEGER NOT NULL,
  image_path TEXT,
  is_available INTEGER NOT NULL DEFAULT 1 CHECK (is_available IN (0, 1)),
  updated_at TEXT
)''');
    batch.execute('''
CREATE TABLE tables (
  id TEXT PRIMARY KEY,
  warung_id TEXT NOT NULL,
  table_number TEXT NOT NULL,
  qr_payload TEXT NOT NULL
)''');
    batch.execute('''
CREATE TABLE orders (
  id TEXT PRIMARY KEY,
  table_number TEXT NOT NULL,
  total_amount INTEGER NOT NULL,
  payment_method TEXT NOT NULL CHECK (payment_method IN ('CASH', 'QRIS')),
  payment_proof_path TEXT,
  status TEXT NOT NULL
    CHECK (status IN ('PENDING', 'COOKING', 'READY', 'COMPLETED')),
  created_at TEXT NOT NULL,
  is_synced INTEGER NOT NULL DEFAULT 0 CHECK (is_synced IN (0, 1))
)''');
    batch.execute('''
CREATE TABLE order_items (
  id TEXT PRIMARY KEY,
  order_id TEXT NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
  menu_id TEXT NOT NULL,
  menu_name TEXT NOT NULL,
  qty INTEGER NOT NULL,
  price INTEGER NOT NULL,
  notes TEXT
)''');
    batch.execute('CREATE INDEX idx_orders_created_at ON orders (created_at)');
    batch.execute('CREATE INDEX idx_orders_is_synced ON orders (is_synced)');
    batch.execute(
      'CREATE INDEX idx_order_items_order_id ON order_items (order_id)',
    );
    await batch.commit(noResult: true);
  }

  /// Migrasi bertahap. Versi 1 adalah skema awal sehingga belum ada langkah;
  /// tambahkan `case` per versi baru di sini.
  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    for (int version = oldVersion + 1; version <= newVersion; version++) {
      switch (version) {
        default:
          break;
      }
    }
  }

  Future<T> _run<T>(String action, Future<T> Function(Database db) body) async {
    try {
      final Database db = await database;
      return await body(db);
    } on KasirException {
      rethrow;
    } catch (e) {
      throw KasirException(
        'Gagal $action. Coba lagi atau mulai ulang aplikasi.',
        cause: e,
      );
    }
  }

  // ===========================================================================
  // Konfigurasi toko
  // ===========================================================================

  /// Konfigurasi toko, atau null bila belum pernah Setup Toko.
  Future<KasirConfig?> getConfig() {
    return _run('membaca konfigurasi toko', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'kasir_config',
        where: 'id = ?',
        whereArgs: <Object?>[KasirConfig.singletonId],
        limit: 1,
      );
      return rows.isEmpty ? null : KasirConfig.fromMap(rows.first);
    });
  }

  /// Menyimpan (atau mengganti) satu-satunya baris konfigurasi.
  Future<void> saveConfig(KasirConfig config) {
    return _run('menyimpan konfigurasi toko', (Database db) async {
      final Map<String, Object?> map = config.toMap()
        ..['id'] = KasirConfig.singletonId;
      await db.insert(
        'kasir_config',
        map,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// Mengubah path gambar QRIS (null menghapusnya). False bila belum ada config.
  Future<bool> updateQrisImagePath(String? path) {
    return _run('menyimpan gambar QRIS', (Database db) async {
      final int count = await db.update(
        'kasir_config',
        <String, Object?>{'qris_image_path': path},
        where: 'id = ?',
        whereArgs: <Object?>[KasirConfig.singletonId],
      );
      return count == 1;
    });
  }

  // ===========================================================================
  // Menu
  // ===========================================================================

  static const String _menuOrder =
      'category COLLATE NOCASE ASC, name COLLATE NOCASE ASC';

  Future<List<MenuModel>> getMenus({bool onlyAvailable = false}) {
    return _run('membaca daftar menu', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'menus',
        where: onlyAvailable ? 'is_available = 1' : null,
        orderBy: _menuOrder,
      );
      return rows.map(MenuModel.fromMap).toList(growable: false);
    });
  }

  Future<MenuModel?> getMenu(String id) {
    return _run('membaca menu', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'menus',
        where: 'id = ?',
        whereArgs: <Object?>[id],
        limit: 1,
      );
      return rows.isEmpty ? null : MenuModel.fromMap(rows.first);
    });
  }

  /// Menu untuk sekumpulan id (id yang tidak ada tidak ikut dikembalikan).
  Future<List<MenuModel>> getMenusByIds(Iterable<String> ids) {
    return _run('membaca menu', (Database db) async {
      final List<String> unique = ids.toSet().toList();
      final List<MenuModel> result = <MenuModel>[];
      for (int i = 0; i < unique.length; i += _chunkSize) {
        final List<String> chunk = unique.sublist(
          i,
          min(i + _chunkSize, unique.length),
        );
        final List<Map<String, Object?>> rows = await db.query(
          'menus',
          where: 'id IN (${_placeholders(chunk.length)})',
          whereArgs: chunk,
        );
        result.addAll(rows.map(MenuModel.fromMap));
      }
      return result;
    });
  }

  /// Menambah menu baru; `updatedAt` diisi waktu sekarang.
  Future<MenuModel> insertMenu(MenuModel menu) {
    return _run('menyimpan menu', (Database db) async {
      final MenuModel stamped = menu.copyWith(
        updatedAt: _now().toIso8601String(),
      );
      await db.insert(
        'menus',
        stamped.toMap(),
        conflictAlgorithm: ConflictAlgorithm.abort,
      );
      return stamped;
    });
  }

  /// Mengganti seluruh isi baris menu. False bila id tidak ada.
  Future<bool> updateMenu(MenuModel menu) {
    return _run('memperbarui menu', (Database db) async {
      final MenuModel stamped = menu.copyWith(
        updatedAt: _now().toIso8601String(),
      );
      final int count = await db.update(
        'menus',
        stamped.toMap(),
        where: 'id = ?',
        whereArgs: <Object?>[menu.id],
      );
      return count == 1;
    });
  }

  Future<bool> setMenuAvailability(String id, {required bool isAvailable}) {
    return _run('memperbarui stok menu', (Database db) async {
      final int count = await db.update(
        'menus',
        <String, Object?>{
          'is_available': isAvailable ? 1 : 0,
          'updated_at': _now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: <Object?>[id],
      );
      return count == 1;
    });
  }

  Future<bool> deleteMenu(String id) {
    return _run('menghapus menu', (Database db) async {
      final int count = await db.delete(
        'menus',
        where: 'id = ?',
        whereArgs: <Object?>[id],
      );
      return count == 1;
    });
  }

  // ===========================================================================
  // Meja
  // ===========================================================================

  /// Mengganti seluruh daftar meja dalam satu transaksi.
  Future<void> replaceTables(List<KasirTable> tables) {
    return _run('menyimpan daftar meja', (Database db) async {
      await db.transaction((Transaction txn) async {
        await txn.delete('tables');
        for (final KasirTable table in tables) {
          await txn.insert(
            'tables',
            table.toMap(),
            conflictAlgorithm: ConflictAlgorithm.abort,
          );
        }
      });
    });
  }

  /// Daftar meja sesuai urutan penyimpanan.
  Future<List<KasirTable>> getTables() {
    return _run('membaca daftar meja', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'tables',
        orderBy: 'rowid ASC',
      );
      return rows.map(KasirTable.fromMap).toList(growable: false);
    });
  }

  // ===========================================================================
  // Pesanan
  // ===========================================================================

  /// Menyimpan pesanan beserta item-itemnya dalam SATU transaksi: bila ada
  /// yang gagal, tidak ada yang tersimpan.
  ///
  /// Melempar [DuplicateOrderException] bila id sudah ada, dan
  /// [KasirException] bila total tidak sama dengan jumlah item, item kosong,
  /// atau item tidak cocok dengan id pesanan.
  Future<void> insertOrder(OrderModel order) {
    return _run('menyimpan pesanan', (Database db) async {
      if (order.items.isEmpty) {
        throw const KasirException('Pesanan harus memiliki minimal satu item.');
      }
      int computed = 0;
      for (final OrderItemModel item in order.items) {
        if (item.orderId != order.id) {
          throw const KasirException(
            'Item pesanan tidak cocok dengan ID pesanan.',
          );
        }
        computed += item.subtotal;
      }
      if (computed != order.totalAmount) {
        throw KasirException(
          'Total pesanan (${order.totalAmount}) tidak sama dengan jumlah '
          'harga item ($computed).',
        );
      }
      await db.transaction((Transaction txn) async {
        final List<Map<String, Object?>> existing = await txn.query(
          'orders',
          columns: <String>['id'],
          where: 'id = ?',
          whereArgs: <Object?>[order.id],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          throw DuplicateOrderException(order.id);
        }
        // Simpan dalam waktu lokal agar perbandingan "hari ini" konsisten.
        final Map<String, Object?> row = order.toMap()
          ..['created_at'] = order.createdAt.toLocal().toIso8601String();
        await txn.insert(
          'orders',
          row,
          conflictAlgorithm: ConflictAlgorithm.abort,
        );
        for (final OrderItemModel item in order.items) {
          await txn.insert(
            'order_items',
            item.toMap(),
            conflictAlgorithm: ConflictAlgorithm.abort,
          );
        }
      });
    });
  }

  Future<bool> orderExists(String orderId) {
    return _run('memeriksa pesanan', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'orders',
        columns: <String>['id'],
        where: 'id = ?',
        whereArgs: <Object?>[orderId],
        limit: 1,
      );
      return rows.isNotEmpty;
    });
  }

  /// Status pesanan langsung dari SQLite (dipakai membalas RECONNECT_SESSION).
  Future<String?> getOrderStatus(String orderId) {
    return _run('membaca status pesanan', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'orders',
        columns: <String>['status'],
        where: 'id = ?',
        whereArgs: <Object?>[orderId],
        limit: 1,
      );
      return rows.isEmpty ? null : rows.first['status'] as String?;
    });
  }

  Future<OrderModel?> getOrder(String orderId) {
    return _run('membaca pesanan', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'orders',
        where: 'id = ?',
        whereArgs: <Object?>[orderId],
        limit: 1,
      );
      final List<OrderModel> orders = await _ordersFromRows(db, rows);
      return orders.isEmpty ? null : orders.first;
    });
  }

  /// Mengubah status. Hanya langkah maju satu tingkat yang sah
  /// (PENDING, COOKING, READY, COMPLETED); selain itu melempar
  /// [InvalidStatusTransitionException]. Id tak dikenal melempar
  /// [OrderNotFoundException]. Baca dan tulis terjadi dalam satu transaksi.
  Future<void> updateOrderStatus(String orderId, String newStatus) {
    return _run('memperbarui status pesanan', (Database db) async {
      await db.transaction((Transaction txn) async {
        final List<Map<String, Object?>> rows = await txn.query(
          'orders',
          columns: <String>['status'],
          where: 'id = ?',
          whereArgs: <Object?>[orderId],
          limit: 1,
        );
        if (rows.isEmpty) {
          throw OrderNotFoundException(orderId);
        }
        final String current = rows.first['status'] as String;
        if (!OrderStatus.canTransition(current, newStatus)) {
          throw InvalidStatusTransitionException(current, newStatus);
        }
        final int count = await txn.update(
          'orders',
          <String, Object?>{'status': newStatus},
          where: 'id = ? AND status = ?',
          whereArgs: <Object?>[orderId, current],
        );
        if (count != 1) {
          throw const KasirException(
            'Status pesanan berubah oleh proses lain. Muat ulang daftar pesanan.',
          );
        }
      });
    });
  }

  /// Pesanan pada hari lokal [day], terbaru lebih dulu, lengkap dengan item.
  Future<List<OrderModel>> getOrdersForDay(DateTime day) {
    return _run('membaca pesanan hari ini', (Database db) async {
      final _DayRange range = _DayRange.of(day);
      final List<Map<String, Object?>> rows = await db.query(
        'orders',
        where: 'created_at >= ? AND created_at < ?',
        whereArgs: <Object?>[range.start, range.end],
        orderBy: 'created_at DESC, id ASC',
      );
      return _ordersFromRows(db, rows);
    });
  }

  Future<List<OrderModel>> getTodayOrders() => getOrdersForDay(_now());

  /// Omzet hari lokal [day]: SUM(total_amount) status COOKING, READY, COMPLETED.
  Future<int> getRevenueForDay(DateTime day) {
    return _run('menghitung omzet', (Database db) async {
      final _DayRange range = _DayRange.of(day);
      final List<Map<String, Object?>> rows = await db.rawQuery(
        'SELECT COALESCE(SUM(total_amount), 0) AS total FROM orders '
        'WHERE created_at >= ? AND created_at < ? '
        'AND status IN (${_placeholders(revenueStatuses.length)})',
        <Object?>[range.start, range.end, ...revenueStatuses],
      );
      return (rows.first['total'] as num?)?.toInt() ?? 0;
    });
  }

  Future<int> getTodayRevenue() => getRevenueForDay(_now());

  /// Menu terlaris hari lokal [day]: SUM(qty) dari order_items, menurun,
  /// seri diurutkan nama. Semua status ikut dihitung (sesuai spec).
  Future<List<TopMenu>> getTopMenusForDay(DateTime day, {int limit = 5}) {
    return _run('menghitung menu terlaris', (Database db) async {
      final _DayRange range = _DayRange.of(day);
      final List<Map<String, Object?>> rows = await db.rawQuery(
        'SELECT oi.menu_id AS menu_id, MAX(oi.menu_name) AS menu_name, '
        'SUM(oi.qty) AS total_qty '
        'FROM order_items oi JOIN orders o ON o.id = oi.order_id '
        'WHERE o.created_at >= ? AND o.created_at < ? '
        'GROUP BY oi.menu_id '
        'ORDER BY total_qty DESC, menu_name COLLATE NOCASE ASC, menu_id ASC '
        'LIMIT ?',
        <Object?>[range.start, range.end, limit],
      );
      return rows
          .map(
            (Map<String, Object?> row) => TopMenu(
              menuId: row['menu_id'] as String,
              menuName: row['menu_name'] as String,
              totalQty: (row['total_qty'] as num).toInt(),
            ),
          )
          .toList(growable: false);
    });
  }

  Future<List<TopMenu>> getTopMenusToday({int limit = 5}) =>
      getTopMenusForDay(_now(), limit: limit);

  // ===========================================================================
  // Sinkronisasi (Tutup Buku)
  // ===========================================================================

  /// Pesanan dengan is_synced = 0, terlama lebih dulu, lengkap dengan item.
  Future<List<OrderModel>> getUnsyncedOrders() {
    return _run('membaca pesanan yang belum disinkronkan', (Database db) async {
      final List<Map<String, Object?>> rows = await db.query(
        'orders',
        where: 'is_synced = 0',
        orderBy: 'created_at ASC, id ASC',
      );
      return _ordersFromRows(db, rows);
    });
  }

  Future<int> countUnsyncedOrders() {
    return _run('menghitung pesanan belum sinkron', (Database db) async {
      final List<Map<String, Object?>> rows = await db.rawQuery(
        'SELECT COUNT(*) AS total FROM orders WHERE is_synced = 0',
      );
      return (rows.first['total'] as num).toInt();
    });
  }

  /// Menandai satu pesanan sudah tersinkron. False bila id tidak ada.
  Future<bool> markSynced(String orderId) {
    return _run('menandai pesanan tersinkron', (Database db) async {
      final int count = await db.update(
        'orders',
        <String, Object?>{'is_synced': 1},
        where: 'id = ?',
        whereArgs: <Object?>[orderId],
      );
      return count == 1;
    });
  }

  // ===========================================================================
  // Util
  // ===========================================================================

  /// Batas aman jumlah variabel per query (SQLite membatasi 999).
  static const int _chunkSize = 500;

  static String _placeholders(int count) =>
      List<String>.filled(count, '?').join(',');

  Future<List<OrderModel>> _ordersFromRows(
    DatabaseExecutor db,
    List<Map<String, Object?>> rows,
  ) async {
    if (rows.isEmpty) {
      return <OrderModel>[];
    }
    final List<String> ids = rows
        .map((Map<String, Object?> row) => row['id'] as String)
        .toList();
    final Map<String, List<OrderItemModel>> itemsByOrder =
        <String, List<OrderItemModel>>{};
    for (int i = 0; i < ids.length; i += _chunkSize) {
      final List<String> chunk = ids.sublist(i, min(i + _chunkSize, ids.length));
      final List<Map<String, Object?>> itemRows = await db.query(
        'order_items',
        where: 'order_id IN (${_placeholders(chunk.length)})',
        whereArgs: chunk,
        orderBy: 'rowid ASC',
      );
      for (final Map<String, Object?> itemRow in itemRows) {
        itemsByOrder
            .putIfAbsent(itemRow['order_id'] as String, () => <OrderItemModel>[])
            .add(OrderItemModel.fromMap(itemRow));
      }
    }
    return rows
        .map(
          (Map<String, Object?> row) => OrderModel.fromMap(
            row,
            items: itemsByOrder[row['id'] as String] ??
                const <OrderItemModel>[],
          ),
        )
        .toList(growable: false);
  }
}

/// Rentang satu hari kalender LOKAL sebagai string ISO 8601 (tanpa zona),
/// [start, end). Perbandingan string valid karena semua `created_at` disimpan
/// dengan format yang sama.
class _DayRange {
  const _DayRange(this.start, this.end);

  factory _DayRange.of(DateTime day) {
    final DateTime local = day.toLocal();
    final DateTime start = DateTime(local.year, local.month, local.day);
    final DateTime end = DateTime(local.year, local.month, local.day + 1);
    return _DayRange(start.toIso8601String(), end.toIso8601String());
  }

  final String start;
  final String end;
}
