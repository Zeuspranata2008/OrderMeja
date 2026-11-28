// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import '../../shared/models/order_model.dart';
import 'database_helper.dart';
import 'kasir_data_types.dart';

// =============================================================================
// Abstraksi (agar bisa di-unit test tanpa Firebase asli)
// =============================================================================

/// Jenis kegagalan cloud. Selain [unknown], semuanya bersifat "fatal":
/// mencoba pesanan berikutnya hampir pasti gagal dengan sebab yang sama.
enum CloudErrorKind { notConfigured, offline, permissionDenied, unknown }

/// Kegagalan dari lapisan cloud dengan pesan Bahasa Indonesia.
class CloudSyncException implements Exception {
  const CloudSyncException(this.kind, this.message, {this.cause});

  final CloudErrorKind kind;
  final String message;
  final Object? cause;

  @override
  String toString() => 'CloudSyncException($kind): $message';
}

/// Penyimpanan lokal yang dibutuhkan sinkronisasi (diimplementasikan SQLite).
abstract class SyncLocalStore {
  /// Pesanan `is_synced = 0` lengkap dengan item, terlama lebih dulu.
  Future<List<OrderModel>> getUnsyncedOrders();

  /// Menandai satu pesanan tersinkron. False bila id tidak ditemukan.
  Future<bool> markSynced(String orderId);
}

/// Adapter [SyncLocalStore] di atas [DatabaseHelper].
class DatabaseSyncStore implements SyncLocalStore {
  DatabaseSyncStore(this._db);

  final DatabaseHelper _db;

  @override
  Future<List<OrderModel>> getUnsyncedOrders() => _db.getUnsyncedOrders();

  @override
  Future<bool> markSynced(String orderId) => _db.markSynced(orderId);
}

/// Adapter Firestore + Storage. Implementasi asli ada di
/// `firebase_cloud_backend.dart`; test memakai fake.
abstract class CloudSyncBackend {
  /// Inisialisasi malas. Idempotent. Melempar [CloudSyncException] dengan
  /// kind [CloudErrorKind.notConfigured] bila Firebase belum dikonfigurasi.
  Future<void> initialize();

  /// Mengunggah bukti bayar dan mengembalikan URL unduhnya.
  Future<String> uploadProof({
    required String warungId,
    required String orderId,
    required String localPath,
  });

  /// Menulis dokumen `warungs/{warungId}/orders/{orderId}` dengan `set`
  /// (idempotent).
  Future<void> saveOrder({
    required String warungId,
    required String orderId,
    required Map<String, dynamic> data,
  });
}

// =============================================================================
// Hasil dan progres
// =============================================================================

/// Kegagalan satu pesanan.
class OrderSyncFailure {
  const OrderSyncFailure({
    required this.orderId,
    required this.tableNumber,
    required this.totalAmount,
    required this.message,
    required this.kind,
  });

  final String orderId;
  final String tableNumber;
  final int totalAmount;
  final String message;
  final CloudErrorKind kind;
}

/// Kemajuan sinkronisasi untuk indikator progres.
class SyncProgress {
  const SyncProgress({
    required this.total,
    required this.completed,
    required this.succeeded,
    required this.failed,
    this.currentTable,
  });

  /// Jumlah pesanan yang akan disinkronkan.
  final int total;

  /// Pesanan yang sudah selesai diproses (berhasil atau gagal).
  final int completed;
  final int succeeded;
  final int failed;

  /// Meja pesanan yang sedang diproses (null di awal/akhir).
  final String? currentTable;

  double? get fraction => total == 0 ? null : completed / total;
}

/// Ringkasan satu kali Tutup Buku.
class SyncReport {
  const SyncReport({
    required this.totalPending,
    this.succeeded = 0,
    this.failures = const <OrderSyncFailure>[],
    this.skipped = 0,
    this.warnings = const <String>[],
    this.fatalMessage,
    this.fatalKind,
  });

  /// Laporan untuk kegagalan yang menghentikan seluruh proses.
  SyncReport.fatal({
    required this.totalPending,
    required String message,
    required CloudErrorKind kind,
    this.succeeded = 0,
    this.failures = const <OrderSyncFailure>[],
    this.warnings = const <String>[],
  }) : fatalMessage = message,
       fatalKind = kind,
       skipped = totalPending - succeeded - (failures.length);

  /// Jumlah pesanan belum sinkron saat proses dimulai.
  final int totalPending;
  final int succeeded;
  final List<OrderSyncFailure> failures;

  /// Pesanan yang tidak dicoba karena proses dihentikan lebih awal.
  final int skipped;

  /// Catatan non-fatal (mis. file bukti tidak ditemukan).
  final List<String> warnings;

  /// Alasan proses dihentikan lebih awal (null bila berjalan sampai akhir).
  final String? fatalMessage;
  final CloudErrorKind? fatalKind;

  int get failedCount => failures.length;
  bool get hasFatal => fatalMessage != null;
  bool get nothingToSync => totalPending == 0 && !hasFatal;
  bool get isFullSuccess =>
      !hasFatal && failures.isEmpty && skipped == 0 && totalPending > 0;
}

// =============================================================================
// Layanan
// =============================================================================

typedef InternetCheck = Future<bool> Function();
typedef FileExistsCheck = Future<bool> Function(String path);

Future<bool> _defaultInternetCheck() async {
  try {
    final List<InternetAddress> result = await InternetAddress.lookup(
      'firestore.googleapis.com',
    ).timeout(const Duration(seconds: 5));
    return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
  } catch (_) {
    return false;
  }
}

Future<bool> _defaultFileExists(String path) => File(path).exists();

/// Menyinkronkan pesanan `is_synced = 0` ke cloud, satu per satu.
///
/// Tiap pesanan: unggah bukti (bila ada), tulis dokumen, lalu SEGERA tandai
/// `is_synced = 1` di SQLite. Kegagalan per pesanan dikumpulkan; kegagalan
/// fatal (Firebase belum dikonfigurasi, offline, akses ditolak) menghentikan
/// sisa proses agar pengguna tidak menunggu timeout berulang.
class FirebaseSyncService {
  FirebaseSyncService({
    required SyncLocalStore store,
    required CloudSyncBackend backend,
    InternetCheck? hasInternet,
    FileExistsCheck? fileExists,
  }) : _store = store,
       _backend = backend,
       _hasInternet = hasInternet ?? _defaultInternetCheck,
       _fileExists = fileExists ?? _defaultFileExists;

  static const String notConfiguredMessage =
      'Firebase belum dikonfigurasi. Pastikan file google-services.json ada di '
      'android/app/src/kasir/ lalu bangun ulang aplikasi flavor kasir. '
      'Data pesanan tetap aman di perangkat ini.';

  static const String offlineMessage =
      'Tidak ada koneksi internet. Sambungkan perangkat ke internet lalu coba '
      'lagi. Data pesanan tetap aman di perangkat ini.';

  static const String permissionMessage =
      'Firebase menolak akses. Periksa aturan keamanan Firestore dan Storage '
      'di Firebase Console. Data pesanan tetap aman di perangkat ini.';

  final SyncLocalStore _store;
  final CloudSyncBackend _backend;
  final InternetCheck _hasInternet;
  final FileExistsCheck _fileExists;

  bool _running = false;

  bool get isRunning => _running;

  /// Bentuk dokumen Firestore sebuah pesanan (termasuk item).
  static Map<String, dynamic> buildOrderDocument({
    required String warungId,
    required OrderModel order,
    String? proofUrl,
    bool proofMissing = false,
  }) {
    return <String, dynamic>{
      'orderId': order.id,
      'warungId': warungId,
      'tableNumber': order.tableNumber,
      'totalAmount': order.totalAmount,
      'paymentMethod': order.paymentMethod,
      'status': order.status,
      'createdAt': order.createdAt.toIso8601String(),
      'proofUrl': proofUrl,
      'proofMissing': proofMissing,
      'items': order.items
          .map(
            (item) => <String, dynamic>{
              'id': item.id,
              'menuId': item.menuId,
              'menuName': item.menuName,
              'qty': item.qty,
              'price': item.price,
              'notes': item.notes,
              'subtotal': item.subtotal,
            },
          )
          .toList(),
    };
  }

  /// Menyinkronkan semua pesanan belum sinkron. Tidak pernah melempar
  /// exception; semua masalah dilaporkan lewat [SyncReport].
  Future<SyncReport> syncUnsynced({
    required String warungId,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    if (_running) {
      return SyncReport.fatal(
        totalPending: 0,
        message: 'Sinkronisasi sedang berjalan. Tunggu sampai selesai.',
        kind: CloudErrorKind.unknown,
      );
    }
    _running = true;
    try {
      return await _run(warungId, onProgress);
    } catch (e) {
      developer.log('Sinkronisasi gagal tak terduga: $e', name: 'FirebaseSync');
      return SyncReport.fatal(
        totalPending: 0,
        message:
            'Terjadi kesalahan tak terduga saat sinkronisasi. '
            'Data pesanan tetap aman di perangkat ini. Coba lagi.',
        kind: CloudErrorKind.unknown,
      );
    } finally {
      _running = false;
    }
  }

  Future<SyncReport> _run(
    String warungId,
    void Function(SyncProgress progress)? onProgress,
  ) async {
    final List<OrderModel> orders;
    try {
      orders = await _store.getUnsyncedOrders();
    } on KasirException catch (e) {
      return SyncReport.fatal(
        totalPending: 0,
        message: e.message,
        kind: CloudErrorKind.unknown,
      );
    }
    final int total = orders.length;
    if (total == 0) {
      return const SyncReport(totalPending: 0);
    }

    // 1) Firebase terkonfigurasi? (inisialisasi malas)
    try {
      await _backend.initialize();
    } on CloudSyncException catch (e) {
      return SyncReport.fatal(
        totalPending: total,
        message: e.message,
        kind: e.kind,
      );
    } catch (e) {
      developer.log('Inisialisasi Firebase gagal: $e', name: 'FirebaseSync');
      return SyncReport.fatal(
        totalPending: total,
        message: notConfiguredMessage,
        kind: CloudErrorKind.notConfigured,
      );
    }

    // 2) Ada internet?
    bool online;
    try {
      online = await _hasInternet();
    } catch (_) {
      online = false;
    }
    if (!online) {
      return SyncReport.fatal(
        totalPending: total,
        message: offlineMessage,
        kind: CloudErrorKind.offline,
      );
    }

    // 3) Sinkronkan satu per satu.
    int succeeded = 0;
    final List<OrderSyncFailure> failures = <OrderSyncFailure>[];
    final List<String> warnings = <String>[];
    String? fatalMessage;
    CloudErrorKind? fatalKind;

    void emit(int completed, String? table) {
      onProgress?.call(
        SyncProgress(
          total: total,
          completed: completed,
          succeeded: succeeded,
          failed: failures.length,
          currentTable: table,
        ),
      );
    }

    for (int i = 0; i < total; i++) {
      final OrderModel order = orders[i];
      emit(i, order.tableNumber);
      try {
        final String? warning = await _syncOne(warungId, order);
        succeeded++;
        if (warning != null) {
          warnings.add(warning);
        }
      } on CloudSyncException catch (e) {
        failures.add(_failure(order, e.message, e.kind));
        if (e.kind != CloudErrorKind.unknown) {
          fatalMessage = e.message;
          fatalKind = e.kind;
          break;
        }
      } catch (e) {
        developer.log('Order ${order.id} gagal: $e', name: 'FirebaseSync');
        failures.add(
          _failure(
            order,
            'Gagal menyinkronkan pesanan ke cloud. Detail: $e',
            CloudErrorKind.unknown,
          ),
        );
      }
    }
    emit(succeeded + failures.length, null);

    if (fatalMessage != null && fatalKind != null) {
      return SyncReport.fatal(
        totalPending: total,
        message: fatalMessage,
        kind: fatalKind,
        succeeded: succeeded,
        failures: failures,
        warnings: warnings,
      );
    }
    return SyncReport(
      totalPending: total,
      succeeded: succeeded,
      failures: failures,
      warnings: warnings,
    );
  }

  OrderSyncFailure _failure(
    OrderModel order,
    String message,
    CloudErrorKind kind,
  ) {
    return OrderSyncFailure(
      orderId: order.id,
      tableNumber: order.tableNumber,
      totalAmount: order.totalAmount,
      message: message,
      kind: kind,
    );
  }

  /// Mengembalikan peringatan non-fatal (atau null). Melempar bila gagal.
  Future<String?> _syncOne(String warungId, OrderModel order) async {
    String? proofUrl;
    String? warning;
    bool proofMissing = false;

    final String? path = order.paymentProofPath;
    if (path != null && path.isNotEmpty) {
      bool exists;
      try {
        exists = await _fileExists(path);
      } catch (_) {
        exists = false;
      }
      if (exists) {
        proofUrl = await _backend.uploadProof(
          warungId: warungId,
          orderId: order.id,
          localPath: path,
        );
      } else {
        proofMissing = true;
        warning =
            'Pesanan Meja ${order.tableNumber} (${_shortId(order.id)}): '
            'file bukti pembayaran tidak ditemukan di perangkat, pesanan '
            'disinkronkan tanpa bukti.';
      }
    }

    await _backend.saveOrder(
      warungId: warungId,
      orderId: order.id,
      data: buildOrderDocument(
        warungId: warungId,
        order: order,
        proofUrl: proofUrl,
        proofMissing: proofMissing,
      ),
    );

    // Segera setelah sukses di cloud, bukan di akhir.
    final bool marked;
    try {
      marked = await _store.markSynced(order.id);
    } on KasirException catch (e) {
      throw CloudSyncException(
        CloudErrorKind.unknown,
        'Terkirim ke cloud, tetapi gagal menandai di perangkat: ${e.message} '
        'Aman dicoba lagi (data tidak akan ganda).',
        cause: e,
      );
    }
    if (!marked) {
      throw const CloudSyncException(
        CloudErrorKind.unknown,
        'Terkirim ke cloud, tetapi pesanan tidak ditemukan di database '
        'perangkat untuk ditandai.',
      );
    }
    return warning;
  }

  static String _shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);
}
