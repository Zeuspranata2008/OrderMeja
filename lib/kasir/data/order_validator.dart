import '../../shared/constants/p2p_protocol.dart';
import '../../shared/models/menu_model.dart';
import '../../shared/models/order_item_model.dart';
import '../../shared/models/order_model.dart';

/// Keputusan Host atas satu NEW_ORDER.
sealed class NewOrderDecision {
  const NewOrderDecision();
}

/// Pesanan valid dan siap disimpan (harga dan total berasal dari SQLite).
final class NewOrderAccept extends NewOrderDecision {
  const NewOrderAccept(this.order);

  final OrderModel order;
}

/// orderId sudah ada: jangan simpan lagi, cukup balas ORDER_ACK dengan status
/// saat ini (idempoten).
final class NewOrderDuplicate extends NewOrderDecision {
  const NewOrderDuplicate(this.existing);

  final OrderModel existing;
}

/// Pesanan ditolak. [reason] adalah salah satu konstanta `P2pAckReason`;
/// [message] pesan Bahasa Indonesia untuk log/Kasir.
final class NewOrderReject extends NewOrderDecision {
  const NewOrderReject(this.reason, this.message);

  final String reason;
  final String message;
}

/// Fungsi murni: memutuskan nasib NEW_ORDER tanpa menyentuh database, jaringan,
/// atau jam sistem, sehingga mudah diuji.
///
/// Urutan pemeriksaan:
/// 1. [existingOrder] ada -> [NewOrderDuplicate] (mendahului semua aturan lain,
///    termasuk warung tutup atau menu yang kini habis).
/// 2. [acceptingOrders] false -> INVALID.
/// 3. [expectedTableNumber] diketahui dan berbeda dari isi pesanan -> INVALID.
/// 4. QRIS tanpa [proofFilePath] -> INVALID.
/// 5. Ada menu yang tidak ada di [menusById] -> MENU_NOT_FOUND.
/// 6. Ada menu dengan isAvailable == false -> MENU_UNAVAILABLE.
/// 7. Selain itu -> [NewOrderAccept] dengan total yang DIHITUNG ULANG dari
///    harga di [menusById] (Client tidak pernah menjadi sumber harga).
///
/// [menusById] harus berisi menu terkini dari SQLite. [proofFilePath] hanya
/// disimpan untuk pembayaran QRIS.
NewOrderDecision decideNewOrder({
  required NewOrderRequest request,
  required OrderModel? existingOrder,
  required Map<String, MenuModel> menusById,
  required DateTime now,
  bool acceptingOrders = true,
  String? expectedTableNumber,
  String? proofFilePath,
}) {
  if (existingOrder != null) {
    return NewOrderDuplicate(existingOrder);
  }
  if (!acceptingOrders) {
    return const NewOrderReject(
      P2pAckReason.invalid,
      'Warung sedang tutup dan tidak menerima pesanan baru.',
    );
  }
  if (expectedTableNumber != null &&
      request.tableNumber != expectedTableNumber) {
    return NewOrderReject(
      P2pAckReason.invalid,
      'Nomor meja pesanan (${request.tableNumber}) tidak sama dengan meja '
      'perangkat ($expectedTableNumber).',
    );
  }
  final bool isQris = request.paymentMethod == PaymentMethod.qris;
  if (isQris && (proofFilePath == null || proofFilePath.isEmpty)) {
    return const NewOrderReject(
      P2pAckReason.invalid,
      'Pembayaran QRIS wajib menyertakan foto bukti pembayaran.',
    );
  }

  final List<String> missing = <String>[];
  final List<String> unavailable = <String>[];
  for (final OrderLineRequest line in request.items) {
    final MenuModel? menu = menusById[line.menuId];
    if (menu == null) {
      if (!missing.contains(line.menuId)) {
        missing.add(line.menuId);
      }
    } else if (!menu.isAvailable && !unavailable.contains(menu.name)) {
      unavailable.add(menu.name);
    }
  }
  if (missing.isNotEmpty) {
    return NewOrderReject(
      P2pAckReason.menuNotFound,
      'Menu tidak ditemukan: ${missing.join(', ')}.',
    );
  }
  if (unavailable.isNotEmpty) {
    return NewOrderReject(
      P2pAckReason.menuUnavailable,
      'Menu sedang habis: ${unavailable.join(', ')}.',
    );
  }

  final List<OrderItemModel> items = <OrderItemModel>[];
  int total = 0;
  for (int i = 0; i < request.items.length; i++) {
    final OrderLineRequest line = request.items[i];
    final MenuModel menu = menusById[line.menuId]!;
    items.add(
      OrderItemModel(
        id: '${request.orderId}_$i',
        orderId: request.orderId,
        menuId: menu.id,
        menuName: menu.name,
        qty: line.qty,
        price: menu.price,
        notes: line.notes,
      ),
    );
    total += line.qty * menu.price;
  }

  return NewOrderAccept(
    OrderModel(
      id: request.orderId,
      tableNumber: request.tableNumber,
      totalAmount: total,
      paymentMethod: request.paymentMethod,
      paymentProofPath: isQris ? proofFilePath : null,
      status: OrderStatus.pending,
      createdAt: now,
      isSynced: false,
      items: items,
    ),
  );
}
