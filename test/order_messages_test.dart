import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/pelanggan/data/order_messages.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';
import 'package:ordermeja/shared/models/order_model.dart';

void main() {
  group('ackRejectionMessage', () {
    test('menu habis menyebut nama menu yang diketahui', () {
      final String message = ackRejectionMessage(
        P2pAckReason.menuUnavailable,
        unavailableNames: <String>['Soto Ayam', 'Es Teh'],
      );
      expect(message.contains('Soto Ayam'), isTrue);
      expect(message.contains('Es Teh'), isTrue);
      expect(message.contains('habis'), isTrue);
    });

    test('menu habis tanpa nama tetap informatif', () {
      final String message = ackRejectionMessage(P2pAckReason.menuUnavailable);
      expect(message.contains('habis'), isTrue);
      expect(message.contains('keranjang'), isTrue);
    });

    test('setiap alasan menghasilkan pesan Bahasa Indonesia yang berbeda dan tidak kosong', () {
      final Set<String> messages = <String>{
        ackRejectionMessage(P2pAckReason.menuUnavailable),
        ackRejectionMessage(P2pAckReason.menuNotFound),
        ackRejectionMessage(P2pAckReason.proofTimeout),
        ackRejectionMessage(P2pAckReason.warungMismatch),
        ackRejectionMessage(P2pAckReason.invalid),
        ackRejectionMessage(null),
      };
      expect(messages, hasLength(6));
      for (final String m in messages) {
        expect(m.trim(), isNotEmpty);
        expect(m.contains('MENU_'), isFalse, reason: 'kode teknis tidak boleh bocor: $m');
        expect(m.contains('_TIMEOUT'), isFalse, reason: m);
      }
    });

    test('alasan tak dikenal memakai pesan umum', () {
      expect(ackRejectionMessage('ALASAN_BARU').contains('ditolak'), isTrue);
    });
  });

  group('Langkah pelacakan', () {
    test('urutan dan judul sesuai spec', () {
      expect(orderSteps, equals(<String>['PENDING', 'COOKING', 'READY', 'COMPLETED']));
      expect(stepTitle(OrderStatus.pending), 'Menunggu Konfirmasi Kasir');
      expect(stepTitle(OrderStatus.cooking), 'Sedang Dimasak');
      expect(stepTitle(OrderStatus.ready), 'Siap Diantar');
      expect(stepTitle(OrderStatus.completed), 'Selesai');
    });

    test('keterangan PENDING membedakan QRIS dan tunai', () {
      expect(stepDescription(OrderStatus.pending).contains('bayar di Kasir'), isTrue);
      expect(stepDescription(OrderStatus.pending, isQris: true).contains('bukti'), isTrue);
    });
  });

  group('Label meja', () {
    test('MEJA_04 -> 04 / Meja 04 / MEJA 04', () {
      expect(tableDigits('MEJA_04'), '04');
      expect(tableTitle('MEJA_04'), 'Meja 04');
      expect(tableBadge('MEJA_04'), 'MEJA 04');
      expect(tableBadge('MEJA_20'), 'MEJA 20');
    });

    test('format lain dikembalikan apa adanya', () {
      expect(tableDigits('VIP'), 'VIP');
      expect(tableTitle('VIP'), 'Meja VIP');
    });
  });
}
