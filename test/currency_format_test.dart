import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/shared/constants/currency_format.dart';

void main() {
  group('formatRupiah', () {
    test('memakai pemisah ribuan titik tanpa desimal', () {
      expect(formatRupiah(0), 'Rp 0');
      expect(formatRupiah(500), 'Rp 500');
      expect(formatRupiah(18000), 'Rp 18.000');
      expect(formatRupiah(1250000), 'Rp 1.250.000');
      expect(formatRupiah(1000000000), 'Rp 1.000.000.000');
    });

    test('bilangan negatif tetap terbaca', () {
      expect(formatRupiah(-5000).contains('5.000'), isTrue);
    });
  });
}
