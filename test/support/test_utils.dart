
import 'package:flutter_test/flutter_test.dart';

/// Tunggu sampai [condition] benar (polling), atau gagalkan tes.
Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
  String reason = 'kondisi tidak terpenuhi',
}) async {
  final DateTime end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      fail('Timeout menunggu: $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Beri waktu agar event/async yang TIDAK diharapkan sempat muncul.
Future<void> settle([int milliseconds = 80]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));
