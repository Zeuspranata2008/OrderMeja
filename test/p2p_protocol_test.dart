import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  group('TableQrPayload.parse', () {
    test('menerima format valid', () {
      final TableQrPayload? qr =
          TableQrPayload.parse('ORDERMEJA|WARUNG_01|MEJA_04');
      expect(qr, isNotNull);
      expect(qr!.warungId, 'WARUNG_01');
      expect(qr.tableNumber, 'MEJA_04');
      expect(qr.encode(), 'ORDERMEJA|WARUNG_01|MEJA_04');
    });

    test('menolak input tidak valid', () {
      const List<String?> invalid = <String?>[
        null,
        '',
        'ORDERMEJA',
        'ORDERMEJA|WARUNG_01',
        'ORDERMEJA|WARUNG_01|MEJA_04|EXTRA',
        'ordermeja|WARUNG_01|MEJA_04',
        'LAIN|WARUNG_01|MEJA_04',
        'ORDERMEJA||MEJA_04',
        'ORDERMEJA|WARUNG_01|',
        'ORDERMEJA| WARUNG_01|MEJA_04',
        'ORDERMEJA|WARUNG_01|MEJA_04 ',
      ];
      for (final String? raw in invalid) {
        expect(TableQrPayload.parse(raw), isNull, reason: 'raw: $raw');
      }
    });
  });

  group('ClientEndpointName', () {
    test('encode lalu parse menghasilkan data yang sama', () {
      const ClientEndpointName name = ClientEndpointName(
        warungId: 'WARUNG_01',
        tableNumber: 'MEJA_04',
        shortId: 'a1b2',
      );
      expect(name.encode(), 'PLG|WARUNG_01|MEJA_04|a1b2');
      final ClientEndpointName? parsed =
          ClientEndpointName.parse(name.encode());
      expect(parsed?.warungId, 'WARUNG_01');
      expect(parsed?.tableNumber, 'MEJA_04');
      expect(parsed?.shortId, 'a1b2');
    });

    test('menolak format salah', () {
      expect(ClientEndpointName.parse('WARUNG_01'), isNull);
      expect(ClientEndpointName.parse('PLG|WARUNG_01|MEJA_04'), isNull);
      expect(ClientEndpointName.parse('XXX|A|B|C'), isNull);
    });
  });

  group('envelope', () {
    test('encode lalu decode bolak-balik', () {
      final Uint8List bytes = encodeEnvelope(
        P2pMessageType.orderAck,
        <String, dynamic>{'orderId': 'abc', 'accepted': true},
      );
      final Map<String, dynamic> raw =
          jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect(raw['v'], 1);
      expect(raw['type'], 'ORDER_ACK');

      final P2pEnvelope? env = decodeEnvelope(bytes);
      expect(env, isNotNull);
      expect(env!.type, P2pMessageType.orderAck);
      expect(env.data, <String, dynamic>{'orderId': 'abc', 'accepted': true});
    });

    test('encode menolak tipe tidak dikenal, kunci terlarang, dan terlalu besar',
        () {
      expect(() => encodeEnvelope('LAIN'), throwsArgumentError);
      expect(
        () => encodeEnvelope(
          P2pMessageType.newOrder,
          <String, dynamic>{'type': 'x'},
        ),
        throwsArgumentError,
      );
      expect(
        () => encodeEnvelope(
          P2pMessageType.menuSync,
          <String, dynamic>{'blob': 'x' * (P2pProtocol.maxMessageBytes + 1)},
        ),
        throwsArgumentError,
      );
    });

    test('decode mengembalikan null untuk input rusak', () {
      expect(decodeEnvelope(Uint8List(0)), isNull);
      expect(decodeEnvelope(_bytes('bukan json')), isNull);
      expect(decodeEnvelope(_bytes('[1,2]')), isNull);
      expect(decodeEnvelope(_bytes('{"v":2,"type":"MENU_SYNC"}')), isNull);
      expect(decodeEnvelope(_bytes('{"v":1.0,"type":"MENU_SYNC"}')), isNull);
      expect(decodeEnvelope(_bytes('{"v":1,"type":"LAIN"}')), isNull);
      expect(decodeEnvelope(_bytes('{"v":1}')), isNull);
      expect(decodeEnvelope(Uint8List.fromList(<int>[0xff, 0xfe])), isNull);
    });
  });
}
