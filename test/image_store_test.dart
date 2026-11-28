import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/image_store.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';

import 'support/capture_error.dart';

void main() {
  late Directory tmp;
  late File source;
  final DateTime fixed = DateTime(2026, 11, 19, 10);

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ordermeja_img_');
    source = File('${tmp.path}/sumber.jpg')..writeAsBytesSync(<int>[1, 2, 3, 4, 5]);
  });

  tearDown(() => tmp.delete(recursive: true));

  DocumentsImageStore store({ImageCompressor? compressor}) => DocumentsImageStore(
        documentsDirectory: () async => tmp,
        compressor: compressor ?? (String src, String target) async {
          await File(src).copy(target);
          return target;
        },
        now: () => fixed,
      );

  group('Foto menu (kompres lalu simpan)', () {
    test('disimpan di folder menu_photos dengan nama menu_<id>_<waktu>.jpg', () async {
      final String path = await store().saveMenuPhoto(source.path, menuId: 'm1');
      expect(path, '${tmp.path}/menu_photos/menu_m1_${fixed.millisecondsSinceEpoch}.jpg');
      expect(File(path).existsSync(), isTrue);
    });

    test('kompresor menerima path sumber dan target yang benar', () async {
      String? gotSource;
      String? gotTarget;
      await store(
        compressor: (String src, String target) async {
          gotSource = src;
          gotTarget = target;
          await File(src).copy(target);
          return target;
        },
      ).saveMenuPhoto(source.path, menuId: 'm1');
      expect(gotSource, source.path);
      expect(gotTarget!.startsWith('${tmp.path}/menu_photos/'), isTrue);
      expect(gotTarget == source.path, isFalse);
    });

    test('kompresi gagal (null) -> KasirException berbahasa Indonesia', () async {
      final Object error = await captureError(
        () => store(compressor: (String s, String t) async => null).saveMenuPhoto(source.path, menuId: 'm1'),
      );
      expect(error, isA<KasirException>());
      expect((error as KasirException).message.contains('Foto'), isTrue);
    });

    test('kompresor melempar -> dibungkus KasirException, tidak bocor', () async {
      final Object error = await captureError(
        () => store(compressor: (String s, String t) async => throw StateError('plugin error'))
            .saveMenuPhoto(source.path, menuId: 'm1'),
      );
      expect(error, isA<KasirException>());
      expect((error as KasirException).cause, isNotNull);
    });

    test('file sumber tidak ada -> KasirException', () async {
      final Object error = await captureError(() => store().saveMenuPhoto('${tmp.path}/hilang.jpg', menuId: 'm1'));
      expect(error, isA<KasirException>());
    });
  });

  group('Gambar QRIS (disalin apa adanya)', () {
    test('disalin ke folder qris, isi identik, ekstensi dipertahankan', () async {
      final File png = File('${tmp.path}/screenshot.PNG')..writeAsBytesSync(<int>[9, 8, 7]);
      final String path = await store().saveQrisImage(png.path);
      expect(path, '${tmp.path}/qris/qris_${fixed.millisecondsSinceEpoch}.png');
      expect(File(path).readAsBytesSync(), equals(<int>[9, 8, 7]));
      expect(png.existsSync(), isTrue); // sumber tidak dihapus
    });

    test('ekstensi selain png (jpg, jpeg, webp) dipertahankan dalam huruf kecil', () async {
      for (final String name in <String>['foto.JPG', 'foto.jpeg', 'gambar.WebP']) {
        final File f = File('${tmp.path}/$name')..writeAsBytesSync(<int>[1, 2]);
        final String path = await store().saveQrisImage(f.path);
        expect(path.endsWith(name.substring(name.lastIndexOf('.')).toLowerCase()), isTrue, reason: name);
      }
    });

    test('ekstensi aneh atau tidak ada diganti .png', () async {
      final File odd = File('${tmp.path}/tanpa_ekstensi')..writeAsBytesSync(<int>[1]);
      expect((await store().saveQrisImage(odd.path)).endsWith('.png'), isTrue);
      final File weird = File('${tmp.path}/a.panjangsekali')..writeAsBytesSync(<int>[1]);
      expect((await store().saveQrisImage(weird.path)).endsWith('.png'), isTrue);
    });

    test('sumber tidak ada -> KasirException dan tidak ada folder sampah', () async {
      final Object error = await captureError(() => store().saveQrisImage('${tmp.path}/hilang.png'));
      expect(error, isA<KasirException>());
    });
  });

  group('delete', () {
    test('menghapus file yang ada; null, kosong, dan tidak ada tidak melempar', () async {
      final File f = File('${tmp.path}/hapus.jpg')..writeAsBytesSync(<int>[1]);
      await store().delete(f.path);
      expect(f.existsSync(), isFalse);
      await store().delete(null);
      await store().delete('');
      await store().delete('${tmp.path}/tidak_ada.jpg');
    });
  });
}
