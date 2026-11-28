import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:ordermeja/kasir/data/database_helper.dart';
import 'package:ordermeja/kasir/providers/kasir_provider.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:ordermeja/shared/services/menu_sync_codec.dart';
import 'package:ordermeja/shared/services/nearby_p2p_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_nearby_transport.dart';
import 'support/fake_wakelock_controller.dart';
import 'support/memory_pin_attempt_store.dart';
import 'support/test_utils.dart';

const String _pin = '482913';

/// FakeNearbyTransport yang juga mencatat startAdvertising ke daftar peristiwa
/// bersama, agar urutan izin -> wakelock -> advertising bisa diperiksa.
class _LoggingTransport extends FakeNearbyTransport {
  _LoggingTransport(this.events);

  final List<String> events;

  @override
  Future<bool> startAdvertising(
    String userNickName,
    Strategy strategy, {
    required OnConnectionInitiated onConnectionInitiated,
    required OnConnectionResult onConnectionResult,
    required OnDisconnected onDisconnected,
    required String serviceId,
  }) {
    events.add('advertise');
    return super.startAdvertising(
      userNickName,
      strategy,
      onConnectionInitiated: onConnectionInitiated,
      onConnectionResult: onConnectionResult,
      onDisconnected: onDisconnected,
      serviceId: serviceId,
    );
  }
}

/// Satu "Kasir" lengkap: SQLite nyata, transport palsu, service P2P asli.
class _Host {
  _Host._(this.dir, this.dbPath);

  final Directory dir;
  final String dbPath;
  final List<String> events = <String>[];
  DateTime clock = DateTime(2026, 11, 19, 10, 0);
  late DatabaseHelper db;
  late _LoggingTransport fake;
  late NearbyP2PService service;
  late FakeWakelockController wakelock;
  late KasirProvider provider;
  final MemoryPinAttemptStore pinStore = MemoryPinAttemptStore();

  static Future<_Host> create({bool seedMenus = true}) async {
    final Directory dir = await Directory.systemTemp.createTemp('ordermeja_host_');
    final _Host host = _Host._(dir, '${dir.path}/kasir.db');
    await host.start();
    final String? error = await host.provider.setupStore(
      warungName: 'Warung Bu Siti',
      warungId: 'WARUNG_01',
      pin: _pin,
      confirmPin: _pin,
    );
    expect(error, isNull);
    if (seedMenus) {
      await host.seedMenus();
    }
    return host;
  }

  /// Membuat (ulang) db, transport, service, wakelock, dan provider di atas
  /// berkas database yang sama. Memanggilnya lagi meniru Kasir restart.
  Future<void> start() async {
    db = DatabaseHelper(databaseFactory: databaseFactoryFfi, path: dbPath, now: () => clock);
    fake = _LoggingTransport(events);
    service = NearbyP2PService(
      transport: fake,
      documentsDirectory: () async => dir,
      pendingFileTimeout: const Duration(milliseconds: 150),
    );
    wakelock = FakeWakelockController(events);
    provider = KasirProvider(
      database: db,
      pinStore: pinStore,
      now: () => clock,
      p2p: service,
      wakelock: wakelock,
    );
    await provider.initialize();
  }

  Future<void> restart() async {
    await stop();
    events.clear();
    await start();
    expect(await provider.login(_pin), PinResult.success);
  }

  Future<void> seedMenus() async {
    await db.insertMenu(const MenuModel(id: 'nasi', name: 'Nasi Goreng', category: 'Makanan', price: 18000));
    await db.insertMenu(const MenuModel(id: 'teh', name: 'Es Teh', category: 'Minuman', price: 5000));
    await db.insertMenu(
      const MenuModel(id: 'soto', name: 'Soto Ayam', category: 'Makanan', price: 15000, isAvailable: false),
    );
    await provider.refreshMenus();
  }

  Future<WarungOpenResult> open({bool permission = true}) {
    return provider.openWarung(
      ensurePermissions: () async {
        events.add('permission');
        return permission;
      },
    );
  }

  Future<void> connect(String id, {String table = 'MEJA_04'}) async {
    fake.advInitiated!(id, ConnectionInfo('PLG|WARUNG_01|$table|abc123', 'token', true));
    await waitFor(() => fake.accepted.contains(id), reason: 'accept $id');
    fake.advResult!(id, Status.CONNECTED);
    await waitFor(() => service.connectedClients.containsKey(id), reason: 'client $id terhubung');
  }

  void sendOrder(
    String endpoint, {
    String orderId = 'order-1',
    String table = 'MEJA_04',
    String method = 'CASH',
    List<Map<String, Object?>>? items,
    int? proof,
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    final Map<String, dynamic> payload = <String, dynamic>{
      'orderId': orderId,
      'tableNumber': table,
      'paymentMethod': method,
      'items': items ??
          <Map<String, Object?>>[
            <String, Object?>{'menuId': 'nasi', 'qty': 2, 'notes': 'pedas'},
            <String, Object?>{'menuId': 'teh', 'qty': 1},
          ],
      'proofFilePayloadId': ?proof,
      ...extra,
    };
    fake.simulateBytes(endpoint, encodeEnvelope(P2pMessageType.newOrder, payload));
  }

  void sendReconnect(String endpoint, String orderId) {
    fake.simulateBytes(
      endpoint,
      encodeEnvelope(P2pMessageType.reconnectSession, <String, dynamic>{'orderId': orderId}),
    );
  }

  List<P2pEnvelope> sent(String type, {String? to}) {
    return <P2pEnvelope>[
      for (final SentBytes s in fake.sentBytes)
        if (to == null || s.endpointId == to)
          if (decodeEnvelope(s.bytes) case final P2pEnvelope e when e.type == type) e,
    ];
  }

  List<OrderAck> acks(String to) =>
      sent(P2pMessageType.orderAck, to: to).map((P2pEnvelope e) => OrderAck.fromJson(e.data)).toList();

  List<String> statusUpdates(String to) => sent(P2pMessageType.statusUpdate, to: to)
      .map((P2pEnvelope e) => e.data['status']! as String)
      .toList();

  Future<void> waitForAcks(String to, int count) async {
    await waitFor(() => acks(to).length >= count, reason: '$count ACK untuk $to');
    await provider.waitUntilIdle();
  }

  Future<void> stop() async {
    await service.dispose();
    provider.dispose();
    await db.close();
  }

  Future<void> dispose() async {
    await stop();
    await dir.delete(recursive: true);
  }
}

void main() {
  sqfliteFfiInit();

  late _Host h;
  setUp(() async => h = await _Host.create());
  tearDown(() => h.dispose());

  group('Switch Buka Warung', () {
    test('ON: izin diperiksa, lalu wakelock aktif, lalu startAdvertising dengan warung_id', () async {
      expect(await h.open(), WarungOpenResult.opened);
      expect(h.events, equals(<String>['permission', 'wakelock_on', 'advertise']));
      expect(h.fake.advertisingName, 'WARUNG_01');
      expect(h.fake.advertisingStrategy, Strategy.P2P_STAR);
      expect(h.fake.advertisingServiceId, 'com.ordermeja.pos.p2p');
      expect(h.provider.isWarungOpen, isTrue);
      expect(h.provider.p2pError, isNull);
    });

    test('izin ditolak: tidak ada wakelock, tidak ada advertising, warung tetap tutup', () async {
      expect(await h.open(permission: false), WarungOpenResult.permissionDenied);
      expect(h.events, equals(<String>['permission']));
      expect(h.fake.advertisingName, isNull);
      expect(h.provider.isWarungOpen, isFalse);
      expect(h.provider.p2pError, isNotNull);
    });

    test('pemeriksaan izin yang melempar dianggap ditolak, tidak crash', () async {
      final WarungOpenResult result = await h.provider.openWarung(
        ensurePermissions: () async => throw StateError('dialog gagal'),
      );
      expect(result, WarungOpenResult.permissionDenied);
      expect(h.provider.isWarungOpen, isFalse);
    });

    test('startAdvertising gagal: wakelock dimatikan kembali dan warung tetap tutup', () async {
      h.fake.advertisingResult = false;
      expect(await h.open(), WarungOpenResult.advertisingFailed);
      expect(h.events, equals(<String>['permission', 'wakelock_on', 'advertise', 'wakelock_off']));
      expect(h.provider.isWarungOpen, isFalse);
      expect(h.provider.p2pError, isNotNull);
    });

    test('wakelock gagal tidak menghalangi warung buka, tetapi peringatan ditampilkan', () async {
      h.wakelock.failEnable = true;
      expect(await h.open(), WarungOpenResult.opened);
      expect(h.provider.isWarungOpen, isTrue);
      expect(h.provider.p2pError!.contains('menyala'), isTrue);
    });

    test('OFF: advertising dihentikan dan wakelock dimatikan', () async {
      await h.open();
      h.events.clear();
      await h.provider.closeWarung();
      expect(h.provider.isWarungOpen, isFalse);
      expect(h.fake.log, contains('stopAdvertising'));
      expect(h.events, contains('wakelock_off'));
    });

    test('OFF tidak memutus pelanggan yang sudah terhubung', () async {
      await h.open();
      await h.connect('c1');
      await h.provider.closeWarung();
      expect(h.fake.log.contains('stopAllEndpoints'), isFalse);
      expect(h.service.connectedClients.containsKey('c1'), isTrue);
    });

    test('belum login atau sudah buka: ditolak tanpa efek samping', () async {
      expect(await h.open(), WarungOpenResult.opened);
      expect(await h.open(), WarungOpenResult.alreadyOpen);
      final _Host fresh = await _Host.create(seedMenus: false);
      try {
        fresh.provider.logout();
        expect(await fresh.open(), WarungOpenResult.notLoggedIn);
        expect(fresh.events, isEmpty);
      } finally {
        await fresh.dispose();
      }
    });

    test('jumlah pelanggan terhubung ikut diperbarui', () async {
      await h.open();
      expect(h.provider.connectedClientCount, 0);
      await h.connect('c1');
      await h.connect('c2', table: 'MEJA_05');
      await waitFor(() => h.provider.connectedClientCount == 2, reason: '2 pelanggan');
      h.fake.advDisconnected!('c2');
      await waitFor(() => h.provider.connectedClientCount == 1, reason: '1 pelanggan');
    });
  });

  group('Client baru terhubung -> MENU_SYNC', () {
    test('semua menu (termasuk yang habis) dikirim ke endpoint itu saja', () async {
      await h.open();
      await h.connect('c1');
      await waitFor(() => h.sent(P2pMessageType.menuSync, to: 'c1').isNotEmpty, reason: 'MENU_SYNC');
      final P2pEnvelope sync = h.sent(P2pMessageType.menuSync, to: 'c1').single;
      final MenuSyncData data = MenuSyncData.fromJson(sync.data);
      expect(data.warungName, 'Warung Bu Siti');
      expect(data.menus.map((MenuModel m) => m.id).toSet(), equals(<String>{'nasi', 'teh', 'soto'}));
      expect(data.menus.firstWhere((MenuModel m) => m.id == 'soto').isAvailable, isFalse);
      expect(data.qrisFilePayloadId, isNull);
      expect(h.sent(P2pMessageType.menuSync, to: 'c2'), isEmpty);
    });

    test('broadcastMenuSync mengirim ke semua Client dengan menuVersion naik', () async {
      await h.open();
      await h.connect('c1');
      await h.connect('c2', table: 'MEJA_05');
      await waitFor(
        () => h.sent(P2pMessageType.menuSync, to: 'c1').isNotEmpty && h.sent(P2pMessageType.menuSync, to: 'c2').isNotEmpty,
        reason: 'sinkron awal',
      );
      final int initial = h.sent(P2pMessageType.menuSync, to: 'c1').single.data['menuVersion']! as int;

      await h.db.setMenuAvailability('soto', isAvailable: true);
      await h.provider.broadcastMenuSync();
      for (final String id in <String>['c1', 'c2']) {
        final List<P2pEnvelope> all = h.sent(P2pMessageType.menuSync, to: id);
        expect(all, hasLength(2), reason: id);
        expect(all.last.data['menuVersion']! as int, greaterThan(initial), reason: id);
        final MenuSyncData data = MenuSyncData.fromJson(all.last.data);
        expect(data.menus.firstWhere((MenuModel m) => m.id == 'soto').isAvailable, isTrue);
      }
    });

    test('broadcast tanpa Client tidak mengirim apa pun', () async {
      await h.open();
      await h.provider.broadcastMenuSync();
      expect(h.fake.sentBytes, isEmpty);
    });
  });

  group('NEW_ORDER: validasi dan penyimpanan', () {
    setUp(() async {
      await h.open();
      await h.connect('c1');
    });

    test('tunai valid: disimpan di sqflite, ACK diterima PENDING dengan total dari database', () async {
      h.sendOrder('c1');
      await h.waitForAcks('c1', 1);
      final OrderAck ack = h.acks('c1').single;
      expect(ack.accepted, isTrue);
      expect(ack.orderId, 'order-1');
      expect(ack.status, OrderStatus.pending);
      expect(ack.totalAmount, 2 * 18000 + 5000);

      final OrderModel? saved = await h.db.getOrder('order-1');
      expect(saved, isNotNull);
      expect(saved!.totalAmount, 41000);
      expect(saved.items, hasLength(2));
      expect(saved.items.first.menuName, 'Nasi Goreng');
      expect(saved.items.first.notes, 'pedas');
      expect(saved.tableNumber, 'MEJA_04');
      expect(h.provider.orders.single.id, 'order-1'); // daftar real-time ikut terbarui
    });

    test('total dihitung ulang: harga database yang dipakai, bukan harga lama atau palsu', () async {
      final MenuModel nasi = (await h.db.getMenu('nasi'))!;
      await h.db.updateMenu(nasi.copyWith(price: 25000));
      h.sendOrder(
        'c1',
        items: <Map<String, Object?>>[
          <String, Object?>{'menuId': 'nasi', 'qty': 2, 'price': 1},
        ],
        extra: <String, Object?>{'totalAmount': 1},
      );
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.totalAmount, 50000);
      expect((await h.db.getOrder('order-1'))!.totalAmount, 50000);
    });

    test('menu habis ditolak (MENU_UNAVAILABLE) dan tidak ada yang tersimpan', () async {
      h.sendOrder(
        'c1',
        items: <Map<String, Object?>>[
          <String, Object?>{'menuId': 'nasi', 'qty': 1},
          <String, Object?>{'menuId': 'soto', 'qty': 1},
        ],
      );
      await h.waitForAcks('c1', 1);
      final OrderAck ack = h.acks('c1').single;
      expect(ack.accepted, isFalse);
      expect(ack.reason, P2pAckReason.menuUnavailable);
      expect(await h.db.orderExists('order-1'), isFalse);
      expect(await h.db.getTodayOrders(), isEmpty);
    });

    test('menu tidak ada ditolak (MENU_NOT_FOUND)', () async {
      h.sendOrder(
        'c1',
        items: <Map<String, Object?>>[
          <String, Object?>{'menuId': 'hantu', 'qty': 1},
        ],
      );
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.reason, P2pAckReason.menuNotFound);
      expect(await h.db.orderExists('order-1'), isFalse);
    });

    test('data tidak valid dibalas INVALID tanpa crash dan tanpa menyimpan', () async {
      h.sendOrder('c1', items: <Map<String, Object?>>[]);
      h.sendOrder('c1', orderId: 'order-2', method: 'DEBIT');
      h.sendOrder(
        'c1',
        orderId: 'order-3',
        items: <Map<String, Object?>>[
          <String, Object?>{'menuId': 'nasi', 'qty': 0},
        ],
      );
      await h.waitForAcks('c1', 3);
      expect(h.acks('c1').map((OrderAck a) => a.reason).toSet(), equals(<String?>{P2pAckReason.invalid}));
      expect(await h.db.getTodayOrders(), isEmpty);
    });

    test('meja pada pesanan berbeda dari meja perangkat ditolak', () async {
      h.sendOrder('c1', table: 'MEJA_09');
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.reason, P2pAckReason.invalid);
      expect(await h.db.getTodayOrders(), isEmpty);
    });

    test('orderId duplikat TIDAK disimpan ganda; ACK kedua berisi status saat ini', () async {
      h.sendOrder('c1');
      await h.waitForAcks('c1', 1);
      h.sendOrder('c1');
      await h.waitForAcks('c1', 2);
      expect(h.acks('c1').every((OrderAck a) => a.accepted), isTrue);
      expect(await h.db.getTodayOrders(), hasLength(1));
      expect((await h.db.getOrder('order-1'))!.items, hasLength(2));

      // Setelah status berubah, pengiriman ulang melaporkan status TERBARU.
      expect(await h.provider.advanceOrder('order-1'), isNull);
      h.sendOrder('c1');
      await h.waitForAcks('c1', 3);
      expect(h.acks('c1').last.status, OrderStatus.cooking);
      expect(await h.db.getTodayOrders(), hasLength(1));
    });

    test('dua NEW_ORDER identik yang datang bersamaan tetap hanya satu baris', () async {
      h.sendOrder('c1');
      h.sendOrder('c1');
      h.sendOrder('c1');
      await h.waitForAcks('c1', 3);
      expect(h.acks('c1').every((OrderAck a) => a.accepted), isTrue);
      expect(await h.db.getTodayOrders(), hasLength(1));
      expect((await h.db.getOrder('order-1'))!.items, hasLength(2));
    });

    test('pesanan berbeda dengan item sama tersimpan terpisah', () async {
      h.sendOrder('c1', orderId: 'order-1');
      h.sendOrder('c1', orderId: 'order-2');
      await h.waitForAcks('c1', 2);
      expect(await h.db.getTodayOrders(), hasLength(2));
    });
  });

  group('NEW_ORDER QRIS: menunggu file bukti', () {
    setUp(() async {
      await h.open();
      await h.connect('c1');
    });

    String proofPath(int id) => '${h.dir.path}/p2p_files/p2p_$id';

    test('file datang SEBELUM JSON: disimpan dengan path bukti', () async {
      h.fake.simulateFileStart('c1', 777, 'content://bukti/777');
      h.fake.simulateTransfer('c1', 777, PayloadStatus.SUCCESS);
      await waitFor(() => File(proofPath(777)).existsSync(), reason: 'file bukti');
      h.sendOrder('c1', method: 'QRIS', proof: 777);
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.accepted, isTrue);
      final OrderModel saved = (await h.db.getOrder('order-1'))!;
      expect(saved.paymentMethod, PaymentMethod.qris);
      expect(saved.paymentProofPath, proofPath(777));
      expect(File(saved.paymentProofPath!).existsSync(), isTrue);
    });

    test('file datang SESUDAH JSON: pesanan menunggu lalu disimpan', () async {
      h.sendOrder('c1', method: 'QRIS', proof: 888);
      await settle();
      expect(h.fake.sentBytes.where((SentBytes s) => decodeEnvelope(s.bytes)?.type == P2pMessageType.orderAck), isEmpty);
      expect(await h.db.orderExists('order-1'), isFalse);

      h.fake.simulateFileStart('c1', 888, 'content://bukti/888');
      h.fake.simulateTransfer('c1', 888, PayloadStatus.SUCCESS);
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.accepted, isTrue);
      expect((await h.db.getOrder('order-1'))!.paymentProofPath, proofPath(888));
    });

    test('file tidak datang dalam batas waktu: ORDER_ACK ditolak PROOF_TIMEOUT, tidak tersimpan', () async {
      h.sendOrder('c1', method: 'QRIS', proof: 999);
      await h.waitForAcks('c1', 1);
      final OrderAck ack = h.acks('c1').single;
      expect(ack.accepted, isFalse);
      expect(ack.reason, P2pAckReason.proofTimeout);
      expect(await h.db.orderExists('order-1'), isFalse);
    });

    test('QRIS tanpa proofFilePayloadId ditolak INVALID', () async {
      h.sendOrder('c1', method: 'QRIS');
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.reason, P2pAckReason.invalid);
      expect(await h.db.orderExists('order-1'), isFalse);
    });

    test('tunai yang melampirkan file: pesanan tersimpan tanpa bukti dan file dibersihkan', () async {
      h.fake.simulateFileStart('c1', 555, 'content://bukti/555');
      h.fake.simulateTransfer('c1', 555, PayloadStatus.SUCCESS);
      await waitFor(() => File(proofPath(555)).existsSync(), reason: 'file');
      h.sendOrder('c1', method: 'CASH', proof: 555);
      await h.waitForAcks('c1', 1);
      expect((await h.db.getOrder('order-1'))!.paymentProofPath, isNull);
      expect(File(proofPath(555)).existsSync(), isFalse);
    });

    test('menu habis pada pesanan QRIS: ditolak dan file bukti dibersihkan', () async {
      h.fake.simulateFileStart('c1', 444, 'content://bukti/444');
      h.fake.simulateTransfer('c1', 444, PayloadStatus.SUCCESS);
      await waitFor(() => File(proofPath(444)).existsSync(), reason: 'file');
      h.sendOrder(
        'c1',
        method: 'QRIS',
        proof: 444,
        items: <Map<String, Object?>>[
          <String, Object?>{'menuId': 'soto', 'qty': 1},
        ],
      );
      await h.waitForAcks('c1', 1);
      expect(h.acks('c1').single.reason, P2pAckReason.menuUnavailable);
      expect(File(proofPath(444)).existsSync(), isFalse);
    });

    test('duplikat QRIS: bukti lama tetap, file kiriman ulang dibuang', () async {
      h.fake.simulateFileStart('c1', 101, 'content://bukti/101');
      h.fake.simulateTransfer('c1', 101, PayloadStatus.SUCCESS);
      await waitFor(() => File(proofPath(101)).existsSync(), reason: 'file 1');
      h.sendOrder('c1', method: 'QRIS', proof: 101);
      await h.waitForAcks('c1', 1);

      h.fake.simulateFileStart('c1', 102, 'content://bukti/102');
      h.fake.simulateTransfer('c1', 102, PayloadStatus.SUCCESS);
      await waitFor(() => File(proofPath(102)).existsSync(), reason: 'file 2');
      h.sendOrder('c1', method: 'QRIS', proof: 102);
      await h.waitForAcks('c1', 2);
      expect(h.acks('c1').every((OrderAck a) => a.accepted), isTrue);
      expect((await h.db.getOrder('order-1'))!.paymentProofPath, proofPath(101));
      expect(File(proofPath(101)).existsSync(), isTrue);
      expect(File(proofPath(102)).existsSync(), isFalse);
      expect(await h.db.getTodayOrders(), hasLength(1));
    });
  });

  group('Warung tutup', () {
    test('pesanan baru ditolak, tetapi duplikat tetap dijawab idempoten', () async {
      await h.open();
      await h.connect('c1');
      h.sendOrder('c1');
      await h.waitForAcks('c1', 1);

      await h.provider.closeWarung();
      h.sendOrder('c1', orderId: 'order-baru');
      await h.waitForAcks('c1', 2);
      expect(h.acks('c1').last.accepted, isFalse);
      expect(h.acks('c1').last.reason, P2pAckReason.invalid);
      expect(await h.db.orderExists('order-baru'), isFalse);

      h.sendOrder('c1'); // duplikat order-1
      await h.waitForAcks('c1', 3);
      expect(h.acks('c1').last.accepted, isTrue);
    });

    test('status pesanan tetap diperbarui ke pelanggan yang masih terhubung', () async {
      await h.open();
      await h.connect('c1');
      h.sendOrder('c1');
      await h.waitForAcks('c1', 1);
      await h.provider.closeWarung();
      expect(await h.provider.advanceOrder('order-1'), isNull);
      expect(h.statusUpdates('c1'), equals(<String>['COOKING']));
    });
  });

  group('RECONNECT_SESSION', () {
    setUp(() async {
      await h.open();
      await h.connect('c1');
      h.sendOrder('c1');
      await h.waitForAcks('c1', 1);
    });

    test('mapping orderId -> endpoint baru diperbarui; STATUS_UPDATE dibaca dari SQLite', () async {
      h.fake.advDisconnected!('c1');
      await h.connect('c2'); // perangkat yang sama kembali dengan endpoint baru
      h.sendReconnect('c2', 'order-1');
      await waitFor(() => h.statusUpdates('c2').isNotEmpty, reason: 'STATUS_UPDATE');
      expect(h.statusUpdates('c2'), equals(<String>['PENDING']));

      // Ubah status LANGSUNG di database (tanpa lewat provider/memori).
      await h.db.updateOrderStatus('order-1', OrderStatus.cooking);
      await h.db.updateOrderStatus('order-1', OrderStatus.ready);
      h.sendReconnect('c2', 'order-1');
      await waitFor(() => h.statusUpdates('c2').length == 2, reason: 'STATUS_UPDATE kedua');
      expect(h.statusUpdates('c2').last, 'READY');
    });

    test('perubahan status berikutnya dikirim ke endpoint BARU, bukan yang lama', () async {
      h.fake.advDisconnected!('c1');
      await h.connect('c2');
      h.sendReconnect('c2', 'order-1');
      await waitFor(() => h.statusUpdates('c2').isNotEmpty, reason: 'rekoneksi');
      expect(await h.provider.advanceOrder('order-1'), isNull);
      expect(h.statusUpdates('c2'), equals(<String>['PENDING', 'COOKING']));
      expect(h.statusUpdates('c1'), isEmpty);
    });

    test('Kasir restart: memori kosong, status tetap dibaca dari SQLite', () async {
      await h.provider.advanceOrder('order-1'); // COOKING tersimpan di SQLite
      await h.restart();
      await h.open();
      await h.connect('c9');
      h.sendReconnect('c9', 'order-1');
      await waitFor(() => h.statusUpdates('c9').isNotEmpty, reason: 'STATUS_UPDATE setelah restart');
      expect(h.statusUpdates('c9'), equals(<String>['COOKING']));
    });

    test('pesanan tidak dikenal dijawab ORDER_ACK ditolak (Client dapat membersihkan sesi)', () async {
      h.sendReconnect('c1', 'tidak-ada');
      await h.waitForAcks('c1', 2);
      final OrderAck ack = h.acks('c1').last;
      expect(ack.orderId, 'tidak-ada');
      expect(ack.accepted, isFalse);
    });

    test('meja lain tidak bisa merebut sesi pesanan orang lain', () async {
      await h.connect('c7', table: 'MEJA_09');
      h.sendReconnect('c7', 'order-1');
      await waitFor(() => h.acks('c7').isNotEmpty, reason: 'penolakan');
      expect(h.acks('c7').single.accepted, isFalse);
      expect(h.statusUpdates('c7'), isEmpty);
      // Status berikutnya tetap hanya ke pemilik asli (c1).
      await h.provider.advanceOrder('order-1');
      expect(h.statusUpdates('c1'), equals(<String>['COOKING']));
      expect(h.statusUpdates('c7'), isEmpty);
    });
  });

  group('Status pesanan', () {
    setUp(() async {
      await h.open();
      await h.connect('c1');
      h.sendOrder('c1');
      await h.waitForAcks('c1', 1);
    });

    test('alur progresif: tiap langkah menyimpan ke sqflite dan mengirim STATUS_UPDATE', () async {
      expect(await h.provider.advanceOrder('order-1'), isNull);
      expect(await h.db.getOrderStatus('order-1'), 'COOKING');
      expect(await h.provider.advanceOrder('order-1'), isNull);
      expect(await h.db.getOrderStatus('order-1'), 'READY');
      expect(await h.provider.advanceOrder('order-1'), isNull);
      expect(await h.db.getOrderStatus('order-1'), 'COMPLETED');
      expect(h.statusUpdates('c1'), equals(<String>['COOKING', 'READY', 'COMPLETED']));
      for (final P2pEnvelope e in h.sent(P2pMessageType.statusUpdate, to: 'c1')) {
        expect(e.data['orderId'], 'order-1');
      }
    });

    test('status TIDAK bisa loncat: ditolak, tidak berubah, tidak ada STATUS_UPDATE', () async {
      final String? error = await h.provider.updateOrderStatus('order-1', OrderStatus.ready);
      expect(error, isNotNull);
      expect(error!.contains('Status tidak boleh'), isTrue);
      expect(await h.provider.updateOrderStatus('order-1', OrderStatus.completed), isNotNull);
      expect(await h.db.getOrderStatus('order-1'), 'PENDING');
      expect(h.statusUpdates('c1'), isEmpty);
    });

    test('tidak bisa mundur atau mengulang status yang sama', () async {
      await h.provider.advanceOrder('order-1');
      await h.provider.advanceOrder('order-1'); // READY
      expect(await h.provider.updateOrderStatus('order-1', OrderStatus.cooking), isNotNull);
      expect(await h.provider.updateOrderStatus('order-1', OrderStatus.pending), isNotNull);
      expect(await h.provider.updateOrderStatus('order-1', OrderStatus.ready), isNotNull);
      expect(await h.db.getOrderStatus('order-1'), 'READY');
      expect(h.statusUpdates('c1'), equals(<String>['COOKING', 'READY']));
    });

    test('pesanan selesai tidak bisa dimajukan lagi; id tak dikenal dilaporkan', () async {
      for (int i = 0; i < 3; i++) {
        await h.provider.advanceOrder('order-1');
      }
      final String? again = await h.provider.advanceOrder('order-1');
      expect(again, isNotNull);
      expect(again!.contains('selesai'), isTrue);
      expect(await h.provider.advanceOrder('tidak-ada'), isNotNull);
      expect(h.statusUpdates('c1'), hasLength(3));
    });

    test('Omzet Hari Ini: PENDING tidak dihitung, naik saat COOKING', () async {
      expect(h.provider.todayRevenue, 0);
      await h.provider.advanceOrder('order-1');
      expect(h.provider.todayRevenue, 41000);
      await h.provider.advanceOrder('order-1');
      await h.provider.advanceOrder('order-1');
      expect(h.provider.todayRevenue, 41000);
    });

    test('Client terputus: status tetap tersimpan, tidak ada kiriman ke endpoint mati', () async {
      h.fake.advDisconnected!('c1');
      final int before = h.fake.sentBytes.length;
      expect(await h.provider.advanceOrder('order-1'), isNull);
      expect(await h.db.getOrderStatus('order-1'), 'COOKING');
      expect(h.fake.sentBytes.length, before);
    });

    test('displayOrders: aktif dulu (terlama di atas), lalu selesai (terbaru di atas)', () async {
      h.clock = DateTime(2026, 11, 19, 11, 0);
      h.sendOrder('c1', orderId: 'order-2');
      await h.waitForAcks('c1', 2);
      h.clock = DateTime(2026, 11, 19, 12, 0);
      h.sendOrder('c1', orderId: 'order-3');
      await h.waitForAcks('c1', 3);
      for (int i = 0; i < 3; i++) {
        await h.provider.advanceOrder('order-1'); // 10:00 -> selesai
      }
      for (int i = 0; i < 3; i++) {
        await h.provider.advanceOrder('order-3'); // 12:00 -> selesai
      }
      expect(
        h.provider.displayOrders.map((OrderModel o) => o.id).toList(),
        equals(<String>['order-2', 'order-3', 'order-1']),
      );
    });

    test('Kasir mengunci layar (logout) tidak menutup warung; pesanan tetap diterima', () async {
      h.provider.logout();
      expect(h.provider.isWarungOpen, isTrue);
      h.sendOrder('c1', orderId: 'order-2');
      await h.waitForAcks('c1', 2);
      expect(await h.db.orderExists('order-2'), isTrue);
      expect(h.provider.orders, isEmpty); // daftar tidak diisi saat terkunci
      expect(await h.provider.login(_pin), PinResult.success);
      expect(h.provider.orders.map((OrderModel o) => o.id).toSet(), equals(<String>{'order-1', 'order-2'}));
    });
  });
}
