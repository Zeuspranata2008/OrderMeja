import 'dart:io';

import 'package:ordermeja/kasir/data/image_store.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';

/// ImageStore palsu: menyalin file ke [dir] tanpa kompresi dan mencatat semua
/// penyimpanan serta penghapusan.
class FakeImageStore implements ImageStore {
  FakeImageStore(this.dir);

  final Directory dir;
  final List<String> savedMenu = <String>[];
  final List<String> savedQris = <String>[];
  final List<String> deleted = <String>[];
  bool failMenu = false;
  bool failQris = false;
  int _counter = 0;

  @override
  Future<String> saveMenuPhoto(String sourcePath, {required String menuId}) async {
    if (failMenu) {
      throw const KasirException('Foto tidak dapat diproses. Coba pilih foto lain.');
    }
    final String target = '${dir.path}/menu_${menuId}_${_counter++}.jpg';
    await File(sourcePath).copy(target);
    savedMenu.add(target);
    return target;
  }

  @override
  Future<String> saveQrisImage(String sourcePath) async {
    if (failQris) {
      throw const KasirException('Gagal menyimpan gambar QRIS. Coba lagi.');
    }
    final String target = '${dir.path}/qris_${_counter++}.png';
    await File(sourcePath).copy(target);
    savedQris.add(target);
    return target;
  }

  @override
  Future<void> delete(String? path) async {
    if (path == null) {
      return;
    }
    deleted.add(path);
    final File file = File(path);
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}
