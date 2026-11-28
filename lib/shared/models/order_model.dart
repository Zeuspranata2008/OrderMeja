import 'model_parsing.dart';
import 'order_item_model.dart';

/// Status pesanan. Alur satu arah: PENDING -> COOKING -> READY -> COMPLETED.
class OrderStatus {
  OrderStatus._();

  static const String pending = 'PENDING';
  static const String cooking = 'COOKING';
  static const String ready = 'READY';
  static const String completed = 'COMPLETED';

  /// Urutan alur yang sah.
  static const List<String> flow = <String>[pending, cooking, ready, completed];

  static bool isValid(String value) => flow.contains(value);

  /// Status berikutnya, atau null bila [status] sudah akhir / tidak dikenal.
  static String? next(String status) {
    final int index = flow.indexOf(status);
    if (index < 0 || index == flow.length - 1) {
      return null;
    }
    return flow[index + 1];
  }

  /// Hanya langkah maju satu tingkat yang diperbolehkan (tanpa loncat/mundur).
  static bool canTransition(String from, String to) => next(from) == to;

  /// Hitung untuk Omzet Hari Ini: PENDING tidak dihitung.
  static bool countsTowardRevenue(String status) =>
      status == cooking || status == ready || status == completed;

  static String label(String status) {
    switch (status) {
      case pending:
        return 'Menunggu';
      case cooking:
        return 'Sedang dimasak';
      case ready:
        return 'Siap diambil';
      case completed:
        return 'Selesai';
      default:
        return status;
    }
  }
}

/// Metode pembayaran.
class PaymentMethod {
  PaymentMethod._();

  static const String cash = 'CASH';
  static const String qris = 'QRIS';

  static bool isValid(String value) => value == cash || value == qris;
}

String _readStatus(Map<String, Object?> map, String key) {
  final String value = readString(map, key);
  if (!OrderStatus.isValid(value)) {
    throw FormatException('Field "$key" berisi status tidak dikenal: $value.');
  }
  return value;
}

String _readPaymentMethod(Map<String, Object?> map, String key) {
  final String value = readString(map, key);
  if (!PaymentMethod.isValid(value)) {
    throw FormatException(
      'Field "$key" berisi metode pembayaran tidak dikenal: $value.',
    );
  }
  return value;
}

/// Satu pesanan (tabel `orders`). [items] bukan kolom `orders`; disimpan di
/// tabel `order_items`, sehingga tidak ikut [toMap].
class OrderModel {
  const OrderModel({
    required this.id,
    required this.tableNumber,
    required this.totalAmount,
    required this.paymentMethod,
    required this.status,
    required this.createdAt,
    this.paymentProofPath,
    this.isSynced = false,
    this.items = const <OrderItemModel>[],
  });

  final String id;
  final String tableNumber;
  final int totalAmount;
  final String paymentMethod;
  final String? paymentProofPath;
  final String status;
  final DateTime createdAt;
  final bool isSynced;
  final List<OrderItemModel> items;

  /// Dari baris sqflite (kolom: id, table_number, total_amount, payment_method,
  /// payment_proof_path, status, created_at, is_synced). [items] diisi terpisah.
  factory OrderModel.fromMap(
    Map<String, Object?> map, {
    List<OrderItemModel> items = const <OrderItemModel>[],
  }) {
    return OrderModel(
      id: readString(map, 'id'),
      tableNumber: readString(map, 'table_number'),
      totalAmount: readNonNegativeInt(map, 'total_amount'),
      paymentMethod: _readPaymentMethod(map, 'payment_method'),
      paymentProofPath: readOptionalString(map, 'payment_proof_path'),
      status: _readStatus(map, 'status'),
      createdAt: readDateTime(map, 'created_at'),
      isSynced: readBool(map, 'is_synced'),
      items: items,
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'table_number': tableNumber,
      'total_amount': totalAmount,
      'payment_method': paymentMethod,
      'payment_proof_path': paymentProofPath,
      'status': status,
      'created_at': createdAt.toIso8601String(),
      'is_synced': isSynced ? 1 : 0,
    };
  }

  /// Bentuk JSON lengkap termasuk item (mis. untuk sesi Pelanggan).
  factory OrderModel.fromJson(Map<String, Object?> json) {
    final List<OrderItemModel> items = readMapList(json, 'items')
        .map(OrderItemModel.fromJson)
        .toList(growable: false);
    return OrderModel(
      id: readString(json, 'id'),
      tableNumber: readString(json, 'tableNumber'),
      totalAmount: readNonNegativeInt(json, 'totalAmount'),
      paymentMethod: _readPaymentMethod(json, 'paymentMethod'),
      paymentProofPath: readOptionalString(json, 'paymentProofPath'),
      status: _readStatus(json, 'status'),
      createdAt: readDateTime(json, 'createdAt'),
      isSynced: readBool(json, 'isSynced'),
      items: items,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'tableNumber': tableNumber,
      'totalAmount': totalAmount,
      'paymentMethod': paymentMethod,
      'paymentProofPath': paymentProofPath,
      'status': status,
      'createdAt': createdAt.toIso8601String(),
      'isSynced': isSynced,
      'items': items.map((OrderItemModel item) => item.toJson()).toList(),
    };
  }

  OrderModel copyWith({
    int? totalAmount,
    String? paymentProofPath,
    String? status,
    bool? isSynced,
    List<OrderItemModel>? items,
  }) {
    return OrderModel(
      id: id,
      tableNumber: tableNumber,
      totalAmount: totalAmount ?? this.totalAmount,
      paymentMethod: paymentMethod,
      paymentProofPath: paymentProofPath ?? this.paymentProofPath,
      status: status ?? this.status,
      createdAt: createdAt,
      isSynced: isSynced ?? this.isSynced,
      items: items ?? this.items,
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is! OrderModel ||
        other.id != id ||
        other.tableNumber != tableNumber ||
        other.totalAmount != totalAmount ||
        other.paymentMethod != paymentMethod ||
        other.paymentProofPath != paymentProofPath ||
        other.status != status ||
        other.createdAt != createdAt ||
        other.isSynced != isSynced ||
        other.items.length != items.length) {
      return false;
    }
    for (int i = 0; i < items.length; i++) {
      if (other.items[i] != items[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        id,
        tableNumber,
        totalAmount,
        paymentMethod,
        paymentProofPath,
        status,
        createdAt,
        isSynced,
        Object.hashAll(items),
      );

  @override
  String toString() => 'OrderModel($id, meja $tableNumber, $status)';
}

final RegExp _orderIdPattern = RegExp(r'^[A-Za-z0-9-]{1,64}$');

/// Isi pesan NEW_ORDER (Client -> Host).
///
/// Sengaja tanpa harga/total: Host menghitung ulang dari SQLite.
class NewOrderRequest {
  const NewOrderRequest({
    required this.orderId,
    required this.tableNumber,
    required this.paymentMethod,
    required this.items,
    this.proofFilePayloadId,
  });

  /// uuid v4 dari Client (idempotensi di Host).
  final String orderId;
  final String tableNumber;
  final String paymentMethod;
  final List<OrderLineRequest> items;

  /// ID payload FILE bukti bayar (QRIS); dikirim sebelum NEW_ORDER.
  final int? proofFilePayloadId;

  /// Validasi ketat untuk data tidak tepercaya. Melempar [FormatException].
  factory NewOrderRequest.fromJson(Map<String, Object?> json) {
    final String orderId = readString(json, 'orderId');
    if (!_orderIdPattern.hasMatch(orderId)) {
      throw const FormatException('Field "orderId" memiliki format tidak valid.');
    }
    final List<OrderLineRequest> items = readMapList(json, 'items')
        .map(OrderLineRequest.fromJson)
        .toList(growable: false);
    if (items.isEmpty) {
      throw const FormatException('Pesanan harus berisi minimal satu item.');
    }
    return NewOrderRequest(
      orderId: orderId,
      tableNumber: readString(json, 'tableNumber'),
      paymentMethod: _readPaymentMethod(json, 'paymentMethod'),
      items: items,
      proofFilePayloadId: readOptionalInt(json, 'proofFilePayloadId'),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'orderId': orderId,
      'tableNumber': tableNumber,
      'paymentMethod': paymentMethod,
      'items': items.map((OrderLineRequest line) => line.toJson()).toList(),
      if (proofFilePayloadId != null) 'proofFilePayloadId': proofFilePayloadId,
    };
  }
}

/// Isi pesan ORDER_ACK (Host -> Client).
class OrderAck {
  const OrderAck({
    required this.orderId,
    required this.accepted,
    required this.status,
    required this.totalAmount,
    this.reason,
  });

  /// Penerimaan: [status] dan [totalAmount] berasal dari SQLite.
  const OrderAck.accepted({
    required this.orderId,
    required this.status,
    required this.totalAmount,
  })  : accepted = true,
        reason = null;

  /// Penolakan. Asumsi: status 'PENDING' dan total 0 hanya pengisi field wajib;
  /// Client harus memakai [accepted] dan [reason], bukan kedua field itu.
  const OrderAck.rejected({required this.orderId, required String this.reason})
      : accepted = false,
        status = OrderStatus.pending,
        totalAmount = 0;

  final String orderId;
  final bool accepted;

  /// Salah satu `P2pAckReason` bila ditolak.
  final String? reason;
  final String status;
  final int totalAmount;

  factory OrderAck.fromJson(Map<String, Object?> json) {
    return OrderAck(
      orderId: readString(json, 'orderId'),
      accepted: readBool(json, 'accepted'),
      reason: readOptionalString(json, 'reason'),
      status: _readStatus(json, 'status'),
      totalAmount: readNonNegativeInt(json, 'totalAmount'),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'orderId': orderId,
      'accepted': accepted,
      if (reason != null) 'reason': reason,
      'status': status,
      'totalAmount': totalAmount,
    };
  }
}
