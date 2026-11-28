import 'dart:collection';

import '../../shared/models/menu_model.dart';
import '../../shared/models/order_item_model.dart';

/// Satu baris keranjang.
class CartLine {
  const CartLine({
    required this.menu,
    required this.qty,
    this.notes = '',
    this.missing = false,
  });

  final MenuModel menu;
  final int qty;
  final String notes;

  /// True bila menu sudah tidak ada di daftar terbaru dari Kasir.
  final bool missing;

  int get subtotal => menu.price * qty;

  /// Tidak bisa dipesan: menu hilang dari daftar atau sedang habis.
  bool get isBlocked => missing || !menu.isAvailable;

  CartLine copyWith({
    MenuModel? menu,
    int? qty,
    String? notes,
    bool? missing,
  }) {
    return CartLine(
      menu: menu ?? this.menu,
      qty: qty ?? this.qty,
      notes: notes ?? this.notes,
      missing: missing ?? this.missing,
    );
  }
}

/// Keranjang belanja Pelanggan (Dart murni). Urutan baris = urutan pertama
/// kali ditambahkan.
class Cart {
  /// Batas jumlah per menu.
  static const int maxQtyPerItem = 99;

  /// Batas panjang catatan per item.
  static const int maxNotesLength = 100;

  final LinkedHashMap<String, CartLine> _lines =
      LinkedHashMap<String, CartLine>();

  List<CartLine> get lines => List<CartLine>.unmodifiable(_lines.values);

  bool get isEmpty => _lines.isEmpty;

  /// Jumlah seluruh porsi (jumlah qty semua baris).
  int get totalItems =>
      _lines.values.fold<int>(0, (int sum, CartLine line) => sum + line.qty);

  /// Total harga dengan harga menu terkini.
  int get totalAmount => _lines.values
      .fold<int>(0, (int sum, CartLine line) => sum + line.subtotal);

  int qtyOf(String menuId) => _lines[menuId]?.qty ?? 0;

  String notesOf(String menuId) => _lines[menuId]?.notes ?? '';

  /// Menambah satu porsi. Mengembalikan false bila menu habis atau jumlah
  /// sudah mencapai [maxQtyPerItem].
  bool add(MenuModel menu) {
    if (!menu.isAvailable) {
      return false;
    }
    final CartLine? existing = _lines[menu.id];
    if (existing == null) {
      _lines[menu.id] = CartLine(menu: menu, qty: 1);
      return true;
    }
    if (existing.isBlocked || existing.qty >= maxQtyPerItem) {
      return false;
    }
    _lines[menu.id] = existing.copyWith(menu: menu, qty: existing.qty + 1);
    return true;
  }

  /// Mengurangi satu porsi; baris (beserta catatannya) dihapus saat qty 0.
  void remove(String menuId) {
    final CartLine? existing = _lines[menuId];
    if (existing == null) {
      return;
    }
    if (existing.qty <= 1) {
      _lines.remove(menuId);
    } else {
      _lines[menuId] = existing.copyWith(qty: existing.qty - 1);
    }
  }

  /// Menghapus seluruh baris menu tersebut.
  void removeLine(String menuId) {
    _lines.remove(menuId);
  }

  /// Mengatur catatan baris yang sudah ada (dipangkas dan dibatasi
  /// [maxNotesLength]). Tidak berbuat apa pun bila menu belum ada di keranjang.
  void setNotes(String menuId, String notes) {
    final CartLine? existing = _lines[menuId];
    if (existing == null) {
      return;
    }
    String cleaned = notes.trim();
    if (cleaned.length > maxNotesLength) {
      cleaned = cleaned.substring(0, maxNotesLength).trimRight();
    }
    _lines[menuId] = existing.copyWith(notes: cleaned);
  }

  void clear() => _lines.clear();

  /// Menyelaraskan keranjang dengan daftar menu terbaru dari Kasir: harga dan
  /// ketersediaan diperbarui; menu yang hilang ditandai [CartLine.missing].
  void syncWith(List<MenuModel> menus) {
    final Map<String, MenuModel> byId = <String, MenuModel>{
      for (final MenuModel menu in menus) menu.id: menu,
    };
    for (final String id in _lines.keys.toList()) {
      final CartLine line = _lines[id]!;
      final MenuModel? latest = byId[id];
      _lines[id] = latest == null
          ? line.copyWith(missing: true)
          : line.copyWith(menu: latest, missing: false);
    }
  }

  List<CartLine> get blockedLines =>
      _lines.values.where((CartLine line) => line.isBlocked).toList();

  bool get hasBlockedLines => _lines.values.any((CartLine l) => l.isBlocked);

  /// Baris untuk NEW_ORDER (tanpa harga; Kasir menghitung ulang).
  List<OrderLineRequest> toRequestLines() {
    return <OrderLineRequest>[
      for (final CartLine line in _lines.values)
        OrderLineRequest(
          menuId: line.menu.id,
          qty: line.qty,
          notes: line.notes,
        ),
    ];
  }

  /// Sidik jari isi keranjang (menu, jumlah, catatan) untuk mendeteksi
  /// perubahan antar percobaan kirim.
  String get signature => _lines.values
      .map((CartLine l) => '${l.menu.id}:${l.qty}:${l.notes}')
      .join('|');
}
