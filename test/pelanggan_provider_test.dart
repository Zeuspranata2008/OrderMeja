import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:ordermeja/pelanggan/data/proof_compressor.dart';
import 'package:ordermeja/pelanggan/data/session_storage.dart';
import 'package:ordermeja/pelanggan/providers/pelanggan_provider.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:ordermeja/shared/services/menu_sync_codec.dart';
import 'package:ordermeja/shared/services/nearby_p2p_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_nearby_transport.dart';
import 'support/test_utils.dart';

const String _host = 'epY';
const MenuModel _nasi = MenuModel(id: 'nasi', name: 'Nasi Goreng', category: 'Makanan', price: 18000);
const MenuModel _teh = MenuModel(id: 'teh', name: 'Es Teh', category: 'Minuman', price: 5000);
const MenuModel _soto = MenuModel(id: 'soto', name: 'Soto Ayam', category: 'Makanan', price: 15000, isAvailable: false);

Future<bool> _allow() async => true;

/// Pelanggan lengkap: provider + service P2P asli + transport palsu. "Kasir"
/// diperankan test dengan mengirim byte protokol asli lewat [FakeNearbyTransport].
class _Env {
  _Env(this.dir);

  final Directory dir;
  final List<String> events = <String>[];
  late FakeNearbyTransport fake;
  late NearbyP2PService service;
  late PelangganProvider provider;
  int _orderCounter = 0;

  /// Bila true, Kasir tiruan mengirim MENU_SYNC begitu Client tersambung.
  bool autoMenuSync = true;
  List<MenuModel> hostMenus = <MenuModel>[_nasi, _teh, _soto];

  static Future<_Env> create({
    Duration menuWait = const Duration(milliseconds: 250),
    Duration ackWait = const Duration(milliseconds: 250),
  }) async {
    final Directory dir = await Directory.systemTemp.createTemp('ordermeja_plg_');
    final _Env env = _Env(dir);
    env.fake = FakeNearbyTransport();
    env.fake.discoverable = <String, String>{_host: 'WARUNG_01'};
    env.service = NearbyP2PService(
      transport: env.fake,
      documentsDirectory: () async => dir,
      discoveryTimeout: const Duration(milliseconds: 80),
      reconnectBaseDelay: const Duration(milliseconds: 10),
      maxReconnectAttempts: 3,
      pendingFileTimeout: const Duration(milliseconds: 150),
    );
    env.provider = PelangganProvider(
      service: env.service,
      compressor: ProofCompressor(
        tempDirectory: () async => dir,
        compress: (String src, String target, {required int quality, required int minSide}) async {
          await File(src).copy(target);
          return target;
        },
      ),
      idGenerator: () => 'order-${++env._orderCounter}',
      menuWaitTimeout: menuWait,
      ackTimeoutCash: ackWait,
      ackTimeoutQris: ackWait,
    );
    env.service.connectionEvents.listen((P2pConnectionEvent e) {
      if (e.status == P2pConnectionStatus.connected && env.autoMenuSync) {
        env.sendMenuSync(endpoint: e.endpointId);
      }
    });
    return env;
  }

  void sendMenuSync({String endpoint = _host, int version = 1, int? qrisId, int maxBytes = 24 * 1024}) {
    for (final Uint8List part in MenuSyncCodec.encodeParts(
      menuVersion: version,
      warungName: 'Warung Bu Siti',
      menus: hostMenus,
      qrisFilePayloadId: qrisId,
      maxBytes: maxBytes,
    ).reversed) {
      fake.simulateBytes(endpoint, part);
    }
  }

  Future<bool> connect({String table = 'MEJA_04'}) {
    return provider.connectToTable('WARUNG_01', table, ensurePermissions: () async {
      events.add('permission');
      return true;
    });
  }

  List<P2pEnvelope> sent(String type) => <P2pEnvelope>[
        for (final SentBytes s in fake.sentBytes)
          if (decodeEnvelope(s.bytes) case final P2pEnvelope e when e.type == type) e,
      ];

  void ack(String orderId, {bool accepted = true, String? reason, String status = 'PENDING', int total = 41000}) {
    final OrderAck value = accepted
        ? OrderAck.accepted(orderId: orderId, status: status, totalAmount: total)
        : OrderAck.rejected(orderId: orderId, reason: reason ?? P2pAckReason.invalid);
    fake.simulateBytes(_host, encodeEnvelope(P2pMessageType.orderAck, value.toJson()));
  }

  void status(String orderId, String status) {
    fake.simulateBytes(
      _host,
      encodeEnvelope(P2pMessageType.statusUpdate, <String, dynamic>{'orderId': orderId, 'status': status}),
    );
  }

  /// Menyiapkan keranjang: 2 Nasi (catatan "pedas") + 1 Es Teh.
  Future<void> fillCart() async {
    provider.addToCart(_nasi);
    provider.addToCart(_nasi);
    provider.setNotes('nasi', 'pedas');
    provider.addToCart(_teh);
  }

  Future<void> waitForSent(String type, int count) =>
      waitFor(() => sent(type).length >= count, reason: '$count pesan $type');

  Future<void> dispose() async {
    await service.dispose();
    provider.dispose();
    await dir.delete(recursive: true);
  }
}

Future<String?> _prefString(String key) async => (await SharedPreferences.getInstance()).getString(key);

void main() {
  late _Env env;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    env = await _Env.create();
  });
  tearDown(() => env.dispose());

  group('Menghubungkan ke meja', () {
    test('izin diperiksa dulu, lalu konek otomatis ke warung_id, menunggu menu, lalu siap', () async {
      expect(await env.connect(), isTrue);
      expect(env.events, equals(<String>['permission']));
      expect(env.provider.phase, ConnectPhase.ready);
      expect(env.provider.warungName, 'Warung Bu Siti');
      expect(env.provider.menus.map((MenuModel m) => m.id).toSet(), equals(<String>{'nasi', 'teh', 'soto'}));
      expect(env.provider.warungId, 'WARUNG_01');
      expect(env.provider.tableNumber, 'MEJA_04');
      expect(env.provider.isConnected, isTrue);
      expect(env.fake.requested, equals(<String>[_host]));
      final ClientEndpointName? nick = ClientEndpointName.parse(env.fake.requestNickname);
      expect(nick?.warungId, 'WARUNG_01');
      expect(nick?.tableNumber, 'MEJA_04');
    });

    test('hanya konek ke endpoint bernama warung_id dari QR', () async {
      env.fake.discoverable = <String, String>{'epX': 'WARUNG_99', _host: 'WARUNG_01'};
      expect(await env.connect(), isTrue);
      expect(env.fake.requested, equals(<String>[_host]));
    });

    test('izin ditolak: gagal dengan pesan Indonesia, tanpa mencari Kasir', () async {
      final bool ok = await env.provider.connectToTable('WARUNG_01', 'MEJA_04', ensurePermissions: () async => false);
      expect(ok, isFalse);
      expect(env.provider.phase, ConnectPhase.failed);
      expect(env.provider.connectError!.contains('Izin'), isTrue);
      expect(env.fake.discoveryStarts, 0);
    });

    test('Kasir belum buka: gagal dengan pesan jelas; Coba Lagi berhasil setelah Kasir buka', () async {
      env.fake.discoverable = <String, String>{};
      expect(await env.connect(), isFalse);
      expect(env.provider.phase, ConnectPhase.failed);
      expect(env.provider.connectError!.contains('Buka Warung'), isTrue);

      env.fake.discoverable = <String, String>{_host: 'WARUNG_01'};
      expect(await env.provider.retryConnect(ensurePermissions: _allow), isTrue);
      expect(env.provider.phase, ConnectPhase.ready);
      expect(env.provider.connectError, isNull);
    });

    test('tersambung tetapi MENU_SYNC tidak datang: gagal setelah batas waktu dan diputus', () async {
      env.autoMenuSync = false;
      expect(await env.connect(), isFalse);
      expect(env.provider.phase, ConnectPhase.failed);
      expect(env.provider.connectError!.contains('menu'), isTrue);
      expect(env.fake.disconnected, contains(_host));
      env.autoMenuSync = true;
      expect(await env.provider.retryConnect(ensurePermissions: _allow), isTrue);
    });

    test('menunggu SEMUA part MENU_SYNC: tidak siap sebelum part terakhir tiba', () async {
      env.autoMenuSync = false;
      env.hostMenus = <MenuModel>[
        for (int i = 0; i < 40; i++)
          MenuModel(id: 'm$i', name: 'Menu nomor $i yang cukup panjang', category: 'Makanan', price: 1000 + i),
      ];
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 1,
        warungName: 'Warung Bu Siti',
        menus: env.hostMenus,
        maxBytes: 800,
      );
      expect(parts.length, greaterThan(2));
      final Future<bool> connecting = env.connect();
      await waitFor(() => env.service.hostEndpointId != null, reason: 'tersambung');
      for (final Uint8List part in parts.take(parts.length - 1)) {
        env.fake.simulateBytes(_host, part);
      }
      await settle(60);
      expect(env.provider.phase, ConnectPhase.waitingMenu);
      expect(env.provider.menus, isEmpty);
      env.fake.simulateBytes(_host, parts.last);
      expect(await connecting, isTrue);
      expect(env.provider.menus, hasLength(40));
    });

    test('gambar QRIS dari Kasir diterima dan tersedia sebagai file', () async {
      env.autoMenuSync = false;
      final Future<bool> connecting = env.connect();
      await waitFor(() => env.service.hostEndpointId != null, reason: 'tersambung');
      env.fake.simulateFileStart(_host, 4242, 'content://qris/4242');
      env.fake.simulateTransfer(_host, 4242, PayloadStatus.SUCCESS);
      await waitFor(() => File('${env.dir.path}/p2p_files/p2p_4242').existsSync(), reason: 'file QRIS');
      env.sendMenuSync(qrisId: 4242);
      expect(await connecting, isTrue);
      expect(env.provider.qrisPath, '${env.dir.path}/p2p_files/p2p_4242');
      expect(File(env.provider.qrisPath!).existsSync(), isTrue);
    });

    test('QRIS baru menggantikan yang lama dan file lama dihapus', () async {
      env.autoMenuSync = false;
      final Future<bool> connecting = env.connect();
      await waitFor(() => env.service.hostEndpointId != null, reason: 'tersambung');
      env.fake.simulateFileStart(_host, 1, 'content://q/1');
      env.fake.simulateTransfer(_host, 1, PayloadStatus.SUCCESS);
      await waitFor(() => File('${env.dir.path}/p2p_files/p2p_1').existsSync(), reason: 'file 1');
      env.sendMenuSync(qrisId: 1);
      await connecting;
      final String first = env.provider.qrisPath!;

      env.fake.simulateFileStart(_host, 2, 'content://q/2');
      env.fake.simulateTransfer(_host, 2, PayloadStatus.SUCCESS);
      await waitFor(() => File('${env.dir.path}/p2p_files/p2p_2').existsSync(), reason: 'file 2');
      env.sendMenuSync(version: 2, qrisId: 2);
      await waitFor(() => env.provider.qrisPath != first, reason: 'QRIS diganti');
      expect(File(first).existsSync(), isFalse);
      expect(File(env.provider.qrisPath!).existsSync(), isTrue);
    });

    test('perubahan stok dari Kasir langsung memperbarui menu dan keranjang', () async {
      await env.connect();
      env.provider.addToCart(_nasi);
      expect(env.provider.cart.hasBlockedLines, isFalse);

      env.hostMenus = <MenuModel>[_nasi.copyWith(isAvailable: false), _teh, _soto];
      env.sendMenuSync(version: 2);
      await waitFor(() => env.provider.cart.hasBlockedLines, reason: 'keranjang tersinkron');
      expect(env.provider.menus.firstWhere((MenuModel m) => m.id == 'nasi').isAvailable, isFalse);
      expect(env.provider.addToCart(env.provider.menus.firstWhere((MenuModel m) => m.id == 'nasi')), isFalse);
    });

    test('perubahan harga dari Kasir mengubah total keranjang', () async {
      await env.connect();
      env.provider.addToCart(_nasi);
      env.provider.addToCart(_nasi);
      env.hostMenus = <MenuModel>[_nasi.copyWith(price: 20000), _teh, _soto];
      env.sendMenuSync(version: 2);
      await waitFor(() => env.provider.cart.totalAmount == 40000, reason: 'harga baru');
    });

    test('keluar dari meja: terputus, menu dan keranjang dikosongkan, file QRIS dihapus', () async {
      env.autoMenuSync = false;
      final Future<bool> connecting = env.connect();
      await waitFor(() => env.service.hostEndpointId != null, reason: 'tersambung');
      env.fake.simulateFileStart(_host, 7, 'content://q/7');
      env.fake.simulateTransfer(_host, 7, PayloadStatus.SUCCESS);
      await waitFor(() => File('${env.dir.path}/p2p_files/p2p_7').existsSync(), reason: 'file');
      env.sendMenuSync(qrisId: 7);
      await connecting;
      env.provider.addToCart(_nasi);
      final String qris = env.provider.qrisPath!;

      await env.provider.leaveTable();
      expect(env.provider.phase, ConnectPhase.idle);
      expect(env.provider.menus, isEmpty);
      expect(env.provider.cart.isEmpty, isTrue);
      expect(env.provider.qrisPath, isNull);
      expect(File(qris).existsSync(), isFalse);
      expect(env.fake.disconnected, contains(_host));
    });
  });

  group('Kirim pesanan: Tunai', () {
    setUp(() async {
      await env.connect();
      await env.fillCart();
    });

    test('NEW_ORDER berisi item, qty, catatan, meja, metode; tanpa harga/total', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      final Map<String, dynamic> data = env.sent(P2pMessageType.newOrder).single.data;
      expect(data['orderId'], 'order-1');
      expect(data['tableNumber'], 'MEJA_04');
      expect(data['paymentMethod'], 'CASH');
      expect(data.containsKey('proofFilePayloadId'), isFalse);
      expect(data.containsKey('totalAmount'), isFalse);
      final List<dynamic> items = data['items'] as List<dynamic>;
      expect(items, hasLength(2));
      expect((items[0] as Map<String, dynamic>)['menuId'], 'nasi');
      expect((items[0] as Map<String, dynamic>)['qty'], 2);
      expect((items[0] as Map<String, dynamic>)['notes'], 'pedas');
      expect((items[0] as Map<String, dynamic>).containsKey('price'), isFalse);
      env.ack('order-1');
      expect(await submit, SubmitResult.accepted);
    });

    test('sesi disimpan SETELAH ORDER_ACK, bukan sebelumnya', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      await settle(40);
      expect(await _prefString('active_order_id'), isNull); // belum ada ACK
      expect(env.provider.activeOrder, isNull);
      expect(env.provider.submitPhase, SubmitPhase.sending);

      env.ack('order-1', total: 41000);
      expect(await submit, SubmitResult.accepted);
      expect(await _prefString('active_order_id'), 'order-1');
      expect(await _prefString('active_warung_id'), 'WARUNG_01');
      expect(await _prefString('active_table_number'), 'MEJA_04');
      expect(await _prefString('active_order_status'), 'PENDING');
      expect((await _prefString('active_items_json'))!.contains('Nasi Goreng'), isTrue);
    });

    test('diterima: pesanan aktif dibuat, keranjang dikosongkan, total dari Kasir dipakai', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      env.ack('order-1', total: 43000); // Kasir menghitung ulang dengan harga berbeda
      expect(await submit, SubmitResult.accepted);
      final ActiveOrder order = env.provider.activeOrder!;
      expect(order.orderId, 'order-1');
      expect(order.status, OrderStatus.pending);
      expect(order.totalAmount, 43000);
      expect(order.items, hasLength(2));
      expect(order.items.first.notes, 'pedas');
      expect(order.paymentMethod, PaymentMethod.cash);
      expect(env.provider.cart.isEmpty, isTrue);
      expect(env.provider.savedSession?.orderId, 'order-1');
      expect(env.provider.submitPhase, SubmitPhase.idle);
    });

    test('ditolak MENU_UNAVAILABLE: pesan Indonesia, keranjang tetap, sesi tidak disimpan', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      env.ack('order-1', accepted: false, reason: P2pAckReason.menuUnavailable);
      expect(await submit, SubmitResult.rejected);
      expect(env.provider.submitError!.contains('habis'), isTrue);
      expect(env.provider.cart.isEmpty, isFalse);
      expect(env.provider.activeOrder, isNull);
      expect(await _prefString('active_order_id'), isNull);
      expect(env.provider.submitPhase, SubmitPhase.failed);
      expect(env.provider.canRetrySubmit, isFalse);
    });

    test('menu yang kini habis disebut namanya bila daftar menu sudah diperbarui', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      env.hostMenus = <MenuModel>[_nasi.copyWith(isAvailable: false), _teh, _soto];
      env.sendMenuSync(version: 2);
      await waitFor(() => env.provider.cart.hasBlockedLines, reason: 'menu diperbarui');
      env.ack('order-1', accepted: false, reason: P2pAckReason.menuUnavailable);
      expect(await submit, SubmitResult.rejected);
      expect(env.provider.submitError!.contains('Nasi Goreng'), isTrue);
    });

    test('alasan lain ditolak dengan pesan masing-masing', () async {
      final Map<String, String> expected = <String, String>{
        P2pAckReason.menuNotFound: 'tidak tersedia',
        P2pAckReason.proofTimeout: 'Bukti pembayaran',
        P2pAckReason.warungMismatch: 'bukan milik warung',
        P2pAckReason.invalid: 'tidak dapat diproses',
      };
      int n = 0;
      for (final MapEntry<String, String> entry in expected.entries) {
        final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
        await env.waitForSent(P2pMessageType.newOrder, ++n);
        env.ack('order-$n', accepted: false, reason: entry.key);
        expect(await submit, SubmitResult.rejected, reason: entry.key);
        expect(env.provider.submitError!.contains(entry.value), isTrue, reason: '${entry.key}: ${env.provider.submitError}');
      }
    });

    test('tanpa balasan: noResponse, dan kirim ulang memakai orderId yang SAMA (tidak ganda)', () async {
      expect(await env.provider.submitOrder(paymentMethod: PaymentMethod.cash), SubmitResult.noResponse);
      expect(env.provider.canRetrySubmit, isTrue);
      expect(env.provider.submitError!.contains('Kirim Ulang'), isTrue);

      final Future<SubmitResult> retry = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 2);
      final List<P2pEnvelope> sent = env.sent(P2pMessageType.newOrder);
      expect(sent[0].data['orderId'], sent[1].data['orderId']);
      env.ack(sent[1].data['orderId']! as String);
      expect(await retry, SubmitResult.accepted);
    });

    test('keranjang berubah antar percobaan: orderId baru (agar tidak dianggap duplikat oleh Kasir)', () async {
      expect(await env.provider.submitOrder(paymentMethod: PaymentMethod.cash), SubmitResult.noResponse);
      env.provider.addToCart(_teh); // isi berubah
      final Future<SubmitResult> retry = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 2);
      final List<P2pEnvelope> sent = env.sent(P2pMessageType.newOrder);
      expect(sent[0].data['orderId'], isNot(equals(sent[1].data['orderId'])));
      env.ack(sent[1].data['orderId']! as String);
      expect(await retry, SubmitResult.accepted);
    });

    test('ACK untuk orderId lain diabaikan', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      env.ack('order-lain');
      expect(await submit, SubmitResult.noResponse);
    });

    test('keranjang kosong, menu habis di keranjang, atau metode tak valid: ditolak lokal tanpa kirim apa pun', () async {
      env.provider.removeCartLine('nasi');
      env.provider.removeCartLine('teh');
      expect(await env.provider.submitOrder(paymentMethod: PaymentMethod.cash), SubmitResult.invalid);

      env.provider.addToCart(_nasi);
      env.hostMenus = <MenuModel>[_nasi.copyWith(isAvailable: false), _teh, _soto];
      env.sendMenuSync(version: 2);
      await waitFor(() => env.provider.cart.hasBlockedLines, reason: 'menu habis');
      expect(await env.provider.submitOrder(paymentMethod: PaymentMethod.cash), SubmitResult.invalid);
      expect(await env.provider.submitOrder(paymentMethod: 'DEBIT'), SubmitResult.invalid);
      expect(env.sent(P2pMessageType.newOrder), isEmpty);
    });

    test('tidak terhubung: gagal kirim tanpa mengirim apa pun', () async {
      await env.service.disconnectClient();
      expect(await env.provider.submitOrder(paymentMethod: PaymentMethod.cash), SubmitResult.sendFailed);
      expect(env.provider.submitError!.contains('Tidak terhubung'), isTrue);
      expect(env.sent(P2pMessageType.newOrder), isEmpty);
    });
  });

  group('Kirim pesanan: QRIS', () {
    late File proof;

    setUp(() async {
      await env.connect();
      await env.fillCart();
      proof = File('${env.dir.path}/bukti.jpg')..writeAsBytesSync(<int>[1, 2, 3]);
    });

    test('file bukti dikirim LEBIH DULU, lalu NEW_ORDER yang merujuk payload id file itu', () async {
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.qris, proofPath: proof.path);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      expect(env.fake.sentFiles, hasLength(1));
      expect(env.fake.sentFiles.single.filePath, proof.path);
      expect(env.fake.sentFiles.single.endpointId, _host);
      final List<String> tail = env.fake.log.where((String l) => l.endsWith(':$_host')).toList();
      expect(tail.lastIndexOf('sendFile:$_host'), lessThan(tail.lastIndexOf('sendBytes:$_host')));
      final Map<String, dynamic> data = env.sent(P2pMessageType.newOrder).single.data;
      expect(data['paymentMethod'], 'QRIS');
      expect(data['proofFilePayloadId'], env.fake.sentFiles.single.payloadId);
      env.ack('order-1');
      expect(await submit, SubmitResult.accepted);
      expect(env.provider.activeOrder?.isQris, isTrue);
    });

    test('QRIS tanpa foto bukti ditolak lokal', () async {
      expect(await env.provider.submitOrder(paymentMethod: PaymentMethod.qris), SubmitResult.invalid);
      expect(env.provider.submitError!.contains('bukti'), isTrue);
      expect(env.fake.sentFiles, isEmpty);
      expect(env.sent(P2pMessageType.newOrder), isEmpty);
    });

    test('file bukti gagal dikirim: NEW_ORDER tidak dikirim', () async {
      final SubmitResult result = await env.provider.submitOrder(
        paymentMethod: PaymentMethod.qris,
        proofPath: '${env.dir.path}/tidak_ada.jpg',
      );
      expect(result, SubmitResult.sendFailed);
      expect(env.sent(P2pMessageType.newOrder), isEmpty);
    });

    test('PROOF_TIMEOUT dari Kasir dijelaskan; kirim ulang mengirim file lagi dengan orderId baru', () async {
      final Future<SubmitResult> first = env.provider.submitOrder(paymentMethod: PaymentMethod.qris, proofPath: proof.path);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      env.ack('order-1', accepted: false, reason: P2pAckReason.proofTimeout);
      expect(await first, SubmitResult.rejected);
      expect(env.provider.submitError!.contains('Bukti pembayaran'), isTrue);

      final Future<SubmitResult> second = env.provider.submitOrder(paymentMethod: PaymentMethod.qris, proofPath: proof.path);
      await env.waitForSent(P2pMessageType.newOrder, 2);
      expect(env.fake.sentFiles, hasLength(2));
      env.ack('order-2');
      expect(await second, SubmitResult.accepted);
    });

    test('prepareProof mengompres lewat ProofCompressor', () async {
      final String path = await env.provider.prepareProof(proof.path);
      expect(File(path).existsSync(), isTrue);
      expect(File(path).lengthSync(), lessThan(ProofCompressor.maxBytes));
    });
  });

  group('Status real-time dan sesi', () {
    Future<void> placeOrder() async {
      await env.connect();
      await env.fillCart();
      final Future<SubmitResult> submit = env.provider.submitOrder(paymentMethod: PaymentMethod.cash);
      await env.waitForSent(P2pMessageType.newOrder, 1);
      env.ack('order-1');
      expect(await submit, SubmitResult.accepted);
    }

    test('STATUS_UPDATE memperbarui UI dan penyimpanan sesi di setiap langkah', () async {
      await placeOrder();
      for (final String s in <String>[OrderStatus.cooking, OrderStatus.ready]) {
        env.status('order-1', s);
        await waitFor(() => env.provider.activeOrder?.status == s, reason: s);
        expect(await _prefString('active_order_status'), s);
        expect(env.provider.savedSession?.status, s);
      }
    });

    test('COMPLETED: sesi dihapus dari penyimpanan tetapi pelacakan tetap menampilkan Selesai', () async {
      await placeOrder();
      env.status('order-1', OrderStatus.completed);
      await waitFor(() => env.provider.activeOrder?.isCompleted ?? false, reason: 'selesai');
      expect(await _prefString('active_order_id'), isNull);
      expect(await _prefString('active_items_json'), isNull);
      expect(env.provider.savedSession, isNull);
      expect(env.provider.activeOrder, isNotNull);

      env.provider.finishOrder();
      expect(env.provider.activeOrder, isNull);
    });

    test('status tidak boleh mundur; pesanan atau status asing diabaikan', () async {
      await placeOrder();
      env.status('order-1', OrderStatus.ready);
      await waitFor(() => env.provider.activeOrder?.status == OrderStatus.ready, reason: 'READY');
      env.status('order-1', OrderStatus.pending);
      env.status('order-lain', OrderStatus.completed);
      env.status('order-1', 'ASING');
      env.fake.simulateBytes(
        _host,
        encodeEnvelope(P2pMessageType.statusUpdate, <String, dynamic>{'orderId': 'order-1'}),
      );
      await settle(80);
      expect(env.provider.activeOrder?.status, OrderStatus.ready);
      expect(await _prefString('active_order_status'), 'READY');
    });
  });

  group('Lanjutkan sesi tersimpan dan pemulihan koneksi', () {
    const List<OrderItemModel> items = <OrderItemModel>[
      OrderItemModel(id: 'o9_0', orderId: 'o9', menuId: 'nasi', menuName: 'Nasi Goreng', qty: 2, price: 18000),
    ];

    Future<void> seedSession({String status = 'COOKING', String table = 'MEJA_04'}) async {
      await const SessionStorage().save(
        ActiveSession(orderId: 'o9', warungId: 'WARUNG_01', tableNumber: table, status: status, items: items),
      );
      await env.provider.init();
    }

    int reconnects() => env.sent(P2pMessageType.reconnectSession).length;

    test('init membaca sesi tersimpan untuk tombol "Lanjutkan Pesanan Terakhir"', () async {
      expect(env.provider.savedSession, isNull);
      await seedSession(table: 'MEJA_07');
      expect(env.provider.savedSession?.tableNumber, 'MEJA_07');
      expect(env.provider.savedSession?.orderId, 'o9');
    });

    test('resume: konek ke warung_id, kirim RECONNECT_SESSION otomatis sekali, status dari Kasir menimpa', () async {
      await seedSession(status: 'PENDING');
      expect(await env.provider.resumeSavedSession(ensurePermissions: _allow), isTrue);
      expect(env.provider.activeOrder?.orderId, 'o9');
      await waitFor(() => reconnects() == 1, reason: 'RECONNECT_SESSION');
      expect(env.sent(P2pMessageType.reconnectSession).single.data['orderId'], 'o9');

      env.status('o9', OrderStatus.ready);
      await waitFor(() => env.provider.activeOrder?.status == OrderStatus.ready, reason: 'status dipulihkan');
      expect(await _prefString('active_order_status'), 'READY');
      await settle(60);
      expect(reconnects(), 1);
    });

    test('resume tidak menunggu daftar menu', () async {
      env.autoMenuSync = false;
      await seedSession();
      expect(await env.provider.resumeSavedSession(ensurePermissions: _allow), isTrue);
      expect(env.provider.phase, ConnectPhase.ready);
    });

    test('resume saat Kasir belum terjangkau: gagal; Coba Lagi berhasil', () async {
      await seedSession();
      env.fake.discoverable = <String, String>{};
      expect(await env.provider.resumeSavedSession(ensurePermissions: _allow), isFalse);
      expect(env.provider.connectError, isNotNull);
      expect(env.provider.savedSession, isNotNull); // sesi tidak hilang

      env.fake.discoverable = <String, String>{_host: 'WARUNG_01'};
      expect(await env.provider.retryConnect(ensurePermissions: _allow), isTrue);
      await waitFor(() => reconnects() == 1, reason: 'RECONNECT_SESSION');
    });

    test('Kasir tidak mengenal pesanan (ACK ditolak): sesi dibersihkan', () async {
      await seedSession();
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await waitFor(() => reconnects() == 1, reason: 'RECONNECT_SESSION');
      env.ack('o9', accepted: false, reason: P2pAckReason.invalid);
      await waitFor(() => env.provider.activeOrder == null, reason: 'sesi dihapus');
      expect(env.provider.savedSession, isNull);
      expect(await _prefString('active_order_id'), isNull);
    });

    test('kembali dari aplikasi lain saat masih tersambung: RECONNECT_SESSION dikirim', () async {
      await seedSession();
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await waitFor(() => reconnects() == 1, reason: 'awal');
      await env.provider.onAppResumed();
      expect(reconnects(), 2);
    });

    test('kembali dari aplikasi lain setelah koneksi putus: tersambung ulang ke warung_id lalu RECONNECT_SESSION', () async {
      await seedSession();
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await waitFor(() => reconnects() == 1, reason: 'awal');
      await env.service.disconnectClient(); // koneksi hilang saat di MBanking
      expect(env.provider.isConnected, isFalse);

      await env.provider.onAppResumed();
      expect(env.provider.isConnected, isTrue);
      await waitFor(() => reconnects() == 2, reason: 'RECONNECT_SESSION setelah sambung ulang');
      expect(env.fake.requested.length, greaterThanOrEqualTo(2));
    });

    test('koneksi terputus tak terduga: sambung ulang otomatis lalu RECONNECT_SESSION', () async {
      await seedSession();
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await waitFor(() => reconnects() == 1, reason: 'awal');
      env.fake.disDisconnected!(_host);
      await waitFor(() => reconnects() == 2, reason: 'RECONNECT_SESSION setelah putus otomatis');
      expect(env.provider.isConnected, isTrue);
    });

    test('onAppResumed berulang bersamaan tidak membanjiri Kasir', () async {
      await seedSession();
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await waitFor(() => reconnects() == 1, reason: 'awal');
      await env.service.disconnectClient();
      await Future.wait<void>(<Future<void>>[env.provider.onAppResumed(), env.provider.onAppResumed(), env.provider.onAppResumed()]);
      await settle(100);
      expect(reconnects(), 2);
    });

    test('tanpa pesanan aktif atau pesanan sudah selesai: onAppResumed tidak melakukan apa pun', () async {
      await env.provider.onAppResumed();
      expect(env.fake.discoveryStarts, 0);
      expect(reconnects(), 0);
    });

    test('memindai meja LAIN tidak mengirim RECONNECT_SESSION untuk pesanan lama', () async {
      await seedSession(table: 'MEJA_04');
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await waitFor(() => reconnects() == 1, reason: 'awal');
      expect(await env.connect(table: 'MEJA_07'), isTrue);
      await settle(80);
      expect(reconnects(), 1);
      expect(env.provider.tableNumber, 'MEJA_07');
    });

    test('lupakan sesi: penyimpanan dan pelacakan dibersihkan', () async {
      await seedSession();
      await env.provider.resumeSavedSession(ensurePermissions: _allow);
      await env.provider.forgetSession();
      expect(env.provider.activeOrder, isNull);
      expect(env.provider.savedSession, isNull);
      expect(await _prefString('active_order_id'), isNull);
    });
  });
}
