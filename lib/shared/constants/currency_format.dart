import 'package:intl/intl.dart';

final NumberFormat _rupiahFormat = NumberFormat.currency(
  locale: 'id_ID',
  symbol: 'Rp ',
  decimalDigits: 0,
);

/// Format Rupiah Indonesia, mis. 1250000 -> 'Rp 1.250.000'.
String formatRupiah(int amount) => _rupiahFormat.format(amount);
