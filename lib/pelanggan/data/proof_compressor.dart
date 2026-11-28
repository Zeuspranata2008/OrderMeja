import 'dart:io';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Kesalahan kompresi bukti bayar dengan pesan Bahasa Indonesia.
class ProofCompressionException implements Exception {
  const ProofCompressionException(this.message);

  final String message;

  @override
  String toString() => 'ProofCompressionException: $message';
}

/// Mengompres [source] ke [target] dengan [quality] (0-100) dan sisi minimum
/// [minSide]; mengembalikan path hasil, atau null bila gagal.
typedef ProofCompressFn = Future<String?> Function(
  String source,
  String target, {
  required int quality,
  required int minSide,
});

Future<String?> _compressWithPlugin(
  String source,
  String target, {
  required int quality,
  required int minSide,
}) async {
  final result = await FlutterImageCompress.compressAndGetFile(
    source,
    target,
    quality: quality,
    minWidth: minSide,
    minHeight: minSide,
    format: CompressFormat.jpeg,
  );
  return result?.path;
}

/// Mengompres foto bukti pembayaran hingga di bawah [maxBytes] (300 KB) dengan
/// menurunkan kualitas dan ukuran secara bertahap.
class ProofCompressor {
  ProofCompressor({
    Future<Directory> Function()? tempDirectory,
    ProofCompressFn? compress,
    DateTime Function()? now,
  })  : _tempDirectory = tempDirectory ?? getTemporaryDirectory,
        _compress = compress ?? _compressWithPlugin,
        _now = now ?? DateTime.now;

  /// Batas ukuran: harus LEBIH KECIL dari 300 KB.
  static const int maxBytes = 300 * 1024;

  /// Percobaan (kualitas, sisi minimum) dari paling bagus ke paling kecil.
  static const List<({int quality, int minSide})> attempts =
      <({int quality, int minSide})>[
    (quality: 85, minSide: 1280),
    (quality: 75, minSide: 1280),
    (quality: 65, minSide: 1024),
    (quality: 55, minSide: 1024),
    (quality: 45, minSide: 800),
    (quality: 35, minSide: 800),
    (quality: 30, minSide: 640),
    (quality: 25, minSide: 512),
  ];

  final Future<Directory> Function() _tempDirectory;
  final ProofCompressFn _compress;
  final DateTime Function() _now;

  /// Mengembalikan path file hasil (< [maxBytes]). Melempar
  /// [ProofCompressionException] bila foto tidak ada, tidak bisa diproses, atau
  /// tetap terlalu besar setelah semua percobaan.
  Future<String> compress(String sourcePath) async {
    if (!await File(sourcePath).exists()) {
      throw const ProofCompressionException(
        'Foto yang dipilih tidak ditemukan. Silakan pilih ulang.',
      );
    }
    final String stamp = _now().millisecondsSinceEpoch.toString();
    final List<String> produced = <String>[];
    try {
      final Directory folder = Directory(
        p.join((await _tempDirectory()).path, 'proofs'),
      );
      await folder.create(recursive: true);
      for (int i = 0; i < attempts.length; i++) {
        final String target = p.join(folder.path, 'bukti_${stamp}_$i.jpg');
        final String? result = await _compress(
          sourcePath,
          target,
          quality: attempts[i].quality,
          minSide: attempts[i].minSide,
        );
        if (result == null || !await File(result).exists()) {
          continue;
        }
        produced.add(result);
        if (await File(result).length() < maxBytes) {
          // Simpan hasil terakhir, buang percobaan sebelumnya.
          for (final String other in produced) {
            if (other != result) {
              await _deleteQuietly(other);
            }
          }
          return result;
        }
      }
    } on ProofCompressionException {
      rethrow;
    } catch (e) {
      throw const ProofCompressionException(
        'Foto tidak dapat diproses. Coba ambil ulang atau pilih foto lain.',
      );
    }
    for (final String leftover in produced) {
      await _deleteQuietly(leftover);
    }
    throw const ProofCompressionException(
      'Foto terlalu besar dan tidak dapat dikecilkan hingga di bawah 300 KB. '
      'Coba foto lain.',
    );
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      final File file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // File sementara; kegagalan menghapus tidak kritis.
    }
  }
}
