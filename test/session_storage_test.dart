import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/pelanggan/data/session_storage.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

const List<OrderItemModel> _items = <OrderItemModel>[
  OrderItemModel(id: 'o1_0', orderId: 'o1', menuId: 'nasi', menuName: 'Nasi Goreng', qty: 2, price: 18000, notes: 'pedas'),
  OrderItemModel(id: 'o1_1', orderId: 'o1', menuId: 'teh', menuName: 'Es Teh', qty: 1, price: 5000),
];

ActiveSession _session({String status = OrderStatus.pending}) => ActiveSession(
      orderId: 'o1',
      warungId: 'WARUNG_01',
      tableNumber: 'MEJA_04',
      status: status,
      items: _items,
    );

Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

void main() {
  const SessionStorage storage = SessionStorage();

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('save dan load', () {
    test('kosong di awal', () async {
      expect(await storage.load(), isNull);
    });

    test('bolak-balik: semua field dan item kembali utuh', () async {
      await storage.save(_session());
      final ActiveSession? loaded = await storage.load();
      expect(loaded, isNotNull);
      expect(loaded!.orderId, 'o1');
      expect(loaded.warungId, 'WARUNG_01');
      expect(loaded.tableNumber, 'MEJA_04');
      expect(loaded.status, OrderStatus.pending);
      expect(loaded.items, equals(_items));
      expect(loaded.totalAmount, 2 * 18000 + 5000);
    });

    test('memakai key persis sesuai spec', () async {
      await storage.save(_session(status: OrderStatus.cooking));
      final SharedPreferences prefs = await _prefs();
      expect(prefs.getKeys(), equals(<String>{
        'active_order_id',
        'active_warung_id',
        'active_table_number',
        'active_order_status',
        'active_items_json',
      }));
      expect(prefs.getString('active_order_id'), 'o1');
      expect(prefs.getString('active_warung_id'), 'WARUNG_01');
      expect(prefs.getString('active_table_number'), 'MEJA_04');
      expect(prefs.getString('active_order_status'), 'COOKING');
      expect(prefs.getString('active_items_json')!.contains('Nasi Goreng'), isTrue);
    });

    test('bertahan setelah aplikasi dibuka kembali (data awal dari penyimpanan)', () async {
      await storage.save(_session(status: OrderStatus.ready));
      final Map<String, Object> snapshot = <String, Object>{
        for (final String key in (await _prefs()).getKeys()) key: (await _prefs()).get(key)!,
      };
      SharedPreferences.setMockInitialValues(snapshot); // "restart"
      final ActiveSession? restored = await storage.load();
      expect(restored?.status, OrderStatus.ready);
      expect(restored?.items, hasLength(2));
    });

    test('menimpa sesi lama', () async {
      await storage.save(_session());
      await storage.save(
        ActiveSession(orderId: 'o2', warungId: 'W2', tableNumber: 'MEJA_09', status: OrderStatus.pending, items: _items),
      );
      final ActiveSession? loaded = await storage.load();
      expect(loaded?.orderId, 'o2');
      expect(loaded?.tableNumber, 'MEJA_09');
    });
  });

  group('Dihapus saat COMPLETED', () {
    test('save sesi COMPLETED tidak menyimpan apa pun dan menghapus sesi lama', () async {
      await storage.save(_session());
      await storage.save(_session(status: OrderStatus.completed));
      expect(await storage.load(), isNull);
      expect((await _prefs()).getKeys(), isEmpty);
    });

    test('updateStatus ke COMPLETED menghapus semua key', () async {
      await storage.save(_session());
      await storage.updateStatus(OrderStatus.completed);
      expect((await _prefs()).getKeys(), isEmpty);
      expect(await storage.load(), isNull);
    });

    test('alur penuh: PENDING -> COOKING -> READY tersimpan, COMPLETED hilang', () async {
      await storage.save(_session());
      for (final String status in <String>[OrderStatus.cooking, OrderStatus.ready]) {
        await storage.updateStatus(status);
        expect((await storage.load())?.status, status);
      }
      await storage.updateStatus(OrderStatus.completed);
      expect(await storage.load(), isNull);
    });

    test('data lama berstatus COMPLETED di penyimpanan dibersihkan saat dibaca', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'active_order_id': 'o1',
        'active_warung_id': 'W',
        'active_table_number': 'MEJA_01',
        'active_order_status': 'COMPLETED',
        'active_items_json': '[]',
      });
      expect(await storage.load(), isNull);
      expect((await _prefs()).getKeys(), isEmpty);
    });
  });

  group('updateStatus', () {
    test('tanpa sesi tidak membuat data setengah jadi', () async {
      await storage.updateStatus(OrderStatus.cooking);
      expect((await _prefs()).getKeys(), isEmpty);
    });

    test('status tidak dikenal diabaikan', () async {
      await storage.save(_session());
      await storage.updateStatus('ASING');
      expect((await storage.load())?.status, OrderStatus.pending);
    });

    test('hanya mengubah status, item tetap', () async {
      await storage.save(_session());
      await storage.updateStatus(OrderStatus.cooking);
      expect((await storage.load())?.items, equals(_items));
    });
  });

  group('Data tidak lengkap atau rusak dianggap tidak ada dan dibersihkan', () {
    Future<void> expectCleared() async {
      expect(await storage.load(), isNull);
      expect((await _prefs()).getKeys(), isEmpty);
    }

    test('sebagian key hilang', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{'active_order_id': 'o1', 'active_warung_id': 'W'});
      await expectCleared();
    });

    test('JSON item bukan JSON', () async {
      await storage.save(_session());
      await (await _prefs()).setString('active_items_json', '{bukan json');
      await expectCleared();
    });

    test('JSON item bukan daftar', () async {
      await storage.save(_session());
      await (await _prefs()).setString('active_items_json', '{"a":1}');
      await expectCleared();
    });

    test('item berisi data tidak valid', () async {
      await storage.save(_session());
      await (await _prefs()).setString('active_items_json', '[{"id":"x"}]');
      await expectCleared();
    });

    test('status tidak dikenal', () async {
      await storage.save(_session());
      await (await _prefs()).setString('active_order_status', 'BASI');
      await expectCleared();
    });

    test('nilai kosong', () async {
      await storage.save(_session());
      await (await _prefs()).setString('active_order_id', '');
      await expectCleared();
    });
  });

  group('clear', () {
    test('menghapus semua key sesi tanpa menyentuh data lain', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{'kunci_lain': 'aman'});
      await storage.save(_session());
      await storage.clear();
      final SharedPreferences prefs = await _prefs();
      expect(prefs.getKeys(), equals(<String>{'kunci_lain'}));
      expect(await storage.load(), isNull);
    });
  });
}
