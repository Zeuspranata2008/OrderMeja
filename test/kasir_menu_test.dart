import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:ordermeja/kasir/data/database_helper.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';
import 'package:ordermeja/kasir/providers/kasir_provider.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:ordermeja/shared/services/menu_sync_codec.dart';
import 'package:ordermeja/shared/services/nearby_p2p_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_image_store.dart';
import 'support/fake_nearby_transport.dart';
import 'support/fake_wakelock_controller.dart';
import 'support/memory_pin_attempt_store.dart';
import 'support/test_utils.dart';

const String _pin = '482913';

class _Env {
  _Env(this.dir);

  final Directory dir;
  late DatabaseHelper db;
  late FakeNearbyTransport fake;
  late NearbyP2PService service;
  late FakeImageStore images;
  late KasirProvider provider;
  int _ids = 0;

  static Future<_Env> create() async {
    final Directory dir = await Directory.systemTemp.createTemp('ordermeja_menu_');
    final _Env env = _Env(dir);
    await Directory('${dir.path}/img').create();
    env.db = DatabaseHelper(databaseFactory: databaseFactoryFfi, path: '${dir.path}/kasir.db');
    env.fake = FakeNearbyTransport();
    env.service = NearbyP2PService(
      transport: env.fake,
      documentsDirectory: () async => dir,
      pendingFileTimeout: const Duration(milliseconds: 150),
    );
    env.images = FakeImageStore(Directory('${dir.path}/img'));
    env.provider = KasirProvider(
      database: env.db,
      pinStore: MemoryPinAttemptStore(),
      p2p: env.service,
      wakelock: FakeWakelockController(),
      imageStore: env.images,
      idGenerator: () => 'menu-${++env._ids}',
    );
    await env.provider.initialize();
    final String? error = await env.provider.setupStore(
      warungName: 'Warung Bu Siti',
      warungId: 'WARUNG_01',
      pin: _pin,
      confirmPin: _pin,
    );
    expect(error, isNull);
    return env;
  }

  File sourceFile(String name, List<int> bytes) => File('${dir.path}/$name')..writeAsBytesSync(bytes);

  Future<void> openAndConnect(String id, {String table = 'MEJA_04'}) async {
    if (!provider.isWarungOpen) {
      await provider.openWarung(ensurePermissions: () async => true);
    }
    fake.advInitiated!(id, ConnectionInfo('PLG|WARUNG_01|$table|abc123', 'token', true));
    await waitFor(() => fake.accepted.contains(id), reason: 'accept $id');
    fake.advResult!(id, Status.CONNECTED);
    await waitFor(() => service.connectedClients.containsKey(id), reason: 'client $id');
    // Tunggu MENU_SYNC awal ke client ini.
    await waitFor(() => syncs(id).isNotEmpty, reason: 'MENU_SYNC awal $id');
  }

  List<P2pEnvelope> sent(String type, String to) => <P2pEnvelope>[
        for (final SentBytes s in fake.sentBytes)
          if (s.endpointId == to)
            if (decodeEnvelope(s.bytes) case final P2pEnvelope e when e.type == type) e,
      ];

  List<MenuSyncData> syncs(String to) =>
      sent(P2pMessageType.menuSync, to).map((P2pEnvelope e) => MenuSyncData.fromJson(e.data)).toList();

  List<OrderAck> acks(String to) =>
      sent(P2pMessageType.orderAck, to).map((P2pEnvelope e) => OrderAck.fromJson(e.data)).toList();

  void sendOrder(String endpoint, String menuId, {String orderId = 'order-1'}) {
    fake.simulateBytes(
      endpoint,
      encodeEnvelope(P2pMessageType.newOrder, <String, dynamic>{
        'orderId': orderId,
        'tableNumber': 'MEJA_04',
        'paymentMethod': 'CASH',
        'items': <Map<String, Object?>>[
          <String, Object?>{'menuId': menuId, 'qty': 2},
        ],
      }),
    );
  }

  Future<void> waitForAcks(String to, int count) async {
    await waitFor(() => acks(to).length >= count, reason: '$count ACK');
    await provider.waitUntilIdle();
  }

  Future<void> dispose() async {
    await service.dispose();
    provider.dispose();
    await db.close();
    await dir.delete(recursive: true);
  }
}

void main() {
  sqfliteFfiInit();

  late _Env env;
  setUp(() async => env = await _Env.create());
  tearDown(() => env.dispose());

  group('Tambah menu', () {
    test('tersimpan di sqflite dengan id dari generator dan muncul di daftar', () async {
      final String? error = await env.provider.saveMenu(
        name: '  Nasi Goreng ',
        category: ' Makanan ',
        price: 18000,
      );
      expect(error, isNull);
      final MenuModel? saved = await env.db.getMenu('menu-1');
      expect(saved, isNotNull);
      expect(saved!.name, 'Nasi Goreng'); // di-trim
      expect(saved.category, 'Makanan');
      expect(saved.price, 18000);
      expect(saved.isAvailable, isTrue);
      expect(saved.imagePath, isNull);
      expect(env.provider.menus.map((MenuModel m) => m.id), contains('menu-1'));
    });

    test('dengan foto: dikompres dan disimpan lewat ImageStore, path tercatat', () async {
      final File photo = env.sourceFile('foto.jpg', <int>[1, 2, 3]);
      expect(
        await env.provider.saveMenu(name: 'Soto', category: 'Makanan', price: 15000, newPhotoSourcePath: photo.path),
        isNull,
      );
      expect(env.images.savedMenu, hasLength(1));
      final MenuModel saved = (await env.db.getMenu('menu-1'))!;
      expect(saved.imagePath, env.images.savedMenu.single);
      expect(File(saved.imagePath!).existsSync(), isTrue);
    });

    test('perubahan otomatis di-broadcast ke SEMUA Client yang terhubung', () async {
      await env.openAndConnect('c1');
      await env.openAndConnect('c2', table: 'MEJA_05');
      final int initialVersion = env.syncs('c1').single.menuVersion;

      await env.provider.saveMenu(name: 'Es Teh', category: 'Minuman', price: 5000);
      for (final String id in <String>['c1', 'c2']) {
        final List<MenuSyncData> all = env.syncs(id);
        expect(all, hasLength(2), reason: id);
        expect(all.last.menus.map((MenuModel m) => m.name), contains('Es Teh'), reason: id);
        expect(all.last.menuVersion, greaterThan(initialVersion), reason: id);
      }
    });

    test('validasi: nama, kategori, harga -> pesan error, tidak ada yang tersimpan atau dikirim', () async {
      await env.openAndConnect('c1');
      final List<String?> errors = <String?>[
        await env.provider.saveMenu(name: '   ', category: 'K', price: 1000),
        await env.provider.saveMenu(name: 'x' * 61, category: 'K', price: 1000),
        await env.provider.saveMenu(name: 'N', category: '', price: 1000),
        await env.provider.saveMenu(name: 'N', category: 'k' * 31, price: 1000),
        await env.provider.saveMenu(name: 'N', category: 'K', price: 0),
        await env.provider.saveMenu(name: 'N', category: 'K', price: -5),
        await env.provider.saveMenu(name: 'N', category: 'K', price: KasirProvider.maxPrice + 1),
      ];
      expect(errors.every((String? e) => e != null), isTrue);
      expect(await env.db.getMenus(), isEmpty);
      expect(env.syncs('c1'), hasLength(1)); // hanya sinkron awal
      expect(env.images.savedMenu, isEmpty);
    });

    test('harga batas atas Rp 9.999.999 diterima', () async {
      expect(await env.provider.saveMenu(name: 'Mahal', category: 'K', price: KasirProvider.maxPrice), isNull);
    });

    test('foto gagal diproses: menu tidak tersimpan dan tidak ada broadcast', () async {
      await env.openAndConnect('c1');
      env.images.failMenu = true;
      final File photo = env.sourceFile('foto.jpg', <int>[1]);
      final String? error = await env.provider.saveMenu(
        name: 'Soto',
        category: 'Makanan',
        price: 15000,
        newPhotoSourcePath: photo.path,
      );
      expect(error, isNotNull);
      expect(await env.db.getMenus(), isEmpty);
      expect(env.syncs('c1'), hasLength(1));
    });

    test('gagal menyimpan ke database: foto baru dibersihkan (tidak ada foto yatim)', () async {
      await env.provider.saveMenu(name: 'A', category: 'K', price: 1000); // menu-1
      final _Env other = env; // id generator berikutnya menghasilkan menu-2; paksa bentrok
      await other.db.insertMenu(const MenuModel(id: 'menu-2', name: 'Bentrok', category: 'K', price: 1));
      final File photo = env.sourceFile('foto.jpg', <int>[1, 2]);
      final String? error = await env.provider.saveMenu(
        name: 'B',
        category: 'K',
        price: 2000,
        newPhotoSourcePath: photo.path,
      );
      expect(error, isNotNull);
      expect(env.images.savedMenu, hasLength(1));
      expect(env.images.deleted, contains(env.images.savedMenu.single));
      expect(File(env.images.savedMenu.single).existsSync(), isFalse);
      expect((await env.db.getMenu('menu-2'))!.name, 'Bentrok'); // tidak tertimpa
    });

    test('tanpa Client terhubung dan warung belum pernah dibuka: tetap berhasil tanpa error', () async {
      expect(await env.provider.saveMenu(name: 'A', category: 'K', price: 1000), isNull);
      expect(env.fake.sentBytes, isEmpty);
      expect(env.provider.p2pError, isNull);
    });
  });

  group('Edit menu', () {
    setUp(() async {
      await env.provider.saveMenu(name: 'Nasi Goreng', category: 'Makanan', price: 18000);
    });

    test('nama, kategori, harga, dan ketersediaan berubah', () async {
      expect(
        await env.provider.saveMenu(
          id: 'menu-1',
          name: 'Nasi Goreng Spesial',
          category: 'Utama',
          price: 22000,
          isAvailable: false,
        ),
        isNull,
      );
      final MenuModel saved = (await env.db.getMenu('menu-1'))!;
      expect(saved.name, 'Nasi Goreng Spesial');
      expect(saved.category, 'Utama');
      expect(saved.price, 22000);
      expect(saved.isAvailable, isFalse);
      expect((await env.db.getMenus()), hasLength(1)); // diubah, bukan ditambah
    });

    test('Client terhubung melihat perubahan harga, dan pesanan baru memakai harga baru', () async {
      await env.openAndConnect('c1');
      await env.provider.saveMenu(id: 'menu-1', name: 'Nasi Goreng', category: 'Makanan', price: 25000);
      expect(env.syncs('c1').last.menus.single.price, 25000);

      env.sendOrder('c1', 'menu-1');
      await env.waitForAcks('c1', 1);
      expect(env.acks('c1').single.accepted, isTrue);
      expect(env.acks('c1').single.totalAmount, 2 * 25000);
    });

    test('ganti foto: foto lama dihapus, foto baru tersimpan', () async {
      final File first = env.sourceFile('a.jpg', <int>[1]);
      final File second = env.sourceFile('b.jpg', <int>[2]);
      await env.provider.saveMenu(id: 'menu-1', name: 'N', category: 'K', price: 1000, newPhotoSourcePath: first.path);
      final String oldPath = (await env.db.getMenu('menu-1'))!.imagePath!;
      await env.provider.saveMenu(id: 'menu-1', name: 'N', category: 'K', price: 1000, newPhotoSourcePath: second.path);
      final String newPath = (await env.db.getMenu('menu-1'))!.imagePath!;
      expect(newPath, isNot(equals(oldPath)));
      expect(File(oldPath).existsSync(), isFalse);
      expect(env.images.deleted, contains(oldPath));
      expect(File(newPath).existsSync(), isTrue);
    });

    test('tanpa foto baru: foto lama dipertahankan', () async {
      final File photo = env.sourceFile('a.jpg', <int>[1]);
      await env.provider.saveMenu(id: 'menu-1', name: 'N', category: 'K', price: 1000, newPhotoSourcePath: photo.path);
      final String path = (await env.db.getMenu('menu-1'))!.imagePath!;
      await env.provider.saveMenu(id: 'menu-1', name: 'N2', category: 'K', price: 1000);
      expect((await env.db.getMenu('menu-1'))!.imagePath, path);
      expect(File(path).existsSync(), isTrue);
    });

    test('hapus foto: path dikosongkan dan file dihapus', () async {
      final File photo = env.sourceFile('a.jpg', <int>[1]);
      await env.provider.saveMenu(id: 'menu-1', name: 'N', category: 'K', price: 1000, newPhotoSourcePath: photo.path);
      final String path = (await env.db.getMenu('menu-1'))!.imagePath!;
      await env.provider.saveMenu(id: 'menu-1', name: 'N', category: 'K', price: 1000, removePhoto: true);
      expect((await env.db.getMenu('menu-1'))!.imagePath, isNull);
      expect(File(path).existsSync(), isFalse);
    });

    test('menu tidak dikenal: error, foto baru tidak disimpan, tidak ada broadcast', () async {
      await env.openAndConnect('c1');
      final File photo = env.sourceFile('a.jpg', <int>[1]);
      final String? error = await env.provider.saveMenu(
        id: 'hantu',
        name: 'N',
        category: 'K',
        price: 1000,
        newPhotoSourcePath: photo.path,
      );
      expect(error, 'Menu tidak ditemukan.');
      expect(env.images.savedMenu, isEmpty);
      expect(env.syncs('c1'), hasLength(1));
    });
  });

  group('Switch Tersedia / Habis', () {
    setUp(() async {
      await env.provider.saveMenu(name: 'Nasi Goreng', category: 'Makanan', price: 18000);
    });

    test('ubah stok -> Client yang terhubung menerima MENU_SYNC dengan status baru', () async {
      await env.openAndConnect('c1');
      expect(env.syncs('c1').single.menus.single.isAvailable, isTrue);

      expect(await env.provider.setMenuAvailability('menu-1', isAvailable: false), isNull);
      expect(env.syncs('c1'), hasLength(2));
      expect(env.syncs('c1').last.menus.single.isAvailable, isFalse);

      expect(await env.provider.setMenuAvailability('menu-1', isAvailable: true), isNull);
      expect(env.syncs('c1').last.menus.single.isAvailable, isTrue);
    });

    test('menu yang dihabiskan ditolak Host untuk pesanan baru, lalu diterima lagi saat tersedia', () async {
      await env.openAndConnect('c1');
      await env.provider.setMenuAvailability('menu-1', isAvailable: false);
      env.sendOrder('c1', 'menu-1', orderId: 'order-1');
      await env.waitForAcks('c1', 1);
      expect(env.acks('c1').last.accepted, isFalse);
      expect(env.acks('c1').last.reason, P2pAckReason.menuUnavailable);

      await env.provider.setMenuAvailability('menu-1', isAvailable: true);
      env.sendOrder('c1', 'menu-1', orderId: 'order-2');
      await env.waitForAcks('c1', 2);
      expect(env.acks('c1').last.accepted, isTrue);
    });

    test('setiap perubahan tepat satu MENU_SYNC per Client', () async {
      await env.openAndConnect('c1');
      await env.openAndConnect('c2', table: 'MEJA_05');
      await env.provider.setMenuAvailability('menu-1', isAvailable: false);
      expect(env.syncs('c1'), hasLength(2));
      expect(env.syncs('c2'), hasLength(2));
    });

    test('id tidak dikenal: error dan tidak ada broadcast', () async {
      await env.openAndConnect('c1');
      expect(await env.provider.setMenuAvailability('hantu', isAvailable: false), 'Menu tidak ditemukan.');
      expect(env.syncs('c1'), hasLength(1));
    });

    test('daftar di provider ikut terbarui', () async {
      await env.provider.setMenuAvailability('menu-1', isAvailable: false);
      expect(env.provider.menus.single.isAvailable, isFalse);
    });
  });

  group('Hapus menu', () {
    test('baris dan foto terhapus; Client menerima daftar tanpa menu itu; pesanan baru ditolak', () async {
      final File photo = env.sourceFile('a.jpg', <int>[1]);
      await env.provider.saveMenu(name: 'Soto', category: 'Makanan', price: 15000, newPhotoSourcePath: photo.path);
      await env.provider.saveMenu(name: 'Es Teh', category: 'Minuman', price: 5000);
      final String photoPath = (await env.db.getMenu('menu-1'))!.imagePath!;
      await env.openAndConnect('c1');

      expect(await env.provider.deleteMenu('menu-1'), isNull);
      expect(await env.db.getMenu('menu-1'), isNull);
      expect(File(photoPath).existsSync(), isFalse);
      expect(env.syncs('c1').last.menus.map((MenuModel m) => m.id).toList(), equals(<String>['menu-2']));

      env.sendOrder('c1', 'menu-1');
      await env.waitForAcks('c1', 1);
      expect(env.acks('c1').single.reason, P2pAckReason.menuNotFound);
    });

    test('id tidak dikenal: error', () async {
      expect(await env.provider.deleteMenu('hantu'), 'Menu tidak ditemukan.');
    });
  });

  group('QRIS', () {
    test('disalin lewat ImageStore, path disimpan ke kasir_config, status provider diperbarui', () async {
      final File qris = env.sourceFile('qris.png', <int>[5, 6, 7]);
      expect(env.provider.qrisImagePath, isNull);
      expect(await env.provider.setQrisImage(qris.path), isNull);
      expect(env.images.savedQris, hasLength(1));
      expect(env.provider.qrisImagePath, env.images.savedQris.single);
      expect((await env.db.getConfig())!.qrisImagePath, env.images.savedQris.single);
      expect(File(env.provider.qrisImagePath!).readAsBytesSync(), equals(<int>[5, 6, 7]));
    });

    test('broadcast: file QRIS dikirim LEBIH DULU, lalu JSON dengan qrisFilePayloadId', () async {
      await env.provider.saveMenu(name: 'Nasi', category: 'Makanan', price: 18000);
      await env.openAndConnect('c1');
      final int beforeBytes = env.fake.log.where((String l) => l == 'sendBytes:c1').length;
      final File qris = env.sourceFile('qris.png', <int>[5, 6, 7]);
      await env.provider.setQrisImage(qris.path);

      expect(env.fake.sentFiles, hasLength(1));
      expect(env.fake.sentFiles.single.filePath, env.provider.qrisImagePath);
      final List<String> tail = env.fake.log.skipWhile((String l) => l != 'sendFile:c1').toList();
      expect(tail.first, 'sendFile:c1'); // file lebih dulu
      expect(tail[1], 'sendBytes:c1'); // lalu JSON
      expect(env.fake.log.where((String l) => l == 'sendBytes:c1').length, beforeBytes + 1);
      final MenuSyncData last = env.syncs('c1').last;
      expect(last.qrisFilePayloadId, env.fake.sentFiles.single.payloadId);
      expect(last.menus.single.name, 'Nasi');
    });

    test('mengganti QRIS: file lama dihapus, broadcast membawa file baru', () async {
      await env.openAndConnect('c1');
      await env.provider.setQrisImage(env.sourceFile('a.png', <int>[1]).path);
      final String oldPath = env.provider.qrisImagePath!;
      await env.provider.setQrisImage(env.sourceFile('b.png', <int>[2]).path);
      final String newPath = env.provider.qrisImagePath!;
      expect(newPath, isNot(equals(oldPath)));
      expect(File(oldPath).existsSync(), isFalse);
      expect(File(newPath).existsSync(), isTrue);
      expect(env.fake.sentFiles.last.filePath, newPath);
      expect((await env.db.getConfig())!.qrisImagePath, newPath);
    });

    test('perubahan menu berikutnya mengirim ulang file QRIS (sesuai spec) agar Client selalu lengkap', () async {
      await env.openAndConnect('c1');
      await env.provider.setQrisImage(env.sourceFile('a.png', <int>[1]).path);
      final int filesAfterQris = env.fake.sentFiles.length;
      await env.provider.saveMenu(name: 'Nasi', category: 'Makanan', price: 18000);
      expect(env.fake.sentFiles.length, filesAfterQris + 1);
      expect(env.syncs('c1').last.qrisFilePayloadId, env.fake.sentFiles.last.payloadId);
    });

    test('Client yang terhubung SETELAH QRIS diunggah menerima file lalu MENU_SYNC', () async {
      await env.provider.setQrisImage(env.sourceFile('a.png', <int>[1]).path);
      await env.openAndConnect('c1');
      final List<String> log = env.fake.log.where((String l) => l.endsWith(':c1')).toList();
      expect(log.first, 'sendFile:c1');
      expect(log[1], 'sendBytes:c1');
      expect(env.syncs('c1').single.qrisFilePayloadId, env.fake.sentFiles.single.payloadId);
    });

    test('gagal menyimpan: error, QRIS lama tetap, tidak ada pengiriman', () async {
      await env.provider.setQrisImage(env.sourceFile('a.png', <int>[1]).path);
      final String keep = env.provider.qrisImagePath!;
      await env.openAndConnect('c1');
      final int filesBefore = env.fake.sentFiles.length;
      env.images.failQris = true;
      final String? error = await env.provider.setQrisImage(env.sourceFile('b.png', <int>[2]).path);
      expect(error, isNotNull);
      expect(env.provider.qrisImagePath, keep);
      expect((await env.db.getConfig())!.qrisImagePath, keep);
      expect(File(keep).existsSync(), isTrue);
      expect(env.fake.sentFiles.length, filesBefore);
    });
  });

  group('Meja dan QR', () {
    test('generateTables menyimpan ke tabel tables dengan payload yang benar', () async {
      expect(await env.provider.generateTables(5), isNull);
      final List<KasirTable> saved = await env.db.getTables();
      expect(saved, hasLength(5));
      expect(saved.first.qrPayload, 'ORDERMEJA|WARUNG_01|MEJA_01');
      expect(saved.last.qrPayload, 'ORDERMEJA|WARUNG_01|MEJA_05');
      expect(saved.map((KasirTable t) => t.tableNumber).toList(),
          equals(<String>['MEJA_01', 'MEJA_02', 'MEJA_03', 'MEJA_04', 'MEJA_05']));
      expect(env.provider.tables, equals(saved));
    });

    test('generate ulang menggantikan daftar lama (tidak menumpuk)', () async {
      await env.provider.generateTables(10);
      await env.provider.generateTables(3);
      expect(await env.db.getTables(), hasLength(3));
      expect(env.provider.tables, hasLength(3));
      await env.provider.generateTables(20);
      expect(await env.db.getTables(), hasLength(20));
    });

    test('jumlah di luar 1 sampai 20 ditolak dan daftar lama utuh', () async {
      await env.provider.generateTables(4);
      for (final int bad in <int>[0, -3, 21, 99]) {
        final String? error = await env.provider.generateTables(bad);
        expect(error, isNotNull, reason: '$bad');
        expect(error!.contains('1 sampai 20'), isTrue);
      }
      expect(await env.db.getTables(), hasLength(4));
    });

    test('daftar meja dimuat kembali setelah kunci dan login ulang', () async {
      await env.provider.generateTables(6);
      env.provider.logout();
      expect(env.provider.tables, isEmpty);
      expect(await env.provider.login(_pin), PinResult.success);
      expect(env.provider.tables, hasLength(6));
    });
  });
}
