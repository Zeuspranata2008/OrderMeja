import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/qr_pdf_builder.dart';

import 'support/capture_error.dart';

List<QrSheetItem> _items(int count, {String warung = 'WARUNG_01'}) => <QrSheetItem>[
      for (int i = 1; i <= count; i++)
        QrSheetItem(
          label: 'MEJA ${i.toString().padLeft(2, '0')}',
          payload: 'ORDERMEJA|$warung|MEJA_${i.toString().padLeft(2, '0')}',
        ),
    ];

int _pages(Uint8List bytes) =>
    RegExp(r'/Type\s*/Page(?![s])').allMatches(latin1.decode(bytes)).length;

void main() {
  group('Tata letak', () {
    test('2 kolom x 3 baris = 6 QR per halaman', () {
      expect(QrPdfLayout.columns, 2);
      expect(QrPdfLayout.rowsPerPage, 3);
      expect(QrPdfLayout.perPage, 6);
    });

    test('jumlah halaman = pembulatan ke atas', () {
      expect(QrPdfLayout.pageCount(0), 0);
      expect(QrPdfLayout.pageCount(1), 1);
      expect(QrPdfLayout.pageCount(6), 1);
      expect(QrPdfLayout.pageCount(7), 2);
      expect(QrPdfLayout.pageCount(20), 4);
    });

    test('isi sel muat di dalam sel dengan sisa aman (widget yang tak muat dibuang diam-diam oleh pdf)', () {
      const double inner = QrPdfLayout.cellHeight - 2 * QrPdfLayout.cellPadding;
      expect(QrPdfLayout.estimatedContentHeight, lessThanOrEqualTo(inner - 10));
    });

    test('3 baris sel masih muat di tinggi A4 setelah margin', () {
      const double a4Height = 841.89;
      expect(QrPdfLayout.rowsPerPage * QrPdfLayout.cellHeight, lessThan(a4Height - 2 * QrPdfLayout.pageMargin));
    });
  });

  group('buildQrSheetPdf', () {
    test('menghasilkan PDF valid', () async {
      final Uint8List bytes = await buildQrSheetPdf(warungName: 'Warung Bu Siti', items: _items(3));
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(String.fromCharCodes(bytes.skip(bytes.length - 6)).contains('%%EOF'), isTrue);
    });

    test('jumlah halaman sesuai jumlah meja', () async {
      for (final int count in <int>[1, 5, 6, 7, 12, 13, 20]) {
        final Uint8List bytes = await buildQrSheetPdf(warungName: 'W', items: _items(count));
        expect(_pages(bytes), QrPdfLayout.pageCount(count), reason: '$count meja');
      }
    });

    test('daftar kosong ditolak', () async {
      final Object error = await captureError(
        () => buildQrSheetPdf(warungName: 'W', items: const <QrSheetItem>[]),
      );
      expect(error, isA<ArgumentError>());
    });

    test('payload yang tidak lolos parser Client ditolak (tidak mencetak QR yang tak bisa dipindai)', () async {
      for (final String bad in <String>['', 'MEJA_01', 'ORDERMEJA|WARUNG_01', 'ORDERMEJA|WARUNG_01|MEJA_01|x', 'LAIN|W|M']) {
        final Object error = await captureError(
          () => buildQrSheetPdf(
            warungName: 'W',
            items: <QrSheetItem>[QrSheetItem(label: 'MEJA 01', payload: bad)],
          ),
        );
        expect(error, isA<ArgumentError>(), reason: 'payload "$bad"');
      }
    });

    test('nama warung berkarakter non-Latin tidak membuat gagal', () async {
      final Uint8List bytes = await buildQrSheetPdf(warungName: 'Warung \u{1F35C} \u4E2D\u6587 Kopi', items: _items(2));
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });
  });

  group('pdfSafeText', () {
    test('karakter Latin-1 dipertahankan, selain itu menjadi ?', () {
      expect(pdfSafeText('Warung Bu Siti'), 'Warung Bu Siti');
      expect(pdfSafeText('Caf\u00E9 N\u00FAmero'), 'Caf\u00E9 N\u00FAmero');
      expect(pdfSafeText('Mie \u{1F35C}'), 'Mie ?');
      expect(pdfSafeText('\u4E2D\u6587'), '??');
      expect(pdfSafeText('a\tb\nc'), 'a?b?c');
    });
  });
}
