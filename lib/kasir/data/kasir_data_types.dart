import '../../shared/models/model_parsing.dart';
import '../../shared/models/order_model.dart';

/// Kesalahan data Kasir dengan pesan Bahasa Indonesia yang aman ditampilkan.
class KasirException implements Exception {
  const KasirException(this.message, {this.cause});

  final String message;

  /// Exception asli (mis. DatabaseException) untuk diagnostik.
  final Object? cause;

  @override
  String toString() => 'KasirException: $message';
}

/// Pesanan dengan ID tersebut tidak ada.
class OrderNotFoundException extends KasirException {
  OrderNotFoundException(this.orderId)
      : super('Pesanan $orderId tidak ditemukan.');

  final String orderId;
}

/// Pesanan dengan ID tersebut sudah tersimpan (dasar idempotensi di Host).
class DuplicateOrderException extends KasirException {
  DuplicateOrderException(this.orderId)
      : super('Pesanan $orderId sudah tersimpan sebelumnya.');

  final String orderId;
}

/// Perubahan status yang melanggar alur satu arah.
class InvalidStatusTransitionException extends KasirException {
  InvalidStatusTransitionException(this.from, this.to)
      : super(
          'Status tidak boleh berubah dari "${OrderStatus.label(from)}" ke '
          '"${OrderStatus.label(to)}". Alur yang diizinkan: Menunggu, '
          'Sedang dimasak, Siap diambil, Selesai.',
        );

  final String from;
  final String to;
}

/// Satu-satunya baris konfigurasi toko (tabel `kasir_config`).
class KasirConfig {
  const KasirConfig({
    this.id = singletonId,
    required this.warungId,
    required this.warungName,
    required this.pinCode,
    this.qrisImagePath,
  });

  /// Konfigurasi hanya punya satu baris dengan id ini.
  static const int singletonId = 1;

  final int id;
  final String warungId;
  final String warungName;

  /// Format 'salt:hash' (bukan PIN asli).
  final String pinCode;
  final String? qrisImagePath;

  factory KasirConfig.fromMap(Map<String, Object?> map) {
    return KasirConfig(
      id: readInt(map, 'id'),
      warungId: readString(map, 'warung_id'),
      warungName: readString(map, 'warung_name'),
      pinCode: readString(map, 'pin_code'),
      qrisImagePath: readOptionalString(map, 'qris_image_path'),
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'warung_id': warungId,
      'warung_name': warungName,
      'pin_code': pinCode,
      'qris_image_path': qrisImagePath,
    };
  }

  KasirConfig copyWith({
    String? warungName,
    String? pinCode,
    String? qrisImagePath,
    bool clearQrisImagePath = false,
  }) {
    return KasirConfig(
      id: id,
      warungId: warungId,
      warungName: warungName ?? this.warungName,
      pinCode: pinCode ?? this.pinCode,
      qrisImagePath:
          clearQrisImagePath ? null : (qrisImagePath ?? this.qrisImagePath),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is KasirConfig &&
        other.id == id &&
        other.warungId == warungId &&
        other.warungName == warungName &&
        other.pinCode == pinCode &&
        other.qrisImagePath == qrisImagePath;
  }

  @override
  int get hashCode =>
      Object.hash(id, warungId, warungName, pinCode, qrisImagePath);
}

/// Satu meja beserta payload QR-nya (tabel `tables`).
class KasirTable {
  const KasirTable({
    required this.id,
    required this.warungId,
    required this.tableNumber,
    required this.qrPayload,
  });

  final String id;
  final String warungId;
  final String tableNumber;
  final String qrPayload;

  factory KasirTable.fromMap(Map<String, Object?> map) {
    return KasirTable(
      id: readString(map, 'id'),
      warungId: readString(map, 'warung_id'),
      tableNumber: readString(map, 'table_number'),
      qrPayload: readString(map, 'qr_payload'),
    );
  }

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'warung_id': warungId,
      'table_number': tableNumber,
      'qr_payload': qrPayload,
    };
  }

  @override
  bool operator ==(Object other) {
    return other is KasirTable &&
        other.id == id &&
        other.warungId == warungId &&
        other.tableNumber == tableNumber &&
        other.qrPayload == qrPayload;
  }

  @override
  int get hashCode => Object.hash(id, warungId, tableNumber, qrPayload);
}

/// Satu baris menu terlaris.
class TopMenu {
  const TopMenu({
    required this.menuId,
    required this.menuName,
    required this.totalQty,
  });

  final String menuId;
  final String menuName;
  final int totalQty;

  @override
  bool operator ==(Object other) {
    return other is TopMenu &&
        other.menuId == menuId &&
        other.menuName == menuName &&
        other.totalQty == totalQty;
  }

  @override
  int get hashCode => Object.hash(menuId, menuName, totalQty);

  @override
  String toString() => 'TopMenu($menuName x$totalQty)';
}
