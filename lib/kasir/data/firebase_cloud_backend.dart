import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'firebase_sync_service.dart';

/// Implementasi [CloudSyncBackend] dengan Firestore dan Firebase Storage.
///
/// Firestore `set` tidak selesai selama offline (ditunda di antrean lokal),
/// sehingga setiap operasi diberi timeout dan dianggap "offline" bila lewat.
class FirebaseCloudBackend implements CloudSyncBackend {
  FirebaseCloudBackend({
    this.writeTimeout = const Duration(seconds: 25),
    this.uploadTimeout = const Duration(seconds: 60),
  });

  final Duration writeTimeout;
  final Duration uploadTimeout;

  Future<void>? _initFuture;
  FirebaseFirestore? _firestore;
  FirebaseStorage? _storage;

  @override
  Future<void> initialize() {
    final Future<void>? existing = _initFuture;
    if (existing != null) {
      return existing;
    }
    final Future<void> attempt = _initialize();
    _initFuture = attempt;
    // Gagal tidak di-cache: pengguna bisa mencoba lagi setelah memperbaiki
    // konfigurasi (tanpa menutup aplikasi).
    unawaited(
      attempt.catchError((Object _) {
        if (identical(_initFuture, attempt)) {
          _initFuture = null;
        }
      }),
    );
    return attempt;
  }

  Future<void> _initialize() async {
    try {
      await Firebase.initializeApp();
      _firestore = FirebaseFirestore.instance;
      _storage = FirebaseStorage.instance;
    } catch (e) {
      developer.log('Firebase.initializeApp gagal: $e', name: 'FirebaseCloud');
      throw CloudSyncException(
        CloudErrorKind.notConfigured,
        FirebaseSyncService.notConfiguredMessage,
        cause: e,
      );
    }
  }

  FirebaseFirestore _requireFirestore() {
    final FirebaseFirestore? value = _firestore;
    if (value == null) {
      throw const CloudSyncException(
        CloudErrorKind.notConfigured,
        FirebaseSyncService.notConfiguredMessage,
      );
    }
    return value;
  }

  FirebaseStorage _requireStorage() {
    final FirebaseStorage? value = _storage;
    if (value == null) {
      throw const CloudSyncException(
        CloudErrorKind.notConfigured,
        FirebaseSyncService.notConfiguredMessage,
      );
    }
    return value;
  }

  @override
  Future<String> uploadProof({
    required String warungId,
    required String orderId,
    required String localPath,
  }) async {
    final FirebaseStorage storage = _requireStorage();
    final Reference ref = storage.ref('warungs/$warungId/proofs/$orderId.jpg');
    UploadTask? task;
    try {
      task = ref.putFile(
        File(localPath),
        SettableMetadata(contentType: 'image/jpeg'),
      );
      await task.timeout(uploadTimeout);
      return await ref.getDownloadURL().timeout(writeTimeout);
    } on TimeoutException catch (e) {
      final UploadTask? pending = task;
      if (pending != null) {
        unawaited(pending.cancel().catchError((Object _) => false));
      }
      throw _translate(e, 'mengunggah bukti pembayaran');
    } catch (e) {
      throw _translate(e, 'mengunggah bukti pembayaran');
    }
  }

  @override
  Future<void> saveOrder({
    required String warungId,
    required String orderId,
    required Map<String, dynamic> data,
  }) async {
    final FirebaseFirestore firestore = _requireFirestore();
    try {
      final Map<String, dynamic> payload = <String, dynamic>{
        ...data,
        'syncedAt': FieldValue.serverTimestamp(),
      };
      await firestore
          .collection('warungs')
          .doc(warungId)
          .collection('orders')
          .doc(orderId)
          .set(payload)
          .timeout(writeTimeout);
    } catch (e) {
      throw _translate(e, 'menyimpan pesanan ke Firestore');
    }
  }

  CloudSyncException _translate(Object error, String action) {
    if (error is CloudSyncException) {
      return error;
    }
    if (error is TimeoutException || error is SocketException) {
      return CloudSyncException(
        CloudErrorKind.offline,
        FirebaseSyncService.offlineMessage,
        cause: error,
      );
    }
    if (error is FirebaseException) {
      switch (error.code) {
        case 'unavailable':
        case 'deadline-exceeded':
        case 'network-request-failed':
        case 'retry-limit-exceeded':
          return CloudSyncException(
            CloudErrorKind.offline,
            FirebaseSyncService.offlineMessage,
            cause: error,
          );
        case 'permission-denied':
        case 'unauthorized':
        case 'unauthenticated':
          return CloudSyncException(
            CloudErrorKind.permissionDenied,
            FirebaseSyncService.permissionMessage,
            cause: error,
          );
        default:
          return CloudSyncException(
            CloudErrorKind.unknown,
            'Gagal $action: ${error.message ?? error.code}',
            cause: error,
          );
      }
    }
    return CloudSyncException(
      CloudErrorKind.unknown,
      'Gagal $action. Detail: $error',
      cause: error,
    );
  }
}
