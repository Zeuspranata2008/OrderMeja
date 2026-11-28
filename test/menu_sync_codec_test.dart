import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/services/menu_sync_codec.dart';

List<MenuModel> _menus(int count, {String prefix = 'Menu'}) {
  return <MenuModel>[
    for (int i = 0; i < count; i++)
      MenuModel(
        id: 'menu-$i',
        name: '$prefix nomor $i dengan nama yang cukup panjang',
        category: i.isEven ? 'Makanan' : 'Minuman',
        price: 1000 * (i + 1),
        isAvailable: i % 3 != 0,
      ),
  ];
}

Map<String, dynamic> _data(Uint8List bytes) {
  final P2pEnvelope? envelope = decodeEnvelope(bytes);
  expect(envelope, isNotNull);
  expect(envelope!.type, P2pMessageType.menuSync);
  return envelope.data;
}

List<MenuModel> _feedAll(
  MenuSyncAssembler assembler,
  List<Uint8List> parts, {
  String endpoint = 'ep1',
}) {
  MenuSyncData? result;
  for (final Uint8List bytes in parts) {
    result = assembler.addPart(endpoint, _data(bytes)) ?? result;
  }
  expect(result, isNotNull);
  return result!.menus;
}

void main() {
  group('MenuSyncCodec.encodeParts', () {
    test('daftar kecil menjadi satu part', () {
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 1,
        warungName: 'Warung Bu Siti',
        menus: _menus(3),
      );
      expect(parts, hasLength(1));
      final Map<String, dynamic> data = _data(parts.single);
      expect(data['part'], 1);
      expect(data['totalParts'], 1);
      expect(data['warungName'], 'Warung Bu Siti');
      expect(data.containsKey('qrisFilePayloadId'), isFalse);
    });

    test('dipecah dan setiap part <= batas yang diminta', () {
      const int limit = 700;
      final List<MenuModel> menus = _menus(40);
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 7,
        warungName: 'Warung',
        menus: menus,
        qrisFilePayloadId: 123456789012345,
        maxBytes: limit,
      );
      expect(parts.length, greaterThan(1));
      for (int i = 0; i < parts.length; i++) {
        expect(parts[i].length, lessThanOrEqualTo(limit), reason: 'part ${i + 1}');
        final Map<String, dynamic> data = _data(parts[i]);
        expect(data['part'], i + 1);
        expect(data['totalParts'], parts.length);
        expect(data['qrisFilePayloadId'], 123456789012345);
      }
      expect(_feedAll(MenuSyncAssembler(), parts), equals(menus));
    });

    test('batas bawaan 24 KB dihormati untuk daftar besar', () {
      final List<MenuModel> menus = _menus(900);
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 2,
        warungName: 'Warung Besar',
        menus: menus,
      );
      expect(parts.length, greaterThan(1));
      for (final Uint8List bytes in parts) {
        expect(bytes.length, lessThanOrEqualTo(P2pProtocol.maxMessageBytes));
      }
      expect(_feedAll(MenuSyncAssembler(), parts), equals(menus));
    });

    test('karakter Unicode dihitung dalam byte, bukan karakter', () {
      final List<MenuModel> menus = <MenuModel>[
        for (int i = 0; i < 60; i++)
          MenuModel(
            id: 'u$i',
            name: 'Es Teh Manis 🍵🍵🍵 Spesial 茶 $i',
            category: 'Minuman',
            price: 5000,
          ),
      ];
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 1,
        warungName: 'Warung ☕',
        menus: menus,
        maxBytes: 600,
      );
      expect(parts.length, greaterThan(1));
      for (final Uint8List bytes in parts) {
        expect(bytes.length, lessThanOrEqualTo(600));
      }
      expect(_feedAll(MenuSyncAssembler(), parts), equals(menus));
    });

    test('daftar kosong tetap menghasilkan satu part', () {
      final List<Uint8List> parts = MenuSyncCodec.encodeParts(
        menuVersion: 1,
        warungName: 'Warung',
        menus: const <MenuModel>[],
      );
      expect(parts, hasLength(1));
      final MenuSyncData? data = MenuSyncAssembler().addPart(
        'ep1',
        _data(parts.single),
      );
      expect(data, isNotNull);
      expect(data!.menus, isEmpty);
    });

    test('satu menu yang terlalu besar melempar ArgumentError', () {
      final MenuModel huge = MenuModel(
        id: 'x',
        name: 'x' * (P2pProtocol.maxMessageBytes + 10),
        category: 'k',
        price: 1,
      );
      expect(
        () => MenuSyncCodec.encodeParts(
          menuVersion: 1,
          warungName: 'W',
          menus: <MenuModel>[huge],
        ),
        throwsArgumentError,
      );
    });
  });

  group('MenuSyncAssembler', () {
    List<Uint8List> twoParts() => MenuSyncCodec.encodeParts(
          menuVersion: 5,
          warungName: 'Warung',
          menus: _menus(20),
          qrisFilePayloadId: 99,
          maxBytes: 1200,
        );

    test('part tidak berurutan dan duplikat menghasilkan tepat satu hasil', () {
      final List<Uint8List> parts = twoParts();
      expect(parts.length, greaterThan(1));
      final MenuSyncAssembler assembler = MenuSyncAssembler();
      final List<MenuSyncData> results = <MenuSyncData>[];
      final List<Uint8List> shuffled = <Uint8List>[
        parts.last,
        parts.last, // duplikat
        ...parts.reversed.skip(1),
      ];
      for (final Uint8List bytes in shuffled) {
        final MenuSyncData? data = assembler.addPart('ep1', _data(bytes));
        if (data != null) {
          results.add(data);
        }
      }
      expect(results, hasLength(1));
      expect(results.single.menus, equals(_menus(20)));
      expect(results.single.qrisFilePayloadId, 99);
      expect(results.single.menuVersion, 5);
      expect(assembler.incompleteCount, 0);
    });

    test('belum lengkap mengembalikan null', () {
      final List<Uint8List> parts = twoParts();
      final MenuSyncAssembler assembler = MenuSyncAssembler();
      expect(assembler.addPart('ep1', _data(parts.first)), isNull);
      expect(assembler.incompleteCount, 1);
    });

    test('versi lebih baru membuang rakitan lama; versi basi diabaikan', () {
      final List<Uint8List> v1 = MenuSyncCodec.encodeParts(
        menuVersion: 1,
        warungName: 'W',
        menus: _menus(20),
        maxBytes: 1000,
      );
      final List<Uint8List> v2 = MenuSyncCodec.encodeParts(
        menuVersion: 2,
        warungName: 'W',
        menus: _menus(2, prefix: 'Baru'),
      );
      expect(v1.length, greaterThan(1));
      final MenuSyncAssembler assembler = MenuSyncAssembler();
      expect(assembler.addPart('ep1', _data(v1.first)), isNull);
      final MenuSyncData? fresh = assembler.addPart('ep1', _data(v2.single));
      expect(fresh?.menuVersion, 2);
      expect(fresh?.menus, hasLength(2));
      // Sisa part versi 1 yang datang terlambat tidak boleh menimpa.
      for (final Uint8List bytes in v1.skip(1)) {
        expect(assembler.addPart('ep1', _data(bytes)), isNull);
      }
      expect(assembler.incompleteCount, 0);
    });

    test('endpoint berbeda dirakit terpisah', () {
      final List<Uint8List> parts = twoParts();
      final MenuSyncAssembler assembler = MenuSyncAssembler();
      expect(assembler.addPart('epA', _data(parts.first)), isNull);
      expect(assembler.addPart('epB', _data(parts.last)), isNull);
      expect(assembler.incompleteCount, 2);
      assembler.clearEndpoint('epA');
      expect(assembler.incompleteCount, 1);
    });

    test('part tidak valid melempar FormatException', () {
      final Map<String, dynamic> base = _data(
        MenuSyncCodec.encodeParts(
          menuVersion: 1,
          warungName: 'W',
          menus: _menus(1),
        ).single,
      );
      final MenuSyncAssembler assembler = MenuSyncAssembler();
      expect(
        () => assembler.addPart('e', <String, dynamic>{...base, 'part': 0}),
        throwsFormatException,
      );
      expect(
        () => assembler.addPart('e', <String, dynamic>{...base, 'part': 2}),
        throwsFormatException,
      );
      expect(
        () => assembler.addPart('e', <String, dynamic>{...base, 'totalParts': 0}),
        throwsFormatException,
      );
      expect(
        () => assembler.addPart(
          'e',
          <String, dynamic>{...base, 'totalParts': MenuSyncCodec.maxTotalParts + 1},
        ),
        throwsFormatException,
      );
      expect(
        () => assembler.addPart('e', <String, dynamic>{...base, 'menus': 'x'}),
        throwsFormatException,
      );
      expect(
        () => assembler.addPart('e', <String, dynamic>{
          ...base,
          'menus': <Object?>[
            <String, Object?>{'id': 'a'},
          ],
        }),
        throwsFormatException,
      );
    });

    test('MenuSyncData toJson/fromJson bolak-balik', () {
      final MenuSyncData data = MenuSyncData(
        menuVersion: 3,
        warungName: 'Warung',
        qrisFilePayloadId: 42,
        menus: _menus(2),
      );
      final MenuSyncData back = MenuSyncData.fromJson(data.toJson());
      expect(back.menuVersion, 3);
      expect(back.qrisFilePayloadId, 42);
      expect(back.menus, equals(_menus(2)));
    });
  });
}
