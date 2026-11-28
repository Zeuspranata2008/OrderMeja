import 'model_parsing.dart';

/// Satu baris pesanan yang tersimpan (tabel `order_items`).
class OrderItemModel {
  const OrderItemModel({
    required this.id,
    required this.orderId,
    required this.menuId,
    required this.menuName,
    required this.qty,
    required this.price,
    this.notes = '',
  });

  final String id;
  final String orderId;
  final String menuId;
  final String menuName;
  final int qty;

  /// Harga satuan saat pesanan dibuat.
  final int price;
  final String notes;

  int get subtotal => qty * price;

  /// Dari baris sqflite (kolom: id, order_id, menu_id, menu_name, qty, price, notes).
  factory OrderItemModel.fromMap(Map<String, Object?> map) {
    return OrderItemModel(
      id: readString(map, 'id'),
      orderId: readString(map, 'order_id'),
      menuId: readString(map, 'menu_id'),
      menuName: readString(map, 'menu_name'),
      qty: _readQty(map, 'qty'),
      price: readNonNegativeInt(map, 'price'),
      notes: readOptionalString(map, 'notes') ?? '',
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'order_id': orderId,
      'menu_id': menuId,
      'menu_name': menuName,
      'qty': qty,
      'price': price,
      'notes': notes,
    };
  }

  /// Bentuk JSON lengkap (dipakai mis. untuk `active_items_json` di sesi Pelanggan).
  factory OrderItemModel.fromJson(Map<String, Object?> json) {
    return OrderItemModel(
      id: readString(json, 'id'),
      orderId: readString(json, 'orderId'),
      menuId: readString(json, 'menuId'),
      menuName: readString(json, 'menuName'),
      qty: _readQty(json, 'qty'),
      price: readNonNegativeInt(json, 'price'),
      notes: readOptionalString(json, 'notes') ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'orderId': orderId,
      'menuId': menuId,
      'menuName': menuName,
      'qty': qty,
      'price': price,
      'notes': notes,
    };
  }

  @override
  bool operator ==(Object other) {
    return other is OrderItemModel &&
        other.id == id &&
        other.orderId == orderId &&
        other.menuId == menuId &&
        other.menuName == menuName &&
        other.qty == qty &&
        other.price == price &&
        other.notes == notes;
  }

  @override
  int get hashCode =>
      Object.hash(id, orderId, menuId, menuName, qty, price, notes);

  @override
  String toString() => 'OrderItemModel($menuName x$qty)';
}

/// Satu baris permintaan pada NEW_ORDER: {menuId, qty, notes}.
///
/// Client tidak mengirim harga atau nama menu; Host mengambilnya dari SQLite.
class OrderLineRequest {
  const OrderLineRequest({
    required this.menuId,
    required this.qty,
    this.notes = '',
  });

  final String menuId;
  final int qty;
  final String notes;

  factory OrderLineRequest.fromJson(Map<String, Object?> json) {
    return OrderLineRequest(
      menuId: readString(json, 'menuId'),
      qty: _readQty(json, 'qty'),
      notes: readOptionalString(json, 'notes') ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'menuId': menuId,
      'qty': qty,
      'notes': notes,
    };
  }

  @override
  bool operator ==(Object other) {
    return other is OrderLineRequest &&
        other.menuId == menuId &&
        other.qty == qty &&
        other.notes == notes;
  }

  @override
  int get hashCode => Object.hash(menuId, qty, notes);
}

int _readQty(Map<String, Object?> map, String key) {
  final int qty = readInt(map, key);
  if (qty < 1) {
    throw FormatException('Field "$key" harus bernilai minimal 1.');
  }
  return qty;
}
