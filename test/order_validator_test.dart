import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/order_validator.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';

final DateTime _now = DateTime(2026, 11, 19, 10, 30);

Map<String, MenuModel> _menus({
  int nasiPrice = 18000,
  bool nasiAvailable = true,
  bool sotoAvailable = true,
}) {
  final List<MenuModel> list = <MenuModel>[
    MenuModel(id: 'nasi', name: 'Nasi Goreng', category: 'Makanan', price: nasiPrice, isAvailable: nasiAvailable),
    const MenuModel(id: 'teh', name: 'Es Teh', category: 'Minuman', price: 5000),
    MenuModel(id: 'soto', name: 'Soto Ayam', category: 'Makanan', price: 15000, isAvailable: sotoAvailable),
  ];
  return <String, MenuModel>{for (final MenuModel m in list) m.id: m};
}

NewOrderRequest _request({
  String id = 'order-1',
  String table = 'MEJA_04',
  String method = PaymentMethod.cash,
  List<OrderLineRequest> lines = const <OrderLineRequest>[
    OrderLineRequest(menuId: 'nasi', qty: 2, notes: 'pedas'),
    OrderLineRequest(menuId: 'teh', qty: 3),
  ],
  int? proof,
}) {
  return NewOrderRequest(
    orderId: id,
    tableNumber: table,
    paymentMethod: method,
    items: lines,
    proofFilePayloadId: proof,
  );
}

NewOrderDecision _decide(
  NewOrderRequest request, {
  OrderModel? existing,
  Map<String, MenuModel>? menus,
  bool accepting = true,
  String? expectedTable,
  String? proofPath,
}) {
  return decideNewOrder(
    request: request,
    existingOrder: existing,
    menusById: menus ?? _menus(),
    now: _now,
    acceptingOrders: accepting,
    expectedTableNumber: expectedTable,
    proofFilePath: proofPath,
  );
}

OrderModel _accepted(NewOrderDecision decision) {
  expect(decision, isA<NewOrderAccept>());
  return (decision as NewOrderAccept).order;
}

NewOrderReject _rejected(NewOrderDecision decision) {
  expect(decision, isA<NewOrderReject>());
  return decision as NewOrderReject;
}

void main() {
  group('Total dihitung ulang dari harga SQLite', () {
    test('total = SUM(qty x harga menu di database)', () {
      final OrderModel order = _accepted(_decide(_request()));
      expect(order.totalAmount, 2 * 18000 + 3 * 5000);
      expect(order.items, hasLength(2));
      expect(order.items[0].price, 18000);
      expect(order.items[0].menuName, 'Nasi Goreng');
      expect(order.items[0].qty, 2);
      expect(order.items[1].price, 5000);
    });

    test('harga berubah di database -> total ikut berubah (bukan harga lama)', () {
      final OrderModel order = _accepted(_decide(_request(), menus: _menus(nasiPrice: 20000)));
      expect(order.totalAmount, 2 * 20000 + 3 * 5000);
      expect(order.items[0].price, 20000);
    });

    test('field harga/total palsu dari Client diabaikan sepenuhnya', () {
      final NewOrderRequest tampered = NewOrderRequest.fromJson(<String, Object?>{
        'orderId': 'order-1',
        'tableNumber': 'MEJA_04',
        'paymentMethod': 'CASH',
        'totalAmount': 1,
        'price': 1,
        'items': <Object?>[
          <String, Object?>{'menuId': 'nasi', 'qty': 2, 'price': 1, 'menuName': 'Gratis'},
        ],
      });
      final OrderModel order = _accepted(_decide(tampered));
      expect(order.totalAmount, 36000);
      expect(order.items.single.price, 18000);
      expect(order.items.single.menuName, 'Nasi Goreng');
    });

    test('total selalu sama dengan jumlah subtotal item', () {
      for (int qty = 1; qty <= 25; qty++) {
        final OrderModel order = _accepted(
          _decide(
            _request(
              lines: <OrderLineRequest>[
                OrderLineRequest(menuId: 'nasi', qty: qty),
                OrderLineRequest(menuId: 'nasi', qty: qty + 1),
                const OrderLineRequest(menuId: 'teh', qty: 7),
              ],
            ),
          ),
        );
        final int sum = order.items.fold<int>(0, (int s, OrderItemModel i) => s + i.subtotal);
        expect(order.totalAmount, sum, reason: 'qty $qty');
      }
    });

    test('baris menu yang sama tetap terpisah, id item unik dan deterministik', () {
      final OrderModel order = _accepted(
        _decide(
          _request(
            lines: const <OrderLineRequest>[
              OrderLineRequest(menuId: 'nasi', qty: 1, notes: 'pedas'),
              OrderLineRequest(menuId: 'nasi', qty: 1, notes: 'tidak pedas'),
            ],
          ),
        ),
      );
      expect(order.items, hasLength(2));
      expect(order.items.map((OrderItemModel i) => i.id).toSet(), hasLength(2));
      expect(order.items[0].id, 'order-1_0');
      expect(order.items[1].notes, 'tidak pedas');
      for (final OrderItemModel item in order.items) {
        expect(item.orderId, 'order-1');
      }
    });
  });

  group('Pesanan diterima', () {
    test('status PENDING, belum tersinkron, waktu dari parameter now', () {
      final OrderModel order = _accepted(_decide(_request()));
      expect(order.status, OrderStatus.pending);
      expect(order.isSynced, isFalse);
      expect(order.createdAt, _now);
      expect(order.id, 'order-1');
      expect(order.tableNumber, 'MEJA_04');
      expect(order.paymentMethod, PaymentMethod.cash);
      expect(order.items.first.notes, 'pedas');
    });

    test('meja cocok dengan meja perangkat atau tidak diketahui -> diterima', () {
      expect(_decide(_request(), expectedTable: 'MEJA_04'), isA<NewOrderAccept>());
      expect(_decide(_request()), isA<NewOrderAccept>());
    });
  });

  group('Menu habis atau tidak ada ditolak', () {
    test('menu habis -> MENU_UNAVAILABLE dan pesan menyebut nama menu', () {
      final NewOrderReject reject = _rejected(
        _decide(
          _request(lines: const <OrderLineRequest>[OrderLineRequest(menuId: 'soto', qty: 1)]),
          menus: _menus(sotoAvailable: false),
        ),
      );
      expect(reject.reason, P2pAckReason.menuUnavailable);
      expect(reject.message.contains('Soto Ayam'), isTrue);
    });

    test('satu menu habis menolak SELURUH pesanan walau menu lain tersedia', () {
      final NewOrderReject reject = _rejected(
        _decide(
          _request(
            lines: const <OrderLineRequest>[
              OrderLineRequest(menuId: 'nasi', qty: 1),
              OrderLineRequest(menuId: 'teh', qty: 1),
              OrderLineRequest(menuId: 'soto', qty: 1),
            ],
          ),
          menus: _menus(sotoAvailable: false),
        ),
      );
      expect(reject.reason, P2pAckReason.menuUnavailable);
    });

    test('menu tidak ada -> MENU_NOT_FOUND', () {
      final NewOrderReject reject = _rejected(
        _decide(
          _request(lines: const <OrderLineRequest>[OrderLineRequest(menuId: 'hantu', qty: 1)]),
        ),
      );
      expect(reject.reason, P2pAckReason.menuNotFound);
      expect(reject.message.contains('hantu'), isTrue);
    });

    test('tidak ada DAN habis sekaligus -> MENU_NOT_FOUND didahulukan', () {
      final NewOrderReject reject = _rejected(
        _decide(
          _request(
            lines: const <OrderLineRequest>[
              OrderLineRequest(menuId: 'soto', qty: 1),
              OrderLineRequest(menuId: 'hantu', qty: 1),
            ],
          ),
          menus: _menus(sotoAvailable: false),
        ),
      );
      expect(reject.reason, P2pAckReason.menuNotFound);
    });

    test('menu habis disebut sekali walau dipesan di dua baris', () {
      final NewOrderReject reject = _rejected(
        _decide(
          _request(
            lines: const <OrderLineRequest>[
              OrderLineRequest(menuId: 'soto', qty: 1),
              OrderLineRequest(menuId: 'soto', qty: 2),
            ],
          ),
          menus: _menus(sotoAvailable: false),
        ),
      );
      expect('Soto Ayam'.allMatches(reject.message), hasLength(1));
    });
  });

  group('orderId duplikat (idempoten)', () {
    OrderModel existing({String status = OrderStatus.cooking}) => OrderModel(
          id: 'order-1',
          tableNumber: 'MEJA_04',
          totalAmount: 36000,
          paymentMethod: PaymentMethod.cash,
          status: status,
          createdAt: DateTime(2026, 11, 19, 9),
          items: const <OrderItemModel>[],
        );

    test('mengembalikan pesanan yang sudah ada dan TIDAK membuat pesanan baru', () {
      final NewOrderDecision decision = _decide(_request(), existing: existing());
      expect(decision, isA<NewOrderDuplicate>());
      final OrderModel stored = (decision as NewOrderDuplicate).existing;
      expect(stored.status, OrderStatus.cooking); // status SAAT INI
      expect(stored.totalAmount, 36000);
    });

    test('duplikat didahulukan atas semua aturan lain', () {
      // Warung tutup, menu kini habis/tidak ada, meja salah, QRIS tanpa bukti:
      // tetap dijawab sebagai duplikat.
      final NewOrderDecision decision = _decide(
        _request(
          method: PaymentMethod.qris,
          table: 'MEJA_99',
          lines: const <OrderLineRequest>[OrderLineRequest(menuId: 'hantu', qty: 1)],
        ),
        existing: existing(),
        accepting: false,
        expectedTable: 'MEJA_04',
      );
      expect(decision, isA<NewOrderDuplicate>());
    });
  });

  group('Aturan lain', () {
    test('warung tutup menolak pesanan baru (INVALID)', () {
      final NewOrderReject reject = _rejected(_decide(_request(), accepting: false));
      expect(reject.reason, P2pAckReason.invalid);
      expect(reject.message.contains('tutup'), isTrue);
    });

    test('meja pada pesanan berbeda dari meja perangkat ditolak (INVALID)', () {
      final NewOrderReject reject = _rejected(_decide(_request(table: 'MEJA_09'), expectedTable: 'MEJA_04'));
      expect(reject.reason, P2pAckReason.invalid);
    });

    test('QRIS tanpa file bukti ditolak; dengan bukti disimpan path-nya', () {
      final NewOrderRequest qris = _request(method: PaymentMethod.qris, proof: 123);
      expect(_rejected(_decide(qris)).reason, P2pAckReason.invalid);
      expect(_rejected(_decide(qris, proofPath: '')).reason, P2pAckReason.invalid);
      final OrderModel order = _accepted(_decide(qris, proofPath: '/docs/p2p_files/p2p_123'));
      expect(order.paymentMethod, PaymentMethod.qris);
      expect(order.paymentProofPath, '/docs/p2p_files/p2p_123');
    });

    test('tunai tidak menyimpan path bukti walau ada file terlampir', () {
      final OrderModel order = _accepted(_decide(_request(), proofPath: '/docs/p2p_files/p2p_9'));
      expect(order.paymentProofPath, isNull);
    });
  });
}
