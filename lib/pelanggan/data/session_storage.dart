import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../shared/models/order_item_model.dart';
import '../../shared/models/order_model.dart';

/// Sesi pesanan aktif yang bertahan setelah aplikasi ditutup.
class ActiveSession {
  const ActiveSession({
    required this.orderId,
    required this.warungId,
    required this.tableNumber,
    required this.status,
    required this.items,
  });

  final String orderId;
  final String warungId;
  final String tableNumber;

  /// Salah satu `OrderStatus`.
  final String status;
  final List<OrderItemModel> items;

  bool get isCompleted => status == OrderStatus.completed;

  /// Total dari harga yang dilihat Pelanggan saat memesan. Angka resmi dari
  /// Kasir ada pada ORDER_ACK.
  int get totalAmount =>
      items.fold<int>(0, (int sum, OrderItemModel item) => sum + item.subtotal);

  ActiveSession copyWith({String? status}) {
    return ActiveSession(
      orderId: orderId,
      warungId: warungId,
      tableNumber: tableNumber,
      status: status ?? this.status,
      items: items,
    );
  }
}

/// Menyimpan sesi di SharedPreferences dengan key:
/// active_order_id, active_warung_id, active_table_number,
/// active_order_status, active_items_json.
///
/// Sesi dihapus saat status COMPLETED. Data yang tidak lengkap atau rusak
/// dianggap tidak ada (dan dibersihkan) agar aplikasi tidak pernah macet.
class SessionStorage {
  const SessionStorage();

  static const String orderIdKey = 'active_order_id';
  static const String warungIdKey = 'active_warung_id';
  static const String tableNumberKey = 'active_table_number';
  static const String statusKey = 'active_order_status';
  static const String itemsJsonKey = 'active_items_json';

  static const List<String> allKeys = <String>[
    orderIdKey,
    warungIdKey,
    tableNumberKey,
    statusKey,
    itemsJsonKey,
  ];

  /// Menyimpan [session]. Sesi berstatus COMPLETED tidak disimpan (dihapus).
  Future<void> save(ActiveSession session) async {
    if (session.isCompleted) {
      await clear();
      return;
    }
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(orderIdKey, session.orderId);
    await prefs.setString(warungIdKey, session.warungId);
    await prefs.setString(tableNumberKey, session.tableNumber);
    await prefs.setString(statusKey, session.status);
    await prefs.setString(
      itemsJsonKey,
      jsonEncode(
        session.items.map((OrderItemModel item) => item.toJson()).toList(),
      ),
    );
  }

  /// Membaca sesi aktif, atau null bila tidak ada, tidak lengkap, atau rusak.
  Future<ActiveSession?> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? orderId = prefs.getString(orderIdKey);
    final String? warungId = prefs.getString(warungIdKey);
    final String? tableNumber = prefs.getString(tableNumberKey);
    final String? status = prefs.getString(statusKey);
    final String? itemsJson = prefs.getString(itemsJsonKey);
    final bool nothingStored = <Object?>[
      orderId,
      warungId,
      tableNumber,
      status,
      itemsJson,
    ].every((Object? value) => value == null);
    if (nothingStored) {
      return null;
    }
    try {
      if (orderId == null ||
          warungId == null ||
          tableNumber == null ||
          status == null ||
          itemsJson == null ||
          orderId.isEmpty ||
          warungId.isEmpty ||
          tableNumber.isEmpty ||
          !OrderStatus.isValid(status)) {
        throw const FormatException('Sesi tidak lengkap.');
      }
      final Object? decoded = jsonDecode(itemsJson);
      if (decoded is! List<Object?>) {
        throw const FormatException('Daftar item rusak.');
      }
      final List<OrderItemModel> items = <OrderItemModel>[];
      for (final Object? element in decoded) {
        if (element is! Map<String, Object?>) {
          throw const FormatException('Item rusak.');
        }
        items.add(OrderItemModel.fromJson(element));
      }
      final ActiveSession session = ActiveSession(
        orderId: orderId,
        warungId: warungId,
        tableNumber: tableNumber,
        status: status,
        items: items,
      );
      if (session.isCompleted) {
        await clear();
        return null;
      }
      return session;
    } on FormatException {
      await clear();
      return null;
    }
  }

  /// Memperbarui status sesi yang ada. COMPLETED menghapus sesi. Tidak berbuat
  /// apa pun bila belum ada sesi atau [status] tidak dikenal.
  Future<void> updateStatus(String status) async {
    if (!OrderStatus.isValid(status)) {
      return;
    }
    if (status == OrderStatus.completed) {
      await clear();
      return;
    }
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey(orderIdKey)) {
      return;
    }
    await prefs.setString(statusKey, status);
  }

  /// Menghapus seluruh sesi.
  Future<void> clear() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    for (final String key in allKeys) {
      await prefs.remove(key);
    }
  }
}
