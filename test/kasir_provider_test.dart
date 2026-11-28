import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/database_helper.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';
import 'package:ordermeja/kasir/data/pin_attempt_store.dart';
import 'package:ordermeja/kasir/data/pin_hasher.dart';
import 'package:ordermeja/kasir/providers/kasir_provider.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/memory_pin_attempt_store.dart';

const String _pin = '482913';
const String _wrong = '111111';

/// Satu "perangkat": berkas database + penyimpanan percobaan PIN + jam palsu.
/// [open] membuat provider baru di atas keadaan yang sama, meniru menutup lalu
/// membuka kembali aplikasi.
class _Device {
  _Device(this.dir, this.path);

  final Directory dir;
  final String path;
  final MemoryPinAttemptStore store = MemoryPinAttemptStore();
  DateTime clock = DateTime(2026, 11, 19, 10, 0);
  final List<KasirProvider> providers = <KasirProvider>[];
  final List<DatabaseHelper> helpers = <DatabaseHelper>[];

  DatabaseHelper helper() {
    final DatabaseHelper db = DatabaseHelper(
      databaseFactory: databaseFactoryFfi,
      path: path,
      now: () => clock,
    );
    helpers.add(db);
    return db;
  }

  Future<KasirProvider> open({DatabaseHelper? database, PinAttemptStore? pinStore}) async {
    final KasirProvider provider = KasirProvider(
      database: database ?? helper(),
      pinStore: pinStore ?? store,
      now: () => clock,
    );
    providers.add(provider);
    await provider.initialize();
    return provider;
  }

  Future<void> dispose() async {
    for (final KasirProvider provider in providers) {
      provider.dispose();
    }
    for (final DatabaseHelper db in helpers) {
      await db.close();
    }
    await dir.delete(recursive: true);
  }
}

Future<_Device> _newDevice() async {
  final Directory dir = await Directory.systemTemp.createTemp('ordermeja_prov_');
  return _Device(dir, '${dir.path}/kasir.db');
}

Future<KasirProvider> _setupDone(_Device device) async {
  final KasirProvider provider = await device.open();
  final String? error = await provider.setupStore(
    warungName: 'Warung Bu Siti',
    warungId: 'WARUNG_01',
    pin: _pin,
    confirmPin: _pin,
  );
  expect(error, isNull);
  return provider;
}

void main() {
  sqfliteFfiInit();

  late _Device device;
  setUp(() async => device = await _newDevice());
  tearDown(() => device.dispose());

  group('Setup Toko', () {
    test('database kosong -> needsSetup, belum login', () async {
      final KasirProvider provider = await device.open();
      expect(provider.isInitialized, isTrue);
      expect(provider.needsSetup, isTrue);
      expect(provider.isLoggedIn, isFalse);
      expect(provider.initError, isNull);
    });

    test('validasi input mengembalikan pesan Indonesia dan tidak menyimpan apa pun', () async {
      final KasirProvider provider = await device.open();
      Future<String?> setup({
        String name = 'Warung',
        String id = 'WARUNG_01',
        String pin = _pin,
        String confirm = _pin,
      }) =>
          provider.setupStore(warungName: name, warungId: id, pin: pin, confirmPin: confirm);

      expect((await setup(name: '   '))!.contains('Nama warung'), isTrue);
      expect((await setup(name: 'x' * 51))!.contains('50'), isTrue);
      expect((await setup(id: ''))!.contains('ID warung'), isTrue);
      expect((await setup(id: 'WARUNG|01'))!.contains('ID warung'), isTrue);
      expect((await setup(id: 'WARUNG 01'))!.contains('ID warung'), isTrue);
      expect((await setup(pin: '12345', confirm: '12345'))!.contains('6 digit'), isTrue);
      expect((await setup(pin: 'abcdef', confirm: 'abcdef'))!.contains('6 digit'), isTrue);
      expect((await setup(confirm: '000000'))!.contains('Konfirmasi PIN'), isTrue);

      expect(provider.needsSetup, isTrue);
      expect(provider.isLoggedIn, isFalse);
      expect(await device.helper().getConfig(), isNull);
    });

    test('sukses: config tersimpan, langsung masuk, nama dan ID ter-trim', () async {
      final KasirProvider provider = await device.open();
      final String? error = await provider.setupStore(
        warungName: '  Warung Bu Siti ',
        warungId: ' WARUNG_07 ',
        pin: _pin,
        confirmPin: _pin,
      );
      expect(error, isNull);
      expect(provider.isLoggedIn, isTrue);
      expect(provider.needsSetup, isFalse);
      expect(provider.warungName, 'Warung Bu Siti');
      expect(provider.warungId, 'WARUNG_07');
      final KasirConfig? saved = await device.helper().getConfig();
      expect(saved?.warungId, 'WARUNG_07');
    });

    test('PIN tersimpan sebagai salt:hash, bukan plaintext', () async {
      await _setupDone(device);
      final KasirConfig? saved = await device.helper().getConfig();
      expect(saved!.pinCode, isNot(equals(_pin)));
      expect(PinHasher.isValidStoredFormat(saved.pinCode), isTrue);
      expect(PinHasher.verify(_pin, saved.pinCode), isTrue);
      final Database raw = await device.helper().database;
      final List<Map<String, Object?>> rows = await raw.rawQuery('SELECT pin_code FROM kasir_config');
      expect(RegExp(r'^[0-9a-f]{32}:[0-9a-f]{64}$').hasMatch(rows.single['pin_code']! as String), isTrue);
    });

    test('setup ulang pada toko yang sudah ada ditolak dan tidak menimpa PIN', () async {
      final KasirProvider first = await _setupDone(device);
      first.logout();
      final String? error = await first.setupStore(
        warungName: 'Penimpa',
        warungId: 'LAIN',
        pin: '999999',
        confirmPin: '999999',
      );
      expect(error, isNotNull);
      final KasirConfig? saved = await device.helper().getConfig();
      expect(saved?.warungName, 'Warung Bu Siti');
      expect(PinHasher.verify(_pin, saved!.pinCode), isTrue);
    });
  });

  group('Tutup lalu buka kembali aplikasi', () {
    test('setelah Setup Toko, instans baru meminta PIN (tidak setup, tidak otomatis masuk)', () async {
      await _setupDone(device);
      final KasirProvider reopened = await device.open(); // restart: provider & koneksi baru
      expect(reopened.isInitialized, isTrue);
      expect(reopened.needsSetup, isFalse);
      expect(reopened.isLoggedIn, isFalse);
      expect(reopened.warungName, 'Warung Bu Siti');
      expect(await reopened.login(_pin), PinResult.success);
      expect(reopened.isLoggedIn, isTrue);
    });

    test('PIN salah setelah restart tetap ditolak', () async {
      await _setupDone(device);
      final KasirProvider reopened = await device.open();
      expect(await reopened.login(_wrong), PinResult.wrongPin);
      expect(reopened.isLoggedIn, isFalse);
    });
  });

  group('PIN salah dan jeda 30 detik', () {
    late KasirProvider provider;
    setUp(() async {
      await _setupDone(device);
      provider = await device.open();
    });

    test('sisa percobaan berkurang: 4, 3, 2, 1', () async {
      expect(provider.remainingAttempts, 5);
      for (int expected = 4; expected >= 1; expected--) {
        expect(await provider.login(_wrong), PinResult.wrongPin);
        expect(provider.remainingAttempts, expected);
        expect(provider.isLocked, isFalse);
      }
    });

    test('5 kali salah berturut-turut memicu jeda 30 detik', () async {
      for (int i = 0; i < 4; i++) {
        expect(await provider.login(_wrong), PinResult.wrongPin);
      }
      expect(provider.isLocked, isFalse);
      expect(await provider.login(_wrong), PinResult.locked); // percobaan ke-5
      expect(provider.isLocked, isTrue);
      expect(provider.lockRemainingSeconds, 30);
      expect(provider.isLoggedIn, isFalse);
    });

    test('selama jeda, PIN BENAR pun ditolak dan percobaan tidak dihitung', () async {
      for (int i = 0; i < 5; i++) {
        await provider.login(_wrong);
      }
      final int savesBefore = device.store.saveCount;
      expect(await provider.login(_pin), PinResult.locked);
      expect(await provider.login(_wrong), PinResult.locked);
      expect(provider.isLoggedIn, isFalse);
      expect(provider.failedAttempts, 0);
      expect(device.store.saveCount, savesBefore);
    });

    test('hitung mundur turun mengikuti waktu; setelah 30 detik bisa login lagi', () async {
      for (int i = 0; i < 5; i++) {
        await provider.login(_wrong);
      }
      device.clock = device.clock.add(const Duration(seconds: 10));
      expect(provider.lockRemainingSeconds, 20);
      device.clock = device.clock.add(const Duration(milliseconds: 19500));
      expect(provider.lockRemainingSeconds, 1); // dibulatkan ke atas
      expect(provider.isLocked, isTrue);
      device.clock = device.clock.add(const Duration(milliseconds: 500));
      expect(provider.isLocked, isFalse);
      expect(await provider.login(_pin), PinResult.success);
      expect(provider.isLoggedIn, isTrue);
    });

    test('setelah jeda berakhir, hitungan kembali 0 (5 percobaan baru)', () async {
      for (int i = 0; i < 5; i++) {
        await provider.login(_wrong);
      }
      device.clock = device.clock.add(const Duration(seconds: 31));
      expect(await provider.login(_wrong), PinResult.wrongPin);
      expect(provider.remainingAttempts, 4);
      expect(provider.isLocked, isFalse);
    });

    test('PIN benar mereset hitungan: 4 salah, benar, lalu 4 salah tidak terkunci', () async {
      for (int i = 0; i < 4; i++) {
        await provider.login(_wrong);
      }
      expect(await provider.login(_pin), PinResult.success);
      provider.logout();
      for (int i = 0; i < 4; i++) {
        expect(await provider.login(_wrong), PinResult.wrongPin);
      }
      expect(provider.isLocked, isFalse);
    });

    test('percobaan serentak: yang kedua mendapat busy dan tidak dihitung ganda', () async {
      final Future<PinResult> a = provider.login(_wrong);
      final Future<PinResult> b = provider.login(_wrong);
      expect(await a, PinResult.wrongPin);
      expect(await b, PinResult.busy);
      expect(provider.failedAttempts, 1);
    });

    test('listener diberi tahu pada setiap perubahan', () async {
      int notified = 0;
      provider.addListener(() => notified++);
      await provider.login(_wrong);
      expect(notified, greaterThanOrEqualTo(1));
    });
  });

  group('Jeda bertahan setelah aplikasi ditutup (tidak bisa dilewati dengan restart)', () {
    test('terkunci -> restart -> masih terkunci dengan sisa waktu yang benar', () async {
      await _setupDone(device);
      final KasirProvider first = await device.open();
      for (int i = 0; i < 5; i++) {
        await first.login(_wrong);
      }
      expect(first.isLocked, isTrue);
      device.clock = device.clock.add(const Duration(seconds: 12));

      final KasirProvider reopened = await device.open();
      expect(reopened.isLocked, isTrue);
      expect(reopened.lockRemainingSeconds, 18);
      expect(await reopened.login(_pin), PinResult.locked);

      device.clock = device.clock.add(const Duration(seconds: 18));
      expect(reopened.isLocked, isFalse);
      expect(await reopened.login(_pin), PinResult.success);
    });

    test('3 salah -> restart -> 2 salah lagi = terkunci (hitungan tidak ter-reset)', () async {
      await _setupDone(device);
      final KasirProvider first = await device.open();
      for (int i = 0; i < 3; i++) {
        await first.login(_wrong);
      }
      final KasirProvider reopened = await device.open();
      expect(reopened.failedAttempts, 3);
      expect(await reopened.login(_wrong), PinResult.wrongPin);
      expect(await reopened.login(_wrong), PinResult.locked);
    });

    test('jam perangkat dimundurkan: jeda dibatasi tidak lebih dari 30 detik', () async {
      await _setupDone(device);
      device.store.state = PinAttemptState(
        failedAttempts: 0,
        lockedUntil: device.clock.add(const Duration(hours: 5)),
      );
      final KasirProvider reopened = await device.open();
      expect(reopened.isLocked, isTrue);
      expect(reopened.lockRemainingSeconds, lessThanOrEqualTo(30));
    });

    test('jeda yang sudah lewat saat dibuka kembali tidak mengunci', () async {
      await _setupDone(device);
      device.store.state = PinAttemptState(
        failedAttempts: 2,
        lockedUntil: device.clock.subtract(const Duration(seconds: 1)),
      );
      final KasirProvider reopened = await device.open();
      expect(reopened.isLocked, isFalse);
      expect(reopened.failedAttempts, 0);
    });
  });

  group('Logout dan data', () {
    test('logout mengunci kembali dan mengosongkan data', () async {
      final KasirProvider provider = await _setupDone(device);
      expect(provider.isLoggedIn, isTrue);
      provider.logout();
      expect(provider.isLoggedIn, isFalse);
      expect(provider.menus, isEmpty);
      expect(provider.orders, isEmpty);
      expect(await provider.login(_pin), PinResult.success);
    });

    test('setelah login, menu dan pesanan hari ini dimuat dari database', () async {
      await _setupDone(device);
      final DatabaseHelper db = device.helper();
      await db.insertMenu(const MenuModel(id: 'm1', name: 'Nasi Goreng', category: 'Makanan', price: 18000));
      await db.insertOrder(
        OrderModel(
          id: 'o1',
          tableNumber: 'MEJA_04',
          totalAmount: 36000,
          paymentMethod: PaymentMethod.cash,
          status: OrderStatus.pending,
          createdAt: device.clock,
          items: const <OrderItemModel>[
            OrderItemModel(
              id: 'i1',
              orderId: 'o1',
              menuId: 'm1',
              menuName: 'Nasi Goreng',
              qty: 2,
              price: 18000,
            ),
          ],
        ),
      );
      final KasirProvider reopened = await device.open();
      expect(reopened.menus, isEmpty); // belum login: belum dimuat
      expect(await reopened.login(_pin), PinResult.success);
      expect(reopened.menus.single.name, 'Nasi Goreng');
      expect(reopened.orders.single.id, 'o1');
      expect(reopened.orders.single.items, hasLength(1));
      expect(reopened.dataError, isNull);
    });
  });

  group('Kegagalan database', () {
    test('database tidak terbaca: initError terisi dan Setup Toko TIDAK ditawarkan', () async {
      final DatabaseHelper broken = DatabaseHelper(
        databaseFactory: databaseFactoryFfi,
        path: '/proc/tidak_ada/x.db',
      );
      final KasirProvider provider = await device.open(database: broken);
      expect(provider.isInitialized, isTrue);
      expect(provider.initError, isNotNull);
      expect(provider.initError!.startsWith('Gagal'), isTrue);
      expect(provider.needsSetup, isFalse); // jangan sampai menimpa konfigurasi lama
      expect(provider.isLoggedIn, isFalse);
      expect(await provider.login(_pin), PinResult.notConfigured);
      await broken.close();
    });

    test('initialize dapat diulang setelah masalah teratasi', () async {
      await _setupDone(device);
      final KasirProvider provider = await device.open();
      await provider.initialize();
      expect(provider.initError, isNull);
      expect(provider.needsSetup, isFalse);
    });

    test('penyimpanan percobaan PIN yang rusak tidak membuat app crash', () async {
      await _setupDone(device);
      final KasirProvider provider = await device.open(pinStore: _BrokenStore());
      expect(provider.initError, isNull);
      expect(await provider.login(_wrong), PinResult.wrongPin);
      expect(await provider.login(_pin), PinResult.success);
    });
  });
}

class _BrokenStore implements PinAttemptStore {
  @override
  Future<PinAttemptState> load() async => throw const FileSystemException('rusak');

  @override
  Future<void> save(PinAttemptState state) async => throw const FileSystemException('rusak');
}
