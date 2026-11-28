import 'dart:io';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'kasir_data_types.dart';

/// Menyimpan gambar menu dan QRIS di folder dokumen aplikasi.
abstract class ImageStore {
  /// Mengompres foto menu dan menyimpannya; mengembalikan path hasil.
  Future<String> saveMenuPhoto(String sourcePath, {required String menuId});

  /// Menyalin gambar QRIS apa adanya; mengembalikan path salinan.
  Future<String> saveQrisImage(String sourcePath);

  /// Menghapus file (diam-diam bila tidak ada atau gagal).
  Future<void> delete(String? path);
}

/// Mengompres [source] ke [target]; mengembalikan path hasil, atau null bila gagal.
typedef ImageCompressor = Future<String?> Function(String source, String target);

Future<String?> _compressWithPlugin(String source, String target) async {
  final result = await FlutterImageCompress.compressAndGetFile(
    source,
    target,
    minWidth: 800,
    minHeight: 800,
    quality: 75,
    format: CompressFormat.jpeg,
  );
  return result?.path;
}

/// Implementasi nyata: folder dokumen aplikasi + flutter_image_compress.
class DocumentsImageStore implements ImageStore {
  DocumentsImageStore({
    Future<Directory> Function()? documentsDirectory,
    ImageCompressor? compressor,
    DateTime Function()? now,
  })  : _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory,
        _compressor = compressor ?? _compressWithPlugin,
        _now = now ?? DateTime.now;

  static const String menuFolder = 'menu_photos';
  static const String qrisFolder = 'qris';

  final Future<Directory> Function() _documentsDirectory;
  final ImageCompressor _compressor;
  final DateTime Function() _now;

  static final RegExp _safeExtension = RegExp(r'^\.[a-z0-9]{1,5}$');

  Future<Directory> _folder(String name) async {
    final Directory documents = await _documentsDirectory();
    final Directory folder = Directory(p.join(documents.path, name));
    await folder.create(recursive: true);
    return folder;
  }

  @override
  Future<String> saveMenuPhoto(
    String sourcePath, {
    required String menuId,
  }) async {
    try {
      if (!await File(sourcePath).exists()) {
        throw const KasirException('Foto yang dipilih tidak ditemukan.');
      }
      final Directory folder = await _folder(menuFolder);
      final String target = p.join(
        folder.path,
        'menu_${menuId}_${_now().millisecondsSinceEpoch}.jpg',
      );
      final String? result = await _compressor(sourcePath, target);
      if (result == null || !await File(result).exists()) {
        throw const KasirException(
          'Foto tidak dapat diproses. Coba pilih foto lain.',
        );
      }
      return result;
    } on KasirException {
      rethrow;
    } catch (e) {
      throw KasirException(
        'Gagal menyimpan foto menu. Coba lagi.',
        cause: e,
      );
    }
  }

  @override
  Future<String> saveQrisImage(String sourcePath) async {
    try {
      final File source = File(sourcePath);
      if (!await source.exists()) {
        throw const KasirException('Gambar QRIS yang dipilih tidak ditemukan.');
      }
      final Directory folder = await _folder(qrisFolder);
      final String extension = p.extension(sourcePath).toLowerCase();
      final String target = p.join(
        folder.path,
        'qris_${_now().millisecondsSinceEpoch}'
        '${_safeExtension.hasMatch(extension) ? extension : '.png'}',
      );
      await source.copy(target);
      return target;
    } on KasirException {
      rethrow;
    } catch (e) {
      throw KasirException(
        'Gagal menyimpan gambar QRIS. Coba lagi.',
        cause: e,
      );
    }
  }

  @override
  Future<void> delete(String? path) async {
    if (path == null || path.isEmpty) {
      return;
    }
    try {
      final File file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // File sementara/tidak terpakai; kegagalan menghapus tidak kritis.
    }
  }
}
