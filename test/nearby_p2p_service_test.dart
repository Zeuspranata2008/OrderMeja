import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';
import 'package:ordermeja/shared/services/menu_sync_codec.dart';
import 'package:ordermeja/shared/services/nearby_p2p_service.dart';

import 'support/fake_nearby_transport.dart';
import 'support/test_utils.dart';

class _Env {
  _Env(this.fake, this.service, this.tmp) {
    service.messages.listen(messages.add);
    service.connectionEvents.listen(connections.add);
    service.fileEvents.listen(files.add);
    service.errors.listen(errors.add);
    service.clientStates.listen(states.add);
  }

  final FakeNearbyTransport fake;
  final NearbyP2PService service;
  final Directory tmp;
  final List<P2pIncomingMessage> messages = <P2pIncomingMessage>[];
  final List<P2pConnectionEvent> connections = <P2pConnectionEvent>[];
  final List<P2pFileReceived> files = <P2pFileReceived>[];
  final List<String> errors = <String>[];
  final List<P2pClientState> states = <P2pClientState>[];
}

Future<_Env> _makeEnv({
  Duration pendingTimeout = const Duration(milliseconds: 150),
  Duration orphanTtl = const Duration(minutes: 5),
  Duration discoveryTimeout = const Duration(milliseconds: 80),
  Duration reconnectBase = const Duration(milliseconds: 10),
  int maxAttempts = 3,
}) async {
  final Directory tmp = await Directory.systemTemp.createTemp('ordermeja_test_');
  final FakeNearbyTransport fake = FakeNearbyTransport();
  final NearbyP2PService service = NearbyP2PService(
    transport: fake,
    documentsDirectory: () async => tmp,
    pendingFileTimeout: pendingTimeout,
    orphanFileTtl: orphanTtl,
    discoveryTimeout: discoveryTimeout,
    reconnectBaseDelay: reconnectBase,
    maxReconnectAttempts: maxAttempts,
  );
  return _Env(fake, service, tmp);
}

Future<void> _closeEnv(_Env env) async {
  await env.service.dispose();
  if (await env.tmp.exists()) {
    await env.tmp.delete(recursive: true);
  }
}

Future<void> _hostWithClient(
  _Env env, {
  String id = 'c1',
  String table = 'MEJA_04',
  String warung = 'WARUNG_01',
}) async {
  if (!env.service.isAdvertising) {
    await env.service.startAdvertising(warung);
  }
  env.fake.advInitiated!(
    id,
    ConnectionInfo('PLG|$warung|$table|abc123', 'token', true),
  );
  await waitFor(() => env.fake.accepted.contains(id), reason: 'accept $id');
  env.fake.advResult!(id, Status.CONNECTED);
  await waitFor(
    () => env.service.connectedClients.containsKey(id),
    reason: 'client $id terhubung',
  );
}

Uint8List _newOrderBytes({String orderId = 'order-1', int? proof}) {
  return encodeEnvelope(
    P2pMessageType.newOrder,
    NewOrderRequest(
      orderId: orderId,
      tableNumber: 'MEJA_04',
      paymentMethod: proof == null ? PaymentMethod.cash : PaymentMethod.qris,
      items: const <OrderLineRequest>[OrderLineRequest(menuId: 'm1', qty: 1)],
      proofFilePayloadId: proof,
    ).toJson(),
  );
}

P2pEnvelope _decodeSent(SentBytes sent) {
  final P2pEnvelope? envelope = decodeEnvelope(sent.bytes);
  expect(envelope, isNotNull);
  return envelope!;
}

List<MenuModel> _menus(int count) => <MenuModel>[
      for (int i = 0; i < count; i++)
        MenuModel(
          id: 'menu-$i',
          name: 'Menu nomor $i dengan nama cukup panjang',
          category: 'Makanan',
          price: 1000 * (i + 1),
        ),
    ];

Future<_Env> _connectedClient(_Env env) async {
  env.fake.discoverable = <String, String>{'epY': 'WARUNG_01'};
  final bool ok = await env.service.connect(
    warungId: 'WARUNG_01',
    tableNumber: 'MEJA_04',
  );
  expect(ok, isTrue);
  return env;
}

void main() {
  group('Host: koneksi', () {
    late _Env env;
    setUp(() async => env = await _makeEnv());
    tearDown(() => _closeEnv(env));

    test('beriklan dengan nama = warung_id, P2P_STAR, serviceId proyek', () async {
      expect(await env.service.startAdvertising('WARUNG_01'), isTrue);
      expect(env.fake.advertisingName, 'WARUNG_01');
      expect(env.fake.advertisingStrategy, Strategy.P2P_STAR);
      expect(env.fake.advertisingServiceId, 'com.ordermeja.pos.p2p');
      expect(env.service.role, P2pRole.host);
    });

    test('startAdvertising gagal dilaporkan, tidak melempar', () async {
      env.fake.advertisingResult = false;
      expect(await env.service.startAdvertising('WARUNG_01'), isFalse);
      expect(env.service.isAdvertising, isFalse);
      await waitFor(() => env.errors.isNotEmpty, reason: 'error dilaporkan');
    });

    test('menolak koneksi dengan warung_id berbeda', () async {
      await env.service.startAdvertising('WARUNG_01');
      env.fake.advInitiated!(
        'c9',
        ConnectionInfo('PLG|WARUNG_02|MEJA_04|abc123', 'token', true),
      );
      await waitFor(() => env.fake.rejected.contains('c9'), reason: 'ditolak');
      await waitFor(() => env.connections.isNotEmpty, reason: 'event rejected');
      expect(env.fake.accepted, isEmpty);
      expect(env.connections.single.status, P2pConnectionStatus.rejected);
      expect(env.connections.single.reason, P2pAckReason.warungMismatch);
    });

    test('menolak nama endpoint yang bukan format Client', () async {
      await env.service.startAdvertising('WARUNG_01');
      env.fake.advInitiated!('c8', ConnectionInfo('peretas', 'token', true));
      await waitFor(() => env.fake.rejected.contains('c8'), reason: 'ditolak');
      await waitFor(() => env.connections.isNotEmpty, reason: 'event rejected');
      expect(env.fake.accepted, isEmpty);
      expect(env.connections.single.reason, P2pAckReason.invalid);
    });

    test('menerima warung yang sama dan melaporkan nomor meja', () async {
      await _hostWithClient(env, table: 'MEJA_07');
      await waitFor(() => env.connections.isNotEmpty, reason: 'event connected');
      expect(env.fake.rejected, isEmpty);
      expect(env.connections.single.status, P2pConnectionStatus.connected);
      expect(env.connections.single.tableNumber, 'MEJA_07');
      expect(env.service.connectedClients['c1']?.tableNumber, 'MEJA_07');
      expect(env.service.connectedEndpointIds, equals(<String>['c1']));
    });

    test('terputus: event disconnected dan Client dihapus', () async {
      await _hostWithClient(env);
      env.fake.advDisconnected!('c1');
      expect(env.service.connectedClients, isEmpty);
      await waitFor(() => env.connections.length >= 2, reason: 'event disconnected');
      expect(env.connections.last.status, P2pConnectionStatus.disconnected);
      expect(env.connections.last.tableNumber, 'MEJA_04');
    });
  });

  group('Host: terima pesan dan race file vs JSON', () {
    late _Env env;
    setUp(() async => env = await _makeEnv());
    tearDown(() => _closeEnv(env));

    test('NEW_ORDER tanpa file langsung diteruskan', () async {
      await _hostWithClient(env);
      env.fake.simulateBytes('c1', _newOrderBytes());
      await waitFor(() => env.messages.isNotEmpty, reason: 'pesan diterima');
      expect(env.messages.single.type, P2pMessageType.newOrder);
      expect(env.messages.single.endpointId, 'c1');
      expect(env.messages.single.filePath, isNull);
      expect(
        NewOrderRequest.fromJson(env.messages.single.data).orderId,
        'order-1',
      );
    });

    test('file datang SEBELUM JSON: langsung diproses dengan path file', () async {
      await _hostWithClient(env);
      env.fake.simulateFileStart('c1', 777, 'content://bukti/777');
      env.fake.simulateTransfer('c1', 777, PayloadStatus.SUCCESS);
      await waitFor(() => env.files.isNotEmpty, reason: 'file selesai');
      expect(env.files.single.payloadId, 777);
      expect(env.files.single.path.contains('p2p_files'), isTrue);

      env.fake.simulateBytes('c1', _newOrderBytes(proof: 777));
      await waitFor(() => env.messages.isNotEmpty, reason: 'pesan diteruskan');
      expect(env.messages.single.filePath, env.files.single.path);
      expect(File(env.messages.single.filePath!).existsSync(), isTrue);
      expect(env.fake.sentBytes, isEmpty); // tidak ada ORDER_ACK penolakan
    });

    test('file datang SESUDAH JSON: pesan menunggu lalu dilepas', () async {
      await _hostWithClient(env);
      env.fake.simulateBytes('c1', _newOrderBytes(proof: 888));
      await settle();
      expect(env.messages, isEmpty); // ditahan, file belum ada

      env.fake.simulateFileStart('c1', 888, 'content://bukti/888');
      await settle(40);
      expect(env.messages, isEmpty); // file mulai tapi belum selesai

      env.fake.simulateTransfer('c1', 888, PayloadStatus.SUCCESS);
      await waitFor(() => env.messages.isNotEmpty, reason: 'pesan dilepas');
      expect(env.messages.single.filePath, env.files.single.path);
      expect(File(env.messages.single.filePath!).existsSync(), isTrue);
      expect(env.fake.sentBytes, isEmpty);
    });

    test('IN_PROGRESS tidak menyelesaikan file', () async {
      await _hostWithClient(env);
      env.fake.simulateBytes('c1', _newOrderBytes(proof: 555));
      env.fake.simulateFileStart('c1', 555, 'content://bukti/555');
      env.fake.simulateTransfer('c1', 555, PayloadStatus.IN_PROGRESS);
      await settle(60);
      expect(env.messages, isEmpty);
      expect(env.files, isEmpty);
    });

    test('timeout: ORDER_ACK ditolak PROOF_TIMEOUT dan pesan tidak diteruskan',
        () async {
      await _hostWithClient(env);
      env.fake.simulateBytes('c1', _newOrderBytes(orderId: 'o-timeout', proof: 999));
      await waitFor(
        () => env.fake.sentBytes.isNotEmpty,
        reason: 'ORDER_ACK PROOF_TIMEOUT',
      );
      final P2pEnvelope ack = _decodeSent(env.fake.sentBytes.single);
      expect(env.fake.sentBytes.single.endpointId, 'c1');
      expect(ack.type, P2pMessageType.orderAck);
      final OrderAck parsed = OrderAck.fromJson(ack.data);
      expect(parsed.orderId, 'o-timeout');
      expect(parsed.accepted, isFalse);
      expect(parsed.reason, P2pAckReason.proofTimeout);
      expect(env.messages, isEmpty);
    });

    test('file gagal: ORDER_ACK ditolak segera tanpa menunggu timeout', () async {
      final _Env slow = await _makeEnv(pendingTimeout: const Duration(seconds: 30));
      try {
        await _hostWithClient(slow);
        slow.fake.simulateBytes('c1', _newOrderBytes(orderId: 'o-fail', proof: 321));
        slow.fake.simulateFileStart('c1', 321, 'content://bukti/321');
        slow.fake.simulateTransfer('c1', 321, PayloadStatus.FAILURE);
        await waitFor(
          () => slow.fake.sentBytes.isNotEmpty,
          timeout: const Duration(seconds: 2),
          reason: 'ORDER_ACK penolakan segera',
        );
        expect(
          OrderAck.fromJson(_decodeSent(slow.fake.sentBytes.single).data).reason,
          P2pAckReason.proofTimeout,
        );
        expect(slow.messages, isEmpty);
      } finally {
        await _closeEnv(slow);
      }
    });

    test('Client tidak bisa memakai file milik Client lain', () async {
      await _hostWithClient(env, id: 'c1');
      await _hostWithClient(env, id: 'c2', table: 'MEJA_05');
      env.fake.simulateFileStart('c1', 111, 'content://bukti/111');
      env.fake.simulateTransfer('c1', 111, PayloadStatus.SUCCESS);
      await waitFor(() => env.files.isNotEmpty, reason: 'file c1 selesai');

      env.fake.simulateBytes('c2', _newOrderBytes(orderId: 'o-curang', proof: 111));
      await waitFor(
        () => env.fake.sentBytes.isNotEmpty,
        reason: 'penolakan untuk c2',
      );
      expect(env.fake.sentBytes.single.endpointId, 'c2');
      expect(env.messages, isEmpty);
    });

    test('pesan c2 sudah menunggu lalu file milik c1 selesai: c2 ditolak', () async {
      await _hostWithClient(env, id: 'c1');
      await _hostWithClient(env, id: 'c2', table: 'MEJA_05');
      env.fake.simulateBytes('c2', _newOrderBytes(orderId: 'o-antre', proof: 112));
      await settle(30); // c2 menunggu, pemilik file belum diketahui

      env.fake.simulateFileStart('c1', 112, 'content://bukti/112');
      env.fake.simulateTransfer('c1', 112, PayloadStatus.SUCCESS);
      await waitFor(
        () => env.fake.sentBytes.isNotEmpty,
        reason: 'penolakan untuk c2',
      );
      expect(env.fake.sentBytes.single.endpointId, 'c2');
      expect(env.messages, isEmpty);
    });

    test('salinan file gagal: pesan yang menunggu ditolak', () async {
      env.fake.copyResult = false;
      await _hostWithClient(env);
      env.fake.simulateBytes('c1', _newOrderBytes(orderId: 'o-copy', proof: 222));
      env.fake.simulateFileStart('c1', 222, 'content://bukti/222');
      env.fake.simulateTransfer('c1', 222, PayloadStatus.SUCCESS);
      await waitFor(
        () => env.fake.sentBytes.isNotEmpty,
        reason: 'penolakan karena salinan gagal',
      );
      expect(env.files, isEmpty);
      expect(env.messages, isEmpty);
      expect(env.errors, isNotEmpty);
    });

    test('file yang tidak pernah dirujuk dihapus setelah TTL', () async {
      final _Env ttl = await _makeEnv(orphanTtl: const Duration(milliseconds: 80));
      try {
        await _hostWithClient(ttl);
        ttl.fake.simulateFileStart('c1', 444, 'content://yatim/444');
        ttl.fake.simulateTransfer('c1', 444, PayloadStatus.SUCCESS);
        await waitFor(() => ttl.files.isNotEmpty, reason: 'file selesai');
        final String path = ttl.files.single.path;
        expect(File(path).existsSync(), isTrue);
        await waitFor(() => !File(path).existsSync(), reason: 'file yatim dihapus');
      } finally {
        await _closeEnv(ttl);
      }
    });

    test('file yang dipakai pesan TIDAK dihapus oleh TTL', () async {
      final _Env ttl = await _makeEnv(orphanTtl: const Duration(milliseconds: 80));
      try {
        await _hostWithClient(ttl);
        ttl.fake.simulateFileStart('c1', 445, 'content://bukti/445');
        ttl.fake.simulateTransfer('c1', 445, PayloadStatus.SUCCESS);
        await waitFor(() => ttl.files.isNotEmpty, reason: 'file selesai');
        ttl.fake.simulateBytes('c1', _newOrderBytes(proof: 445));
        await waitFor(() => ttl.messages.isNotEmpty, reason: 'pesan');
        await settle(200);
        expect(File(ttl.messages.single.filePath!).existsSync(), isTrue);
      } finally {
        await _closeEnv(ttl);
      }
    });

    test('pesan di luar peran, tak terbaca, dan dari endpoint asing diabaikan',
        () async {
      await _hostWithClient(env);
      // MENU_SYNC bukan untuk Host.
      env.fake.simulateBytes(
        'c1',
        encodeEnvelope(P2pMessageType.menuSync, <String, dynamic>{'x': 1}),
      );
      // Sampah.
      env.fake.simulateBytes('c1', Uint8List.fromList(<int>[1, 2, 3]));
      // Endpoint yang tidak terhubung.
      env.fake.simulateBytes('asing', _newOrderBytes());
      await settle();
      expect(env.messages, isEmpty);
      expect(env.errors.length, greaterThanOrEqualTo(2));
    });

    test('RECONNECT_SESSION diteruskan ke pemakai', () async {
      await _hostWithClient(env);
      env.fake.simulateBytes(
        'c1',
        encodeEnvelope(
          P2pMessageType.reconnectSession,
          <String, dynamic>{'orderId': 'o-1'},
        ),
      );
      await waitFor(() => env.messages.isNotEmpty, reason: 'pesan');
      expect(env.messages.single.type, P2pMessageType.reconnectSession);
      expect(env.messages.single.data['orderId'], 'o-1');
    });

    test('dispose menghapus file yang belum terpakai dan menutup stream', () async {
      final _Env local = await _makeEnv();
      await _hostWithClient(local);
      local.fake.simulateFileStart('c1', 666, 'content://yatim/666');
      local.fake.simulateTransfer('c1', 666, PayloadStatus.SUCCESS);
      await waitFor(() => local.files.isNotEmpty, reason: 'file selesai');
      final String path = local.files.single.path;
      await local.service.dispose();
      expect(File(path).existsSync(), isFalse);
      await local.tmp.delete(recursive: true);
    });
  });

  group('Host: kirim', () {
    late _Env env;
    setUp(() async => env = await _makeEnv());
    tearDown(() => _closeEnv(env));

    test('MENU_SYNC: file QRIS dikirim LEBIH DULU, id-nya ikut di JSON', () async {
      await _hostWithClient(env);
      final File qris = File('${env.tmp.path}/qris.png');
      await qris.writeAsBytes(<int>[1, 2, 3]);

      final bool ok = await env.service.sendMenuSync(
        'c1',
        menuVersion: 4,
        warungName: 'Warung Bu Siti',
        menus: _menus(3),
        qrisFilePath: qris.path,
      );
      expect(ok, isTrue);
      expect(env.fake.log, equals(<String>['sendFile:c1', 'sendBytes:c1']));
      final P2pEnvelope sync = _decodeSent(env.fake.sentBytes.single);
      expect(sync.data['qrisFilePayloadId'], env.fake.sentFiles.single.payloadId);
      expect(sync.data['menuVersion'], 4);
    });

    test('MENU_SYNC tanpa QRIS: tidak ada file dikirim', () async {
      await _hostWithClient(env);
      await env.service.sendMenuSync(
        'c1',
        menuVersion: 1,
        warungName: 'W',
        menus: _menus(2),
      );
      expect(env.fake.sentFiles, isEmpty);
      expect(_decodeSent(env.fake.sentBytes.single).data.containsKey('qrisFilePayloadId'), isFalse);
    });

    test('file QRIS hilang: menu tetap terkirim tanpa qrisFilePayloadId', () async {
      await _hostWithClient(env);
      final bool ok = await env.service.sendMenuSync(
        'c1',
        menuVersion: 1,
        warungName: 'W',
        menus: _menus(2),
        qrisFilePath: '${env.tmp.path}/tidak_ada.png',
      );
      expect(ok, isTrue);
      expect(env.fake.sentFiles, isEmpty);
      expect(env.errors, isNotEmpty);
    });

    test('menu besar dipecah menjadi beberapa pesan <= 24 KB', () async {
      await _hostWithClient(env);
      await env.service.sendMenuSync(
        'c1',
        menuVersion: 1,
        warungName: 'W',
        menus: _menus(900),
      );
      expect(env.fake.sentBytes.length, greaterThan(1));
      for (final SentBytes sent in env.fake.sentBytes) {
        expect(sent.bytes.length, lessThanOrEqualTo(P2pProtocol.maxMessageBytes));
      }
    });

    test('broadcastMenuSync mengirim ke semua Client', () async {
      await _hostWithClient(env, id: 'c1');
      await _hostWithClient(env, id: 'c2', table: 'MEJA_05');
      final int count = await env.service.broadcastMenuSync(
        menuVersion: 2,
        warungName: 'W',
        menus: _menus(2),
      );
      expect(count, 2);
      expect(
        env.fake.sentBytes.map((SentBytes s) => s.endpointId).toList(),
        equals(<String>['c1', 'c2']),
      );
    });

    test('sendMessage menolak pesan tidak valid tanpa melempar', () async {
      await _hostWithClient(env);
      expect(await env.service.sendMessage('c1', 'TIPE_ASING'), isFalse);
      expect(env.fake.sentBytes, isEmpty);
      expect(env.errors, isNotEmpty);
    });
  });

  group('Client: koneksi', () {
    late _Env env;
    setUp(() async => env = await _makeEnv());
    tearDown(() => _closeEnv(env));

    test('hanya konek ke endpoint bernama sama dengan warung_id', () async {
      env.fake.discoverable = <String, String>{
        'epX': 'WARUNG_99',
        'epY': 'WARUNG_01',
        'epZ': 'PLG|WARUNG_01|MEJA_01|zzzzzz',
      };
      final bool ok = await env.service.connect(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isTrue);
      expect(env.fake.requested, equals(<String>['epY']));
      expect(env.service.hostEndpointId, 'epY');
      expect(env.service.clientState, P2pClientState.connected);
      await waitFor(() => env.connections.isNotEmpty, reason: 'event connected');
      expect(env.connections.single.status, P2pConnectionStatus.connected);
      // Pencarian dihentikan setelah terhubung.
      expect(env.fake.discoveryStops, greaterThanOrEqualTo(1));
    });

    test('nama endpoint Client: PLG|WARUNG|MEJA|id acak pendek', () async {
      await _connectedClient(env);
      final ClientEndpointName? name = ClientEndpointName.parse(
        env.fake.requestNickname,
      );
      expect(name, isNotNull);
      expect(name!.warungId, 'WARUNG_01');
      expect(name.tableNumber, 'MEJA_04');
      expect(name.shortId.length, 6);
    });

    test('menolak Kasir yang menyebut nama warung lain saat connection initiated',
        () async {
      env.fake.discoverable = <String, String>{'epY': 'WARUNG_01'};
      env.fake.initiatedNameOverride = 'WARUNG_99';
      final bool ok = await env.service.connect(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isFalse);
      expect(env.fake.rejected, contains('epY'));
      expect(env.service.clientState, P2pClientState.failed);
    });

    test('Kasir tidak ditemukan: timeout, gagal, tanpa crash', () async {
      final bool ok = await env.service.connect(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isFalse);
      expect(env.service.clientState, P2pClientState.failed);
      expect(env.errors.single.contains('Kasir tidak ditemukan'), isTrue);
      expect(env.fake.discoveryStops, greaterThanOrEqualTo(1));
    });

    test('data QR tidak valid ditolak sebelum menyentuh jaringan', () async {
      final bool ok = await env.service.connect(
        warungId: 'WARUNG|01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isFalse);
      expect(env.fake.discoveryStarts, 0);
      expect(env.errors, isNotEmpty);
    });

    test('Kasir menolak: connect false', () async {
      env.fake.discoverable = <String, String>{'epY': 'WARUNG_01'};
      env.fake.connectResult = Status.REJECTED;
      final bool ok = await env.service.connect(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isFalse);
      await waitFor(() => env.connections.isNotEmpty, reason: 'event rejected');
      expect(env.connections.single.status, P2pConnectionStatus.rejected);
    });

    test('sendToHost tanpa koneksi mengembalikan false', () async {
      expect(await env.service.sendToHost(P2pMessageType.reconnectSession), isFalse);
      expect(env.errors, isNotEmpty);
    });

    test('sendToHost mengirim ke endpoint Kasir', () async {
      await _connectedClient(env);
      final bool ok = await env.service.sendToHost(
        P2pMessageType.reconnectSession,
        <String, dynamic>{'orderId': 'o-1'},
      );
      expect(ok, isTrue);
      expect(env.fake.sentBytes.single.endpointId, 'epY');
    });
  });

  group('Client: auto-reconnect', () {
    late _Env env;
    setUp(() async => env = await _makeEnv());
    tearDown(() => _closeEnv(env));

    test('backoffDelay: 2, 4, 8, 16 lalu dibatasi 30 detik', () {
      expect(
        <int>[1, 2, 3, 4, 5, 6].map((int a) => NearbyP2PService.backoffDelay(a).inSeconds).toList(),
        equals(<int>[2, 4, 8, 16, 30, 30]),
      );
      expect(NearbyP2PService.backoffDelay(0).inSeconds, 2);
      expect(NearbyP2PService.backoffDelay(100).inSeconds, 30);
    });

    test('terputus tak terduga: otomatis tersambung lagi', () async {
      await _connectedClient(env);
      env.fake.disDisconnected!('epY');
      expect(env.service.clientState, P2pClientState.reconnecting);
      await waitFor(
        () => env.service.clientState == P2pClientState.connected,
        reason: 'tersambung kembali',
      );
      expect(env.fake.discoveryStarts, 2);
      await waitFor(() => env.connections.length >= 3, reason: 'tiga event koneksi');
      expect(
        env.connections.map((P2pConnectionEvent e) => e.status).toList(),
        equals(<P2pConnectionStatus>[
          P2pConnectionStatus.connected,
          P2pConnectionStatus.disconnected,
          P2pConnectionStatus.connected,
        ]),
      );
    });

    test('gagal terus: berhenti setelah maxAttempts dan status failed', () async {
      await _connectedClient(env);
      env.fake.discoverable = <String, String>{};
      env.fake.disDisconnected!('epY');
      await waitFor(
        () => env.service.clientState == P2pClientState.failed,
        timeout: const Duration(seconds: 3),
        reason: 'status failed',
      );
      expect(env.fake.discoveryStarts, 1 + 3); // 1 koneksi awal + 3 percobaan
      expect(env.errors.any((String e) => e.contains('3 percobaan')), isTrue);
    });

    test('disconnectClient menghentikan percobaan ulang', () async {
      await _connectedClient(env);
      env.fake.discoverable = <String, String>{};
      env.fake.disDisconnected!('epY');
      await settle(30);
      await env.service.disconnectClient();
      final int starts = env.fake.discoveryStarts;
      await settle(300);
      expect(env.fake.discoveryStarts, starts);
      expect(env.service.clientState, P2pClientState.idle);
    });

    test('connectWithRetry berhasil pada percobaan kedua', () async {
      env.fake.onDiscoveryStarted = (int count) {
        if (count == 2) {
          env.fake.discoverable = <String, String>{'epY': 'WARUNG_01'};
        }
      };
      final bool ok = await env.service.connectWithRetry(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isTrue);
      expect(env.fake.discoveryStarts, 2);
      expect(env.service.clientState, P2pClientState.connected);
    });

    test('connectWithRetry habis percobaan mengembalikan false', () async {
      final bool ok = await env.service.connectWithRetry(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
      );
      expect(ok, isFalse);
      expect(env.fake.discoveryStarts, 3);
      expect(env.service.clientState, P2pClientState.failed);
    });
  });

  group('Client: terima pesan', () {
    late _Env env;
    setUp(() async => env = await _makeEnv());
    tearDown(() => _closeEnv(env));

    List<Uint8List> qrisParts() => MenuSyncCodec.encodeParts(
          menuVersion: 3,
          warungName: 'Warung Bu Siti',
          menus: _menus(30),
          qrisFilePayloadId: 4242,
          maxBytes: 900,
        );

    void expectCompleteMenu(P2pIncomingMessage message) {
      expect(message.type, P2pMessageType.menuSync);
      final MenuSyncData data = MenuSyncData.fromJson(message.data);
      expect(data.menus, equals(_menus(30)));
      expect(data.warungName, 'Warung Bu Siti');
    }

    test('MENU_SYNC multi-part: file QRIS tiba SEBELUM part', () async {
      await _connectedClient(env);
      final List<Uint8List> parts = qrisParts();
      expect(parts.length, greaterThan(1));
      env.fake.simulateFileStart('epY', 4242, 'content://qris/4242');
      env.fake.simulateTransfer('epY', 4242, PayloadStatus.SUCCESS);
      await waitFor(() => env.files.isNotEmpty, reason: 'file QRIS selesai');

      for (final Uint8List bytes in parts.reversed) {
        env.fake.simulateBytes('epY', bytes);
      }
      await waitFor(() => env.messages.isNotEmpty, reason: 'menu lengkap');
      expect(env.messages, hasLength(1));
      expectCompleteMenu(env.messages.single);
      expect(env.messages.single.filePath, env.files.single.path);
    });

    test('MENU_SYNC multi-part: file QRIS tiba SESUDAH part', () async {
      await _connectedClient(env);
      for (final Uint8List bytes in qrisParts()) {
        env.fake.simulateBytes('epY', bytes);
      }
      await settle();
      expect(env.messages, isEmpty); // menunggu file QRIS

      env.fake.simulateFileStart('epY', 4242, 'content://qris/4242');
      env.fake.simulateTransfer('epY', 4242, PayloadStatus.SUCCESS);
      await waitFor(() => env.messages.isNotEmpty, reason: 'menu dilepas');
      expect(env.messages, hasLength(1));
      expectCompleteMenu(env.messages.single);
      expect(File(env.messages.single.filePath!).existsSync(), isTrue);
    });

    test('QRIS timeout: menu tetap diberikan tanpa file', () async {
      await _connectedClient(env);
      for (final Uint8List bytes in qrisParts()) {
        env.fake.simulateBytes('epY', bytes);
      }
      await waitFor(() => env.messages.isNotEmpty, reason: 'menu setelah timeout');
      expect(env.messages.single.filePath, isNull);
      expect(env.messages.single.data.containsKey('qrisFilePayloadId'), isFalse);
      expect(
        MenuSyncData.fromJson(env.messages.single.data).menus,
        equals(_menus(30)),
      );
      expect(env.errors.any((String e) => e.contains('QRIS')), isTrue);
    });

    test('MENU_SYNC tanpa QRIS langsung diteruskan', () async {
      await _connectedClient(env);
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 1,
        warungName: 'W',
        menus: _menus(2),
      );
      env.fake.simulateBytes('epY', parts.single);
      await waitFor(() => env.messages.isNotEmpty, reason: 'menu');
      expect(env.messages.single.filePath, isNull);
    });

    test('part MENU_SYNC rusak dilaporkan, tidak crash', () async {
      await _connectedClient(env);
      env.fake.simulateBytes(
        'epY',
        encodeEnvelope(P2pMessageType.menuSync, <String, dynamic>{
          'menuVersion': 1,
          'warungName': 'W',
          'part': 5,
          'totalParts': 2,
          'menus': <Object?>[],
        }),
      );
      await settle();
      expect(env.messages, isEmpty);
      expect(env.errors, isNotEmpty);
    });

    test('ORDER_ACK dan STATUS_UPDATE diteruskan; NEW_ORDER dari Kasir diabaikan',
        () async {
      await _connectedClient(env);
      env.fake.simulateBytes(
        'epY',
        encodeEnvelope(
          P2pMessageType.orderAck,
          const OrderAck.accepted(
            orderId: 'o-1',
            status: OrderStatus.pending,
            totalAmount: 18000,
          ).toJson(),
        ),
      );
      env.fake.simulateBytes(
        'epY',
        encodeEnvelope(
          P2pMessageType.statusUpdate,
          <String, dynamic>{'orderId': 'o-1', 'status': 'COOKING'},
        ),
      );
      env.fake.simulateBytes('epY', _newOrderBytes());
      await waitFor(() => env.messages.length >= 2, reason: 'dua pesan sah');
      await settle();
      expect(
        env.messages.map((P2pIncomingMessage m) => m.type).toList(),
        equals(<String>[P2pMessageType.orderAck, P2pMessageType.statusUpdate]),
      );
      expect(env.errors, isNotEmpty);
    });
  });
}
