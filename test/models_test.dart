import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';

Map<String, Object?> _roundTripJson(Map<String, dynamic> json) {
  return jsonDecode(jsonEncode(json)) as Map<String, Object?>;
}

void main() {
  group('MenuModel', () {
    final Map<String, Object?> row = <String, Object?>{
      'id': 'm1',
      'name': 'Nasi Goreng',
      'category': 'Makanan',
      'price': 18000,
      'image_path': '/data/foto.jpg',
      'is_available': 1,
      'updated_at': '2026-11-18T10:00:00.000',
    };

    test('fromMap lalu toMap menghasilkan baris yang sama', () {
      final MenuModel menu = MenuModel.fromMap(row);
      expect(menu.isAvailable, isTrue);
      expect(menu.price, 18000);
      expect(menu.toMap(), equals(row));
    });

    test('is_available 0 dibaca false dan ditulis 0', () {
      final MenuModel menu = MenuModel.fromMap(<String, Object?>{
        ...row,
        'is_available': 0,
        'image_path': null,
      });
      expect(menu.isAvailable, isFalse);
      expect(menu.imagePath, isNull);
      expect(menu.toMap()['is_available'], 0);
    });

    test('toJson hanya berisi field P2P dan aman lewat jsonEncode', () {
      final MenuModel menu = MenuModel.fromMap(row);
      expect(
        menu.toJson(),
        equals(<String, dynamic>{
          'id': 'm1',
          'name': 'Nasi Goreng',
          'category': 'Makanan',
          'price': 18000,
          'isAvailable': true,
        }),
      );
      final MenuModel back = MenuModel.fromJson(_roundTripJson(menu.toJson()));
      expect(back.id, 'm1');
      expect(back.name, 'Nasi Goreng');
      expect(back.price, 18000);
      expect(back.isAvailable, isTrue);
      expect(back.imagePath, isNull);
    });

    test('menolak data tidak valid dengan FormatException', () {
      expect(
        () => MenuModel.fromMap(<String, Object?>{...row, 'name': null}),
        throwsFormatException,
      );
      expect(
        () => MenuModel.fromMap(<String, Object?>{...row, 'price': -1}),
        throwsFormatException,
      );
      expect(
        () => MenuModel.fromMap(<String, Object?>{...row, 'price': 1.5}),
        throwsFormatException,
      );
      expect(
        () => MenuModel.fromMap(<String, Object?>{...row, 'is_available': 2}),
        throwsFormatException,
      );
      expect(
        () => MenuModel.fromJson(<String, Object?>{
          'id': 'm1',
          'name': 'x',
          'category': '',
          'price': 1,
        }),
        throwsFormatException,
      );
    });

    test('copyWith dan kesamaan nilai', () {
      final MenuModel menu = MenuModel.fromMap(row);
      expect(menu, equals(MenuModel.fromMap(row)));
      expect(menu.copyWith(price: 20000).price, 20000);
      expect(menu.copyWith(price: 20000), isNot(equals(menu)));
    });
  });

  group('OrderItemModel dan OrderLineRequest', () {
    const OrderItemModel item = OrderItemModel(
      id: 'i1',
      orderId: 'o1',
      menuId: 'm1',
      menuName: 'Nasi Goreng',
      qty: 2,
      price: 18000,
      notes: 'pedas',
    );

    test('map dan json bolak-balik', () {
      expect(OrderItemModel.fromMap(item.toMap()), equals(item));
      expect(
        OrderItemModel.fromJson(_roundTripJson(item.toJson())),
        equals(item),
      );
      expect(item.subtotal, 36000);
      expect(item.toMap()['order_id'], 'o1');
    });

    test('qty < 1 ditolak', () {
      final Map<String, Object?> bad = item.toMap()..['qty'] = 0;
      expect(() => OrderItemModel.fromMap(bad), throwsFormatException);
    });

    test('OrderLineRequest: notes opsional dan tanpa harga', () {
      final OrderLineRequest line = OrderLineRequest.fromJson(
        <String, Object?>{'menuId': 'm1', 'qty': 3},
      );
      expect(line.notes, '');
      expect(
        line.toJson(),
        equals(<String, dynamic>{'menuId': 'm1', 'qty': 3, 'notes': ''}),
      );
      expect(
        () => OrderLineRequest.fromJson(
          <String, Object?>{'menuId': 'm1', 'qty': 0},
        ),
        throwsFormatException,
      );
    });
  });

  group('OrderModel', () {
    final OrderModel order = OrderModel(
      id: 'o1',
      tableNumber: 'MEJA_04',
      totalAmount: 36000,
      paymentMethod: PaymentMethod.qris,
      paymentProofPath: '/data/bukti.jpg',
      status: OrderStatus.cooking,
      createdAt: DateTime.parse('2026-11-18T10:30:00.000'),
      isSynced: false,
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
    );

    test('toMap tanpa item, fromMap menerima item terpisah', () {
      final Map<String, Object?> map = order.toMap();
      expect(map.containsKey('items'), isFalse);
      expect(map['is_synced'], 0);
      expect(map['created_at'], '2026-11-18T10:30:00.000');
      expect(OrderModel.fromMap(map, items: order.items), equals(order));
    });

    test('toJson memuat item dan bisa dibaca kembali', () {
      final OrderModel back = OrderModel.fromJson(_roundTripJson(order.toJson()));
      expect(back, equals(order));
      expect(back.items, hasLength(1));
    });

    test('menolak status, metode bayar, dan tanggal tidak valid', () {
      final Map<String, Object?> map = order.toMap();
      expect(
        () => OrderModel.fromMap(<String, Object?>{...map, 'status': 'DONE'}),
        throwsFormatException,
      );
      expect(
        () => OrderModel.fromMap(
          <String, Object?>{...map, 'payment_method': 'DEBIT'},
        ),
        throwsFormatException,
      );
      expect(
        () => OrderModel.fromMap(
          <String, Object?>{...map, 'created_at': 'kemarin'},
        ),
        throwsFormatException,
      );
    });
  });

  group('OrderStatus', () {
    test('alur satu arah tanpa loncat atau mundur', () {
      expect(OrderStatus.canTransition('PENDING', 'COOKING'), isTrue);
      expect(OrderStatus.canTransition('COOKING', 'READY'), isTrue);
      expect(OrderStatus.canTransition('READY', 'COMPLETED'), isTrue);
      expect(OrderStatus.canTransition('PENDING', 'READY'), isFalse);
      expect(OrderStatus.canTransition('PENDING', 'COMPLETED'), isFalse);
      expect(OrderStatus.canTransition('READY', 'COOKING'), isFalse);
      expect(OrderStatus.canTransition('COMPLETED', 'PENDING'), isFalse);
      expect(OrderStatus.canTransition('COOKING', 'COOKING'), isFalse);
      expect(OrderStatus.next('COMPLETED'), isNull);
      expect(OrderStatus.next('ASING'), isNull);
    });

    test('PENDING tidak dihitung sebagai omzet', () {
      expect(OrderStatus.countsTowardRevenue('PENDING'), isFalse);
      expect(OrderStatus.countsTowardRevenue('COOKING'), isTrue);
      expect(OrderStatus.countsTowardRevenue('READY'), isTrue);
      expect(OrderStatus.countsTowardRevenue('COMPLETED'), isTrue);
    });
  });

  group('NewOrderRequest', () {
    final Map<String, Object?> valid = <String, Object?>{
      'orderId': '3f2b8c1e-5d4a-4b7e-9c1d-2a6f8e0b1c3d',
      'tableNumber': 'MEJA_04',
      'paymentMethod': 'QRIS',
      'items': <Object?>[
        <String, Object?>{'menuId': 'm1', 'qty': 2, 'notes': 'pedas'},
        <String, Object?>{'menuId': 'm2', 'qty': 1},
      ],
      'proofFilePayloadId': 123456789012,
    };

    test('parse dan toJson bolak-balik', () {
      final NewOrderRequest request = NewOrderRequest.fromJson(valid);
      expect(request.items, hasLength(2));
      expect(request.proofFilePayloadId, 123456789012);
      final NewOrderRequest back = NewOrderRequest.fromJson(
        _roundTripJson(request.toJson()),
      );
      expect(back.orderId, request.orderId);
      expect(back.items[0].notes, 'pedas');
      expect(back.proofFilePayloadId, 123456789012);
    });

    test('tanpa bukti: proofFilePayloadId null dan tidak ikut toJson', () {
      final Map<String, Object?> cash = <String, Object?>{...valid}
        ..['paymentMethod'] = 'CASH'
        ..remove('proofFilePayloadId');
      final NewOrderRequest request = NewOrderRequest.fromJson(cash);
      expect(request.proofFilePayloadId, isNull);
      expect(request.toJson().containsKey('proofFilePayloadId'), isFalse);
    });

    test('menolak data tidak tepercaya', () {
      expect(
        () => NewOrderRequest.fromJson(<String, Object?>{...valid, 'items': <Object?>[]}),
        throwsFormatException,
      );
      expect(
        () => NewOrderRequest.fromJson(<String, Object?>{...valid, 'orderId': 'a b'}),
        throwsFormatException,
      );
      expect(
        () => NewOrderRequest.fromJson(<String, Object?>{...valid, 'orderId': "x'; DROP"}),
        throwsFormatException,
      );
      expect(
        () => NewOrderRequest.fromJson(<String, Object?>{...valid, 'paymentMethod': 'DEBIT'}),
        throwsFormatException,
      );
      expect(
        () => NewOrderRequest.fromJson(<String, Object?>{...valid, 'proofFilePayloadId': 'abc'}),
        throwsFormatException,
      );
      expect(
        () => NewOrderRequest.fromJson(<String, Object?>{...valid, 'items': 'bukan list'}),
        throwsFormatException,
      );
    });
  });

  group('OrderAck', () {
    test('diterima: bolak-balik', () {
      const OrderAck ack = OrderAck.accepted(
        orderId: 'o1',
        status: OrderStatus.pending,
        totalAmount: 36000,
      );
      final OrderAck back = OrderAck.fromJson(_roundTripJson(ack.toJson()));
      expect(back.accepted, isTrue);
      expect(back.reason, isNull);
      expect(back.totalAmount, 36000);
      expect(ack.toJson().containsKey('reason'), isFalse);
    });

    test('ditolak: memuat reason', () {
      const OrderAck ack = OrderAck.rejected(
        orderId: 'o1',
        reason: 'PROOF_TIMEOUT',
      );
      final OrderAck back = OrderAck.fromJson(_roundTripJson(ack.toJson()));
      expect(back.accepted, isFalse);
      expect(back.reason, 'PROOF_TIMEOUT');
    });
  });
}
