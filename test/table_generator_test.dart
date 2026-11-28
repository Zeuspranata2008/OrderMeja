import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';
import 'package:ordermeja/kasir/data/table_generator.dart';
import 'package:ordermeja/shared/constants/p2p_protocol.dart';

void main() {
  group('TableGenerator', () {
    test('nomor meja di payload memakai garis bawah dan 2 digit', () {
      expect(TableGenerator.tableNumber(1), 'MEJA_01');
      expect(TableGenerator.tableNumber(9), 'MEJA_09');
      expect(TableGenerator.tableNumber(10), 'MEJA_10');
      expect(TableGenerator.tableNumber(20), 'MEJA_20');
    });

    test('label tampilan memakai spasi: MEJA 01', () {
      expect(TableGenerator.labelOf('MEJA_01'), 'MEJA 01');
      expect(TableGenerator.labelOf(TableGenerator.tableNumber(20)), 'MEJA 20');
    });

    test('payload persis ORDERMEJA|<warung_id>|MEJA_01', () {
      final List<KasirTable> tables = TableGenerator.generate(warungId: 'WARUNG_01', count: 3);
      expect(tables.map((KasirTable t) => t.qrPayload).toList(), equals(<String>[
        'ORDERMEJA|WARUNG_01|MEJA_01',
        'ORDERMEJA|WARUNG_01|MEJA_02',
        'ORDERMEJA|WARUNG_01|MEJA_03',
      ]));
    });

    test('semua payload lolos parser ketat Client dan membawa warung serta meja yang benar', () {
      final List<KasirTable> tables = TableGenerator.generate(warungId: 'KAFE-7', count: 20);
      expect(tables, hasLength(20));
      for (final KasirTable table in tables) {
        final TableQrPayload? parsed = TableQrPayload.parse(table.qrPayload);
        expect(parsed, isNotNull, reason: table.qrPayload);
        expect(parsed!.warungId, 'KAFE-7');
        expect(parsed.tableNumber, table.tableNumber);
        expect(table.warungId, 'KAFE-7');
      }
    });

    test('id meja unik dan deterministik (aman untuk simpan ulang)', () {
      final List<KasirTable> a = TableGenerator.generate(warungId: 'W', count: 20);
      final List<KasirTable> b = TableGenerator.generate(warungId: 'W', count: 20);
      expect(a.map((KasirTable t) => t.id).toSet(), hasLength(20));
      expect(a, equals(b));
      expect(a.first.id, 'W_MEJA_01');
    });

    test('jumlah 1 sampai 20 diterima; di luar itu ditolak', () {
      for (final int ok in <int>[1, 2, 19, 20]) {
        expect(TableGenerator.isValidCount(ok), isTrue, reason: '$ok');
        expect(TableGenerator.generate(warungId: 'W', count: ok), hasLength(ok));
      }
      for (final int bad in <int>[0, -1, 21, 100]) {
        expect(TableGenerator.isValidCount(bad), isFalse, reason: '$bad');
        expect(() => TableGenerator.generate(warungId: 'W', count: bad), throwsArgumentError, reason: '$bad');
      }
    });

    test('ID warung yang tidak bisa dipakai di QR ditolak (mencegah QR rusak)', () {
      expect(() => TableGenerator.generate(warungId: 'A|B', count: 1), throwsArgumentError);
      expect(() => TableGenerator.generate(warungId: '', count: 1), throwsArgumentError);
    });
  });
}
