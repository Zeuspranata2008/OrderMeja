import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

/// Hasil pemeriksaan/permintaan izin.
enum PermissionOutcome {
  /// Semua izin (dan layanan lokasi bila diwajibkan) sudah siap.
  granted,

  /// Ditolak, masih bisa diminta lagi.
  denied,

  /// Ditolak permanen; hanya bisa diubah lewat pengaturan aplikasi.
  permanentlyDenied,

  /// Izin lengkap, tetapi layanan lokasi mati (API 31-32).
  locationServiceOff,

  /// Gagal memeriksa (mis. info perangkat tidak terbaca).
  error,
}

class PermissionCheckResult {
  const PermissionCheckResult(
    this.outcome, {
    this.missing = const <Permission>[],
    this.message,
  });

  final PermissionOutcome outcome;

  /// Izin yang belum diberikan (untuk denied/permanentlyDenied).
  final List<Permission> missing;
  final String? message;

  bool get isGranted => outcome == PermissionOutcome.granted;
}

/// Daftar izin yang dibutuhkan untuk satu versi SDK.
class P2pPermissionPlan {
  const P2pPermissionPlan({
    required this.permissions,
    required this.requiresLocationService,
  });

  final List<Permission> permissions;

  /// True bila layanan lokasi (GPS) harus aktif.
  final bool requiresLocationService;
}

/// Izin runtime untuk Nearby Connections, kamera, dan dialog pengarahnya.
class PermissionService {
  PermissionService({Future<int> Function()? sdkIntProvider})
      : _sdkIntProvider = sdkIntProvider ?? _readSdkInt;

  final Future<int> Function() _sdkIntProvider;
  int? _cachedSdkInt;

  static Future<int> _readSdkInt() async {
    final AndroidDeviceInfo info = await DeviceInfoPlugin().androidInfo;
    return info.version.sdkInt;
  }

  /// Aturan izin berdasarkan SDK (sesuai spec):
  /// - API <= 30: location.
  /// - API 31-32: bluetoothScan, bluetoothAdvertise, bluetoothConnect, location
  ///   (layanan lokasi harus aktif).
  /// - API >= 33: bluetoothScan, bluetoothAdvertise, bluetoothConnect,
  ///   nearbyWifiDevices.
  static P2pPermissionPlan planForSdk(int sdkInt) {
    if (sdkInt <= 30) {
      return const P2pPermissionPlan(
        permissions: <Permission>[Permission.location],
        requiresLocationService: false,
      );
    }
    if (sdkInt <= 32) {
      return const P2pPermissionPlan(
        permissions: <Permission>[
          Permission.bluetoothScan,
          Permission.bluetoothAdvertise,
          Permission.bluetoothConnect,
          Permission.location,
        ],
        requiresLocationService: true,
      );
    }
    return const P2pPermissionPlan(
      permissions: <Permission>[
        Permission.bluetoothScan,
        Permission.bluetoothAdvertise,
        Permission.bluetoothConnect,
        Permission.nearbyWifiDevices,
      ],
      requiresLocationService: false,
    );
  }

  /// Nama izin dalam Bahasa Indonesia untuk pesan ke pengguna.
  static String labelOf(Permission permission) {
    if (permission == Permission.location) {
      return 'Lokasi';
    }
    if (permission == Permission.bluetoothScan) {
      return 'Bluetooth (mencari perangkat)';
    }
    if (permission == Permission.bluetoothAdvertise) {
      return 'Bluetooth (menyiarkan perangkat)';
    }
    if (permission == Permission.bluetoothConnect) {
      return 'Bluetooth (menyambung perangkat)';
    }
    if (permission == Permission.nearbyWifiDevices) {
      return 'Perangkat Wi-Fi di sekitar';
    }
    if (permission == Permission.camera) {
      return 'Kamera';
    }
    return 'Izin tambahan';
  }

  Future<int> sdkInt() async {
    return _cachedSdkInt ??= await _sdkIntProvider();
  }

  /// Periksa tanpa memunculkan dialog sistem.
  Future<PermissionCheckResult> checkP2pPermissions() async {
    try {
      final P2pPermissionPlan plan = planForSdk(await sdkInt());
      final Map<Permission, PermissionStatus> statuses =
          <Permission, PermissionStatus>{
        for (final Permission permission in plan.permissions)
          permission: await permission.status,
      };
      return await _evaluate(plan, statuses);
    } catch (e) {
      return PermissionCheckResult(
        PermissionOutcome.error,
        message: 'Gagal memeriksa izin perangkat: $e',
      );
    }
  }

  /// Minta izin P2P (memunculkan dialog sistem bila perlu).
  Future<PermissionCheckResult> requestP2pPermissions() async {
    try {
      final P2pPermissionPlan plan = planForSdk(await sdkInt());
      final Map<Permission, PermissionStatus> statuses =
          await plan.permissions.request();
      return await _evaluate(plan, statuses);
    } catch (e) {
      return PermissionCheckResult(
        PermissionOutcome.error,
        message: 'Gagal meminta izin perangkat: $e',
      );
    }
  }

  Future<PermissionCheckResult> _evaluate(
    P2pPermissionPlan plan,
    Map<Permission, PermissionStatus> statuses,
  ) async {
    final List<Permission> missing = plan.permissions
        .where(
          (Permission permission) =>
              !(statuses[permission]?.isGranted ?? false),
        )
        .toList();
    if (missing.isNotEmpty) {
      final bool permanent = missing.any(
        (Permission permission) =>
            statuses[permission]?.isPermanentlyDenied ?? false,
      );
      return PermissionCheckResult(
        permanent
            ? PermissionOutcome.permanentlyDenied
            : PermissionOutcome.denied,
        missing: missing,
      );
    }
    if (plan.requiresLocationService) {
      final ServiceStatus service = await Permission.location.serviceStatus;
      if (!service.isEnabled) {
        return const PermissionCheckResult(PermissionOutcome.locationServiceOff);
      }
    }
    return const PermissionCheckResult(PermissionOutcome.granted);
  }

  /// Minta izin kamera (scanner QR, foto menu, bukti bayar).
  Future<PermissionCheckResult> requestCamera() async {
    try {
      final PermissionStatus status = await Permission.camera.request();
      if (status.isGranted) {
        return const PermissionCheckResult(PermissionOutcome.granted);
      }
      return PermissionCheckResult(
        status.isPermanentlyDenied
            ? PermissionOutcome.permanentlyDenied
            : PermissionOutcome.denied,
        missing: const <Permission>[Permission.camera],
      );
    } catch (e) {
      return PermissionCheckResult(
        PermissionOutcome.error,
        message: 'Gagal meminta izin kamera: $e',
      );
    }
  }

  /// Pastikan izin P2P lengkap, dengan dialog Bahasa Indonesia:
  /// - denied: tawarkan "Coba Lagi";
  /// - permanentlyDenied: arahkan ke pengaturan aplikasi;
  /// - layanan lokasi mati (API 31-32): minta pengguna menyalakannya.
  /// Mengembalikan true hanya bila semuanya siap.
  Future<bool> ensureP2pPermissions(BuildContext context) async {
    while (true) {
      final PermissionCheckResult result = await requestP2pPermissions();
      if (result.isGranted) {
        return true;
      }
      if (!context.mounted) {
        return false;
      }
      switch (result.outcome) {
        case PermissionOutcome.granted:
          return true;
        case PermissionOutcome.denied:
          final bool retry = await _confirm(
            context,
            title: 'Izin Diperlukan',
            message: 'OrderMeja butuh izin berikut agar bisa menemukan dan '
                'terhubung ke perangkat di sekitar:\n${_bullets(result.missing)}',
            confirmLabel: 'Coba Lagi',
          );
          if (!retry || !context.mounted) {
            return false;
          }
          break;
        case PermissionOutcome.permanentlyDenied:
          final bool open = await _confirm(
            context,
            title: 'Izin Ditolak Permanen',
            message: 'Izin berikut sudah ditolak permanen:\n'
                '${_bullets(result.missing)}\n\nAktifkan lewat Pengaturan '
                'aplikasi, lalu kembali ke OrderMeja.',
            confirmLabel: 'Buka Pengaturan',
          );
          if (open) {
            await openAppSettings();
          }
          return false;
        case PermissionOutcome.locationServiceOff:
          final bool retry = await _confirm(
            context,
            title: 'Layanan Lokasi Mati',
            message: 'Android 12 membutuhkan layanan Lokasi aktif untuk '
                'mencari perangkat di sekitar. Nyalakan Lokasi lewat panel '
                'pengaturan cepat atau menu Pengaturan, lalu tekan tombol '
                'di bawah.',
            confirmLabel: 'Sudah Dinyalakan',
          );
          if (!retry || !context.mounted) {
            return false;
          }
          break;
        case PermissionOutcome.error:
          await _confirm(
            context,
            title: 'Gagal Memeriksa Izin',
            message: result.message ?? 'Terjadi kesalahan saat memeriksa izin.',
            confirmLabel: 'Tutup',
            showCancel: false,
          );
          return false;
      }
    }
  }

  /// Pastikan izin kamera, dengan dialog yang sama untuk denied/permanen.
  Future<bool> ensureCamera(BuildContext context) async {
    while (true) {
      final PermissionCheckResult result = await requestCamera();
      if (result.isGranted) {
        return true;
      }
      if (!context.mounted) {
        return false;
      }
      switch (result.outcome) {
        case PermissionOutcome.permanentlyDenied:
          final bool open = await _confirm(
            context,
            title: 'Izin Kamera Ditolak Permanen',
            message: 'Aktifkan izin Kamera lewat Pengaturan aplikasi, lalu '
                'kembali ke OrderMeja.',
            confirmLabel: 'Buka Pengaturan',
          );
          if (open) {
            await openAppSettings();
          }
          return false;
        case PermissionOutcome.error:
          await _confirm(
            context,
            title: 'Gagal Memeriksa Izin',
            message: result.message ?? 'Terjadi kesalahan saat memeriksa izin.',
            confirmLabel: 'Tutup',
            showCancel: false,
          );
          return false;
        case PermissionOutcome.granted:
          return true;
        case PermissionOutcome.denied:
        case PermissionOutcome.locationServiceOff:
          final bool retry = await _confirm(
            context,
            title: 'Izin Kamera Diperlukan',
            message: 'Kamera dibutuhkan untuk memindai QR meja dan mengambil '
                'foto.',
            confirmLabel: 'Coba Lagi',
          );
          if (!retry || !context.mounted) {
            return false;
          }
          break;
      }
    }
  }

  static String _bullets(List<Permission> permissions) {
    return permissions.map((Permission p) => '• ${labelOf(p)}').join('\n');
  }

  Future<bool> _confirm(
    BuildContext context, {
    required String title,
    required String message,
    required String confirmLabel,
    String cancelLabel = 'Batal',
    bool showCancel = true,
  }) async {
    final bool? result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: <Widget>[
            if (showCancel)
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(cancelLabel),
              ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        );
      },
    );
    return result ?? false;
  }
}
