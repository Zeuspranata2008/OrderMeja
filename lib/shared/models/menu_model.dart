import 'model_parsing.dart';

/// Satu menu. Dipakai Kasir (SQLite, tabel `menus`) dan Pelanggan (hasil MENU_SYNC).
class MenuModel {
  const MenuModel({
    required this.id,
    required this.name,
    required this.category,
    required this.price,
    this.imagePath,
    this.isAvailable = true,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String category;

  /// Harga dalam Rupiah (bilangan bulat).
  final int price;

  /// Path foto lokal (hanya Kasir; tidak disinkronkan di v1).
  final String? imagePath;
  final bool isAvailable;

  /// ISO 8601; diisi saat disimpan oleh Kasir.
  final String? updatedAt;

  /// Dari baris sqflite (kolom: id, name, category, price, image_path,
  /// is_available, updated_at).
  factory MenuModel.fromMap(Map<String, Object?> map) {
    return MenuModel(
      id: readString(map, 'id'),
      name: readString(map, 'name'),
      category: readStringAllowEmpty(map, 'category'),
      price: readNonNegativeInt(map, 'price'),
      imagePath: readOptionalString(map, 'image_path'),
      isAvailable: readBool(map, 'is_available'),
      updatedAt: readOptionalString(map, 'updated_at'),
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'category': category,
      'price': price,
      'image_path': imagePath,
      'is_available': isAvailable ? 1 : 0,
      'updated_at': updatedAt,
    };
  }

  /// Dari elemen `menus` pada MENU_SYNC: {id, name, category, price, isAvailable}.
  factory MenuModel.fromJson(Map<String, Object?> json) {
    return MenuModel(
      id: readString(json, 'id'),
      name: readString(json, 'name'),
      category: readStringAllowEmpty(json, 'category'),
      price: readNonNegativeInt(json, 'price'),
      isAvailable: readBool(json, 'isAvailable'),
    );
  }

  /// Bentuk P2P. Foto dan updatedAt sengaja tidak disertakan.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'category': category,
      'price': price,
      'isAvailable': isAvailable,
    };
  }

  MenuModel copyWith({
    String? name,
    String? category,
    int? price,
    String? imagePath,
    bool? isAvailable,
    String? updatedAt,
  }) {
    return MenuModel(
      id: id,
      name: name ?? this.name,
      category: category ?? this.category,
      price: price ?? this.price,
      imagePath: imagePath ?? this.imagePath,
      isAvailable: isAvailable ?? this.isAvailable,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MenuModel &&
        other.id == id &&
        other.name == name &&
        other.category == category &&
        other.price == price &&
        other.imagePath == imagePath &&
        other.isAvailable == isAvailable &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode =>
      Object.hash(id, name, category, price, imagePath, isAvailable, updatedAt);

  @override
  String toString() => 'MenuModel($id, $name, Rp$price)';
}
