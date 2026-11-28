import '../../shared/constants/p2p_protocol.dart';
import 'kasir_data_types.dart';

/// Membuat daftar meja beserta payload QR-nya.
///
/// Payload QR: `ORDERMEJA|<warung_id>|MEJA_01` (nomor di payload memakai garis
/// bawah). Label tampilan memakai spasi: `MEJA 01`.
class TableGenerator {
  TableGenerator._();

  static const int minTables = 1;
  static const int maxTables = 20;

  /// Nomor meja untuk payload, mis. 1 -> 'MEJA_01'.
  static String tableNumber(int index) =>
      'MEJA_${index.toString().padLeft(2, '0')}';

  /// Label tampilan dari nomor meja, mis. 'MEJA_01' -> 'MEJA 01'.
  static String labelOf(String tableNumber) => tableNumber.replaceAll('_', ' ');

  /// True bila [count] berada pada rentang 1 sampai 20.
  static bool isValidCount(int count) => count >= minTables && count <= maxTables;

  /// Membuat meja 1..[count]. Melempar [ArgumentError] bila [count] di luar
  /// 1 sampai 20 atau [warungId] tidak bisa dipakai pada payload QR.
  static List<KasirTable> generate({
    required String warungId,
    required int count,
  }) {
    if (!isValidCount(count)) {
      throw ArgumentError.value(
        count,
        'count',
        'Jumlah meja harus $minTables sampai $maxTables.',
      );
    }
    return <KasirTable>[
      for (int i = 1; i <= count; i++)
        KasirTable(
          id: '${warungId}_${tableNumber(i)}',
          warungId: warungId,
          tableNumber: tableNumber(i),
          qrPayload: TableQrPayload(
            warungId: warungId,
            tableNumber: tableNumber(i),
          ).encode(),
        ),
    ];
  }
}
