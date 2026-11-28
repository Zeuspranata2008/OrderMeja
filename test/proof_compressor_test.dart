import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/pelanggan/data/proof_compressor.dart';

import 'support/capture_error.dart';

void main() {
  late Directory tmp;
  late File source;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ordermeja_proof_');
    source = File('${tmp.path}/asli.jpg')..writeAsBytesSync(List<int>.filled(1000, 1));
  });

  tearDown(() => tmp.delete(recursive: true));

  /// Kompresor palsu: ukuran hasil ditentukan oleh [sizeFor] (kualitas -> byte).
  ProofCompressor compressor(int Function(int quality, int minSide) sizeFor, {List<String>? log}) {
    return ProofCompressor(
      tempDirectory: () async => tmp,
      now: () => DateTime(2026, 11, 19),
      compress: (String src, String target, {required int quality, required int minSide}) async {
        log?.add('q$quality/s$minSide');
        File(target).writeAsBytesSync(List<int>.filled(sizeFor(quality, minSide), 7));
        return target;
      },
    );
  }

  test('batas 300 KB', () {
    expect(ProofCompressor.maxBytes, 300 * 1024);
  });

  test('foto yang sudah kecil: percobaan pertama langsung dipakai', () async {
    final List<String> log = <String>[];
    final String path = await compressor((int q, int s) => 100 * 1024, log: log).compress(source.path);
    expect(log, equals(<String>['q85/s1280']));
    expect(File(path).lengthSync(), lessThan(ProofCompressor.maxBytes));
  });

  test('menurunkan kualitas dan ukuran bertahap sampai di bawah 300 KB', () async {
    final List<String> log = <String>[];
    // Ukuran sebanding dengan kualitas (6 KB per poin): 55 -> 330 KB masih
    // terlalu besar, 45 -> 270 KB baru cukup.
    final String path = await compressor((int q, int s) => q * 6 * 1024, log: log).compress(source.path);
    expect(log, equals(<String>['q85/s1280', 'q75/s1280', 'q65/s1024', 'q55/s1024', 'q45/s800']));
    expect(File(path).lengthSync(), 45 * 6 * 1024);
    expect(File(path).lengthSync(), lessThan(ProofCompressor.maxBytes));
  });

  test('tepat 300 KB belum cukup (harus LEBIH KECIL)', () async {
    final List<String> log = <String>[];
    await compressor((int q, int s) => q == 85 ? ProofCompressor.maxBytes : 1024, log: log).compress(source.path);
    expect(log.length, 2);
  });

  test('hanya hasil akhir yang tersisa; percobaan sebelumnya dihapus', () async {
    final String path = await compressor((int q, int s) => q * 6 * 1024).compress(source.path);
    final List<FileSystemEntity> files = Directory('${tmp.path}/proofs').listSync();
    expect(files.map((FileSystemEntity f) => f.path).toList(), equals(<String>[path]));
  });

  test('tidak pernah cukup kecil: melempar pesan Indonesia dan membersihkan semua file', () async {
    final Object error = await captureError(() => compressor((int q, int s) => 900 * 1024).compress(source.path));
    expect(error, isA<ProofCompressionException>());
    expect((error as ProofCompressionException).message.contains('300 KB'), isTrue);
    expect(Directory('${tmp.path}/proofs').listSync(), isEmpty);
  });

  test('kompresor mengembalikan null pada sebagian percobaan: lanjut ke percobaan berikutnya', () async {
    int calls = 0;
    final ProofCompressor c = ProofCompressor(
      tempDirectory: () async => tmp,
      compress: (String src, String target, {required int quality, required int minSide}) async {
        calls++;
        if (calls < 3) {
          return null;
        }
        File(target).writeAsBytesSync(List<int>.filled(1024, 1));
        return target;
      },
    );
    final String path = await c.compress(source.path);
    expect(calls, 3);
    expect(File(path).existsSync(), isTrue);
  });

  test('kompresor selalu null -> melempar', () async {
    final ProofCompressor c = ProofCompressor(
      tempDirectory: () async => tmp,
      compress: (String src, String target, {required int quality, required int minSide}) async => null,
    );
    expect(await captureError(() => c.compress(source.path)), isA<ProofCompressionException>());
  });

  test('kompresor melempar -> dibungkus pesan Indonesia', () async {
    final ProofCompressor c = ProofCompressor(
      tempDirectory: () async => tmp,
      compress: (String src, String target, {required int quality, required int minSide}) async => throw StateError('plugin'),
    );
    final Object error = await captureError(() => c.compress(source.path));
    expect(error, isA<ProofCompressionException>());
    expect((error as ProofCompressionException).message.contains('Foto'), isTrue);
  });

  test('file sumber tidak ada', () async {
    final Object error = await captureError(() => compressor((int q, int s) => 1024).compress('${tmp.path}/hilang.jpg'));
    expect(error, isA<ProofCompressionException>());
  });

  test('semua percobaan memakai kualitas dan sisi yang makin kecil', () {
    for (int i = 1; i < ProofCompressor.attempts.length; i++) {
      expect(ProofCompressor.attempts[i].quality, lessThan(ProofCompressor.attempts[i - 1].quality));
      expect(ProofCompressor.attempts[i].minSide, lessThanOrEqualTo(ProofCompressor.attempts[i - 1].minSide));
    }
  });
}
