import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/p2p_protocol.dart';
import '../../shared/services/permission_service.dart';
import '../data/order_messages.dart';
import '../data/session_storage.dart';
import '../providers/pelanggan_provider.dart';
import 'catalog_screen.dart';
import 'order_tracking_screen.dart';

enum _CameraState { checking, granted, denied }

/// Didaftarkan di MaterialApp.navigatorObservers agar layar scan tahu kapan ada
/// layar lain di atasnya (kamera dimatikan) dan kapan terlihat lagi.
final RouteObserver<ModalRoute<void>> scanRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// Layar awal Pelanggan: langsung meminta izin kamera lalu memindai QR meja.
class ScanQrScreen extends StatefulWidget {
  const ScanQrScreen({super.key, this.permissionService});

  /// Untuk pengujian; bawaan membuat [PermissionService] sendiri.
  final PermissionService? permissionService;

  @override
  State<ScanQrScreen> createState() => _ScanQrScreenState();
}

class _ScanQrScreenState extends State<ScanQrScreen> with RouteAware {
  late final PermissionService _permissions =
      widget.permissionService ?? PermissionService();
  final MobileScannerController _controller = MobileScannerController(
    formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  _CameraState _camera = _CameraState.checking;
  bool _handling = false;
  DateTime? _lastInvalidNotice;

  @override
  void initState() {
    super.initState();
    // Langsung minta izin setelah layar tampil.
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestCamera());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ModalRoute<void>? route = ModalRoute.of(context);
    if (route != null) {
      scanRouteObserver.subscribe(this, route);
    }
  }

  @override
  void dispose() {
    scanRouteObserver.unsubscribe(this);
    unawaited(_controller.dispose());
    super.dispose();
  }

  // Ada layar lain di atas layar scan (modal koneksi, katalog, tracking):
  // matikan kamera. Nyalakan lagi hanya saat layar scan terlihat kembali.
  @override
  void didPushNext() => unawaited(_stopScanner());

  @override
  void didPopNext() => unawaited(_startScanner());

  Future<void> _requestCamera() async {
    if (!mounted) {
      return;
    }
    setState(() => _camera = _CameraState.checking);
    bool granted;
    try {
      granted = await _permissions.ensureCamera(context);
    } catch (_) {
      granted = false;
    }
    if (!mounted) {
      return;
    }
    setState(
      () => _camera = granted ? _CameraState.granted : _CameraState.denied,
    );
  }

  Future<bool> _ensureNearbyPermissions() async {
    // Dipanggil provider setelah beberapa await; layar bisa sudah hilang.
    if (!mounted) {
      return false;
    }
    return _permissions.ensureP2pPermissions(context);
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handling) {
      return;
    }
    bool sawQr = false;
    for (final Barcode barcode in capture.barcodes) {
      final String? raw = barcode.rawValue;
      if (raw == null) {
        continue;
      }
      sawQr = true;
      final TableQrPayload? qr = TableQrPayload.parse(raw);
      if (qr != null) {
        _handling = true;
        unawaited(_connectToTable(qr));
        return;
      }
    }
    if (sawQr) {
      _noticeInvalidQr();
    }
  }

  void _noticeInvalidQr() {
    if (!mounted) {
      return;
    }
    final DateTime now = DateTime.now();
    final DateTime? last = _lastInvalidNotice;
    if (last != null && now.difference(last) < const Duration(seconds: 3)) {
      return;
    }
    _lastInvalidNotice = now;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'QR ini bukan QR meja OrderMeja. Pindai QR di meja Anda.',
        ),
      ),
    );
  }

  Future<void> _stopScanner() async {
    try {
      await _controller.stop();
    } catch (_) {
      // Kamera mungkin belum menyala; aman diabaikan.
    }
  }

  Future<void> _startScanner() async {
    if (!mounted || _camera != _CameraState.granted) {
      return;
    }
    try {
      await _controller.start();
    } catch (_) {
      // Mulai ulang gagal bila sudah berjalan; aman diabaikan.
    }
  }

  Future<void> _connectToTable(TableQrPayload qr) async {
    try {
      final PelangganProvider provider = context.read<PelangganProvider>();
      final bool? connected = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) {
          return _ConnectDialog(
            title: 'Menghubungkan ke ${tableTitle(qr.tableNumber)}...',
            start: () => provider.connectToTable(
              qr.warungId,
              qr.tableNumber,
              ensurePermissions: _ensureNearbyPermissions,
            ),
            retry: () => provider.retryConnect(
              ensurePermissions: _ensureNearbyPermissions,
            ),
          );
        },
      );
      if (connected == true && mounted) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const CatalogScreen(),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Gagal menghubungkan ke meja. Silakan pindai ulang QR.',
            ),
          ),
        );
      }
    } finally {
      _handling = false; // selalu dilepas agar scanner tidak mati permanen
    }
  }

  Future<void> _resumeLastOrder() async {
    if (_handling) {
      return;
    }
    final ActiveSession? session = context
        .read<PelangganProvider>()
        .savedSession;
    if (session == null) {
      return;
    }
    _handling = true;
    try {
      final PelangganProvider provider = context.read<PelangganProvider>();
      final bool? connected = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) {
          return _ConnectDialog(
            title: 'Menghubungkan ke ${tableTitle(session.tableNumber)}...',
            start: () => provider.resumeSavedSession(
              ensurePermissions: _ensureNearbyPermissions,
            ),
            retry: () => provider.retryConnect(
              ensurePermissions: _ensureNearbyPermissions,
            ),
          );
        },
      );
      if (connected == true && mounted) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const OrderTrackingScreen(),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Gagal melanjutkan pesanan terakhir. Coba lagi.'),
          ),
        );
      }
    } finally {
      _handling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ActiveSession? saved = context
        .select<PelangganProvider, ActiveSession?>(
          (PelangganProvider p) => p.savedSession,
        );
    return Scaffold(
      appBar: AppBar(title: const Text('Pindai QR Meja')),
      body: Column(
        children: <Widget>[
          Expanded(child: _buildCamera()),
          if (saved != null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  key: const Key('resume_order_button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.black,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(60),
                    textStyle: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: _resumeLastOrder,
                  child: Text(
                    'Lanjutkan Pesanan Terakhir (${tableTitle(saved.tableNumber)})',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCamera() {
    switch (_camera) {
      case _CameraState.checking:
        return const Center(child: CircularProgressIndicator());
      case _CameraState.denied:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(Icons.no_photography_outlined, size: 56),
                const SizedBox(height: 12),
                const Text(
                  'Izin kamera diperlukan untuk memindai QR di meja Anda.',
                  key: Key('camera_denied'),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('camera_retry_button'),
                  onPressed: _requestCamera,
                  child: const Text('Izinkan Kamera'),
                ),
              ],
            ),
          ),
        );
      case _CameraState.granted:
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            MobileScanner(controller: _controller, onDetect: _onDetect),
            const IgnorePointer(child: _ScanOverlay()),
            const Positioned(
              left: 24,
              right: 24,
              top: 24,
              child: IgnorePointer(
                child: Text(
                  'Arahkan kamera ke QR di meja Anda',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        );
    }
  }
}

// =============================================================================
// Overlay bingkai
// =============================================================================

class _ScanOverlay extends StatelessWidget {
  const _ScanOverlay();

  @override
  Widget build(BuildContext context) {
    return const SizedBox.expand(
      child: CustomPaint(painter: _OverlayPainter()),
    );
  }
}

/// Meredupkan seluruh layar kecuali bingkai persegi di tengah.
class _OverlayPainter extends CustomPainter {
  const _OverlayPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final double side = (size.shortestSide * 0.68).clamp(180.0, 340.0);
    final Rect frame = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: side,
      height: side,
    );
    final RRect rounded = RRect.fromRectAndRadius(
      frame,
      const Radius.circular(20),
    );
    final Path dim = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRRect(rounded),
    );
    canvas.drawPath(dim, Paint()..color = Colors.black54);
    canvas.drawRRect(
      rounded,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// =============================================================================
// Modal "Menghubungkan ke Meja XX..."
// =============================================================================

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({
    required this.title,
    required this.start,
    required this.retry,
  });

  final String title;
  final Future<bool> Function() start;
  final Future<bool> Function() retry;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  bool _running = true;
  bool _cancelled = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run(widget.start));
  }

  Future<void> _run(Future<bool> Function() action) async {
    bool success;
    try {
      success = await action();
    } catch (_) {
      success = false;
    }
    if (!mounted || _cancelled) {
      return;
    }
    if (success) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _running = false;
      _error =
          context.read<PelangganProvider>().connectError ??
          'Gagal terhubung ke Kasir.';
    });
  }

  void _retry() {
    setState(() {
      _running = true;
      _error = null;
    });
    unawaited(_run(widget.retry));
  }

  Future<void> _cancel() async {
    _cancelled = true;
    final PelangganProvider provider = context.read<PelangganProvider>();
    Navigator.of(context).pop(false);
    await provider.cancelConnect();
  }

  @override
  Widget build(BuildContext context) {
    final ConnectPhase phase = context.select<PelangganProvider, ConnectPhase>(
      (PelangganProvider p) => p.phase,
    );
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(widget.title, key: const Key('connect_title')),
        content: _running
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    phase == ConnectPhase.waitingMenu
                        ? 'Menerima daftar menu dari Kasir...'
                        : 'Mencari Kasir di sekitar Anda...',
                    key: const Key('connect_status'),
                    textAlign: TextAlign.center,
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.error_outline,
                    size: 40,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _error ?? '',
                    key: const Key('connect_error'),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
        actions: <Widget>[
          TextButton(
            key: const Key('connect_cancel'),
            onPressed: _cancel,
            child: const Text('Batal'),
          ),
          if (!_running)
            FilledButton(
              key: const Key('connect_retry'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: _retry,
              child: const Text('Coba Lagi'),
            ),
        ],
      ),
    );
  }
}
