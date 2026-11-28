import '../../shared/constants/p2p_protocol.dart';
import '../../shared/models/order_model.dart';

/// Pesan Bahasa Indonesia untuk penolakan ORDER_ACK. [unavailableNames] adalah
/// menu di keranjang yang diketahui sedang habis (dari MENU_SYNC terbaru).
String ackRejectionMessage(
  String? reason, {
  List<String> unavailableNames = const <String>[],
}) {
  switch (reason) {
    case P2pAckReason.menuUnavailable:
      if (unavailableNames.isNotEmpty) {
        return 'Maaf, menu berikut sedang habis: ${unavailableNames.join(', ')}. '
            'Hapus dari keranjang lalu kirim ulang.';
      }
      return 'Maaf, ada menu di pesanan Anda yang sedang habis. Daftar menu '
          'sudah diperbarui, silakan periksa keranjang Anda.';
    case P2pAckReason.menuNotFound:
      return 'Ada menu di pesanan Anda yang sudah tidak tersedia di warung. '
          'Daftar menu sudah diperbarui, silakan periksa keranjang Anda.';
    case P2pAckReason.proofTimeout:
      return 'Bukti pembayaran belum sampai ke Kasir. Pastikan Anda masih '
          'dekat dengan Kasir, lalu kirim ulang.';
    case P2pAckReason.warungMismatch:
      return 'QR meja ini bukan milik warung yang sedang terhubung.';
    case P2pAckReason.invalid:
      return 'Pesanan tidak dapat diproses Kasir. Warung mungkin sudah tutup; '
          'tanyakan ke Kasir lalu coba lagi.';
    default:
      return 'Pesanan ditolak oleh Kasir. Silakan coba lagi.';
  }
}

/// Urutan langkah pelacakan pesanan.
const List<String> orderSteps = OrderStatus.flow;

/// Judul langkah pelacakan.
String stepTitle(String status) {
  switch (status) {
    case OrderStatus.pending:
      return 'Menunggu Konfirmasi Kasir';
    case OrderStatus.cooking:
      return 'Sedang Dimasak';
    case OrderStatus.ready:
      return 'Siap Diantar';
    case OrderStatus.completed:
      return 'Selesai';
    default:
      return status;
  }
}

/// Keterangan singkat di bawah judul langkah.
String stepDescription(String status, {bool isQris = false}) {
  switch (status) {
    case OrderStatus.pending:
      return isQris
          ? 'Pesanan diterima. Kasir akan memeriksa bukti pembayaran Anda.'
          : 'Pesanan diterima. Silakan bayar di Kasir.';
    case OrderStatus.cooking:
      return 'Pesanan Anda sedang disiapkan di dapur.';
    case OrderStatus.ready:
      return 'Pesanan sudah siap dan segera diantar ke meja Anda.';
    case OrderStatus.completed:
      return 'Terima kasih! Selamat menikmati.';
    default:
      return '';
  }
}

/// 'MEJA_04' -> '04'; selain format itu dikembalikan apa adanya.
String tableDigits(String tableNumber) {
  final RegExpMatch? match = RegExp(r'^MEJA_(\d+)$').firstMatch(tableNumber);
  return match == null ? tableNumber : match.group(1)!;
}

/// 'MEJA_04' -> 'Meja 04'.
String tableTitle(String tableNumber) => 'Meja ${tableDigits(tableNumber)}';

/// 'MEJA_04' -> 'MEJA 04' (untuk badge).
String tableBadge(String tableNumber) => 'MEJA ${tableDigits(tableNumber)}';
