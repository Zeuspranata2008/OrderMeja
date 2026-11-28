import 'package:flutter_test/flutter_test.dart';

/// Menjalankan [action] dan mengembalikan error yang dilemparnya; gagal bila
/// tidak ada error.
Future<Object> captureError(Future<Object?> Function() action) async {
  try {
    await action();
  } catch (e) {
    return e;
  }
  fail('Diharapkan melempar error, tetapi tidak ada.');
}
