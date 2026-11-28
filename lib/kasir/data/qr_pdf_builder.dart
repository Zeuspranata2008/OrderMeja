import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../shared/constants/p2p_protocol.dart';

/// Satu QR meja pada lembar cetak.
class QrSheetItem {
  const QrSheetItem({required this.label, required this.payload});

  /// Label besar, mis. 'MEJA 01'.
  final String label;

  /// Isi QR, mis. 'ORDERMEJA|WARUNG_01|MEJA_01'.
  final String payload;
}

/// Ukuran tata letak lembar QR (satuan poin PDF, A4 portrait).
class QrPdfLayout {
  QrPdfLayout._();

  static const int columns = 2;
  static const int rowsPerPage = 3;
  static const int perPage = columns * rowsPerPage;
  static const double pageMargin = 24;
  static const double cellHeight = 258;
  static const double cellPadding = 10;
  static const double qrSize = 150;
  static const double nameFontSize = 12;
  static const double hintFontSize = 9;
  static const double labelFontSize = 24;
  static const double smallGap = 2;
  static const double gap = 8;

  /// Perkiraan tinggi isi sel (tinggi baris teks ~1,25 x ukuran font). Widget
  /// yang tidak muat di sel DIBUANG diam-diam oleh pdf, jadi isi sel harus
  /// selalu lebih rendah dari [cellHeight] - 2 x [cellPadding].
  static const double estimatedContentHeight =
      (nameFontSize + hintFontSize + labelFontSize) * 1.25 +
          smallGap +
          gap * 2 +
          qrSize;

  /// Jumlah halaman untuk [itemCount] QR.
  static int pageCount(int itemCount) =>
      itemCount <= 0 ? 0 : (itemCount + perPage - 1) ~/ perPage;
}

/// Mengganti karakter di luar Latin-1 dengan '?' karena font bawaan PDF
/// (Helvetica) tidak punya glyph untuk karakter tersebut.
String pdfSafeText(String text) {
  final StringBuffer buffer = StringBuffer();
  for (final int unit in text.runes) {
    final bool printable = unit >= 0x20 && unit != 0x7F && unit <= 0xFF &&
        !(unit >= 0x80 && unit < 0xA0);
    buffer.write(printable ? String.fromCharCode(unit) : '?');
  }
  return buffer.toString();
}

/// Membuat PDF A4 berisi QR meja dalam grid 2 kolom x 3 baris per halaman,
/// tiap sel berbingkai putus-putus sebagai garis gunting.
///
/// QR digambar sebagai vektor (tajam saat dicetak). Setiap payload harus lolos
/// parser QR ketat Client (`TableQrPayload.parse`), kalau tidak [ArgumentError]
/// dilempar agar tidak mencetak QR yang tidak akan bisa dipindai aplikasi.
Future<Uint8List> buildQrSheetPdf({
  required String warungName,
  required List<QrSheetItem> items,
  bool compress = true,
}) async {
  if (items.isEmpty) {
    throw ArgumentError.value(items, 'items', 'Tidak ada QR untuk dicetak.');
  }
  for (final QrSheetItem item in items) {
    if (TableQrPayload.parse(item.payload) == null) {
      throw ArgumentError.value(
        item.payload,
        'items',
        'Payload QR tidak valid untuk aplikasi pelanggan.',
      );
    }
  }

  final String safeName = pdfSafeText(warungName);
  final pw.Document document = pw.Document(
    title: 'QR Meja - $safeName',
    author: 'OrderMeja',
    creator: 'OrderMeja Kasir',
    compress: compress,
  );

  for (int start = 0; start < items.length; start += QrPdfLayout.perPage) {
    final List<QrSheetItem> pageItems = items.sublist(
      start,
      start + QrPdfLayout.perPage > items.length
          ? items.length
          : start + QrPdfLayout.perPage,
    );
    document.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(QrPdfLayout.pageMargin),
        build: (pw.Context context) => pw.Column(
          children: <pw.Widget>[
            for (int row = 0; row < QrPdfLayout.rowsPerPage; row++)
              if (row * QrPdfLayout.columns < pageItems.length)
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: <pw.Widget>[
                    for (int col = 0; col < QrPdfLayout.columns; col++)
                      pw.Expanded(
                        child: row * QrPdfLayout.columns + col < pageItems.length
                            ? _cell(
                                safeName,
                                pageItems[row * QrPdfLayout.columns + col],
                              )
                            : pw.SizedBox(height: QrPdfLayout.cellHeight),
                      ),
                  ],
                ),
          ],
        ),
      ),
    );
  }
  return document.save();
}

pw.Widget _cell(String warungName, QrSheetItem item) {
  return pw.Container(
    height: QrPdfLayout.cellHeight,
    decoration: pw.BoxDecoration(
      border: pw.Border.all(
        color: PdfColors.grey700,
        width: 0.8,
        style: pw.BorderStyle.dashed,
      ),
    ),
    padding: const pw.EdgeInsets.all(QrPdfLayout.cellPadding),
    child: pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.center,
      children: <pw.Widget>[
        pw.Text(
          warungName,
          maxLines: 1,
          style: const pw.TextStyle(
            fontSize: QrPdfLayout.nameFontSize,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
        pw.SizedBox(height: QrPdfLayout.smallGap),
        pw.Text(
          'Pindai untuk memesan',
          style: const pw.TextStyle(
            fontSize: QrPdfLayout.hintFontSize,
            color: PdfColors.grey800,
          ),
        ),
        pw.SizedBox(height: QrPdfLayout.gap),
        pw.BarcodeWidget(
          barcode: pw.Barcode.qrCode(
            errorCorrectLevel: pw.BarcodeQRCorrectionLevel.medium,
          ),
          data: item.payload,
          width: QrPdfLayout.qrSize,
          height: QrPdfLayout.qrSize,
          drawText: false,
        ),
        pw.SizedBox(height: QrPdfLayout.gap),
        pw.Text(
          pdfSafeText(item.label),
          style: const pw.TextStyle(
            fontSize: QrPdfLayout.labelFontSize,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
      ],
    ),
  );
}
