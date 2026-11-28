import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/currency_format.dart';
import '../../shared/models/order_model.dart';
import '../../shared/services/permission_service.dart';
import '../data/cart.dart';
import '../data/proof_compressor.dart';
import '../providers/pelanggan_provider.dart';
import 'order_tracking_screen.dart';

/// Ringkasan pesanan, pilihan pembayaran (Tunai atau QRIS), dan pengiriman
/// pesanan ke dapur.
class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({super.key, this.permissionService, this.imagePicker});

  /// Untuk pengujian; bawaan membuat [PermissionService] sendiri.
  final PermissionService? permissionService;

  /// Untuk pengujian; bawaan membuat [ImagePicker] sendiri.
  final ImagePicker? imagePicker;

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  late final PermissionService _permissions =
      widget.permissionService ?? PermissionService();
  late final ImagePicker _picker = widget.imagePicker ?? ImagePicker();
  String _payment = PaymentMethod.cash;
  String? _proofPath;
  int? _proofBytes;
  String? _proofError;
  bool _preparing = false;

  Future<ImageSource?> _chooseSource() {
    return showModalBottomSheet<ImageSource>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                key: const Key('proof_source_camera'),
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Ambil Foto dengan Kamera'),
                onTap: () => Navigator.of(sheetContext).pop(ImageSource.camera),
              ),
              ListTile(
                key: const Key('proof_source_gallery'),
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Pilih dari Galeri (tangkapan layar)'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(ImageSource.gallery),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _pickProof() async {
    final PelangganProvider provider = context.read<PelangganProvider>();
    final ImageSource? source = await _chooseSource();
    if (source == null || !mounted) {
      return;
    }
    if (source == ImageSource.camera) {
      final bool granted = await _permissions.ensureCamera(context);
      if (!granted || !mounted) {
        return;
      }
    }
    final String? picked;
    try {
      final file = await _picker.pickImage(
        source: source,
        maxWidth: 2400,
        maxHeight: 2400,
      );
      picked = file?.path;
    } catch (e) {
      if (mounted) {
        setState(() => _proofError = 'Gagal membuka kamera atau galeri.');
      }
      return;
    }
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _preparing = true;
      _proofError = null;
    });
    try {
      final String compressed = await provider.prepareProof(picked);
      final int bytes = await File(compressed).length();
      final String? previous = _proofPath;
      if (!mounted) {
        await _deleteQuietly(compressed); // jangan tinggalkan file sementara
        return;
      }
      setState(() {
        _proofPath = compressed;
        _proofBytes = bytes;
        _preparing = false;
      });
      await _deleteQuietly(previous);
    } on ProofCompressionException catch (e) {
      if (mounted) {
        setState(() {
          _preparing = false;
          _proofError = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _preparing = false;
          _proofError = 'Foto tidak dapat diproses. Coba ambil ulang atau pilih foto lain.';
        });
      }
    }
  }

  Future<void> _deleteQuietly(String? path) async {
    if (path == null) {
      return;
    }
    try {
      final File file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // File sementara; kegagalan menghapus tidak kritis.
    }
  }

  Future<void> _submit() async {
    final PelangganProvider provider = context.read<PelangganProvider>();
    final NavigatorState navigator = Navigator.of(context);
    final bool isQris = _payment == PaymentMethod.qris;
    final String? proof = isQris ? _proofPath : null;
    final SubmitResult result = await provider.submitOrder(
      paymentMethod: _payment,
      proofPath: proof,
    );
    if (result == SubmitResult.accepted) {
      await _deleteQuietly(proof);
      if (!mounted) {
        return;
      }
      // Tracking menjadi layar teratas; kembali dari sini ke layar scan.
      unawaited(
        navigator.pushAndRemoveUntil(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const OrderTrackingScreen(),
          ),
          (Route<dynamic> route) => route.isFirst,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    final Cart cart = provider.cart;
    final ThemeData theme = Theme.of(context);
    final bool sending = provider.submitPhase == SubmitPhase.sending;
    final bool isQris = _payment == PaymentMethod.qris;
    final String? qrisPath = provider.qrisPath;
    final bool qrisReady = !isQris || (qrisPath != null && _proofPath != null);
    final bool canSubmit =
        !sending &&
        !_preparing &&
        !cart.isEmpty &&
        !cart.hasBlockedLines &&
        qrisReady;
    final bool retry =
        provider.canRetrySubmit && provider.submitPhase == SubmitPhase.failed;

    return PopScope(
      canPop: !sending,
      child: Scaffold(
        appBar: AppBar(title: const Text('Checkout')),
        body: Stack(
          children: <Widget>[
            ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                _Summary(cart: cart),
                const SizedBox(height: 16),
                Text(
                  'Cara Pembayaran',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  key: const Key('payment_selector'),
                  segments: const <ButtonSegment<String>>[
                    ButtonSegment<String>(
                      value: PaymentMethod.cash,
                      icon: Icon(Icons.payments_outlined),
                      label: Text('Tunai (Bayar di Kasir)'),
                    ),
                    ButtonSegment<String>(
                      value: PaymentMethod.qris,
                      icon: Icon(Icons.qr_code_2),
                      label: Text('QRIS'),
                    ),
                  ],
                  selected: <String>{_payment},
                  onSelectionChanged: sending
                      ? null
                      : (Set<String> selection) =>
                            setState(() => _payment = selection.first),
                ),
                const SizedBox(height: 16),
                if (isQris)
                  _QrisSection(
                    qrisPath: qrisPath,
                    total: cart.totalAmount,
                    proofPath: _proofPath,
                    proofBytes: _proofBytes,
                    proofError: _proofError,
                    preparing: _preparing,
                    onPickProof: sending ? null : _pickProof,
                  )
                else
                  Card(
                    key: const Key('cash_info'),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const Text('Total yang dibayar di Kasir'),
                          Text(
                            formatRupiah(cart.totalAmount),
                            key: const Key('cash_total'),
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Bayar langsung ke Kasir setelah pesanan dikirim.',
                          ),
                        ],
                      ),
                    ),
                  ),
                if (provider.submitError != null) ...<Widget>[
                  const SizedBox(height: 16),
                  Container(
                    key: const Key('submit_error'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      provider.submitError!,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                FilledButton(
                  key: const Key('submit_order_button'),
                  onPressed: canSubmit ? _submit : null,
                  child: Text(
                    retry ? 'Kirim Ulang Pesanan' : 'Kirim Pesanan ke Dapur',
                  ),
                ),
              ],
            ),
            if (sending)
              const Positioned.fill(
                child: ColoredBox(
                  color: Colors.black45,
                  child: Center(
                    child: Card(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            CircularProgressIndicator(),
                            SizedBox(height: 16),
                            Text(
                              'Mengirim pesanan ke dapur...',
                              key: Key('sending_label'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.cart});

  final Cart cart;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final PelangganProvider provider = context.read<PelangganProvider>();
    return Card(
      key: const Key('order_summary'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Ringkasan Pesanan',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            if (cart.isEmpty)
              const Text('Keranjang kosong.', key: Key('summary_empty')),
            for (final CartLine line in cart.lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text('${line.qty}x ${line.menu.name}'),
                          if (line.notes.isNotEmpty)
                            Text(
                              'Catatan: ${line.notes}',
                              style: const TextStyle(
                                fontSize: 12,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          if (line.isBlocked)
                            Text(
                              line.missing
                                  ? 'Menu ini sudah tidak tersedia.'
                                  : 'Menu ini sedang habis.',
                              key: Key('blocked_${line.menu.id}'),
                              style: TextStyle(
                                color: theme.colorScheme.error,
                                fontSize: 12,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(formatRupiah(line.subtotal)),
                    if (line.isBlocked)
                      IconButton(
                        key: Key('remove_line_${line.menu.id}'),
                        tooltip: 'Hapus dari keranjang',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => provider.removeCartLine(line.menu.id),
                      ),
                  ],
                ),
              ),
            const Divider(),
            Row(
              children: <Widget>[
                Expanded(child: Text('Total (${cart.totalItems} item)')),
                Text(
                  formatRupiah(cart.totalAmount),
                  key: const Key('summary_total'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _QrisSection extends StatelessWidget {
  const _QrisSection({
    required this.qrisPath,
    required this.total,
    required this.proofPath,
    required this.proofBytes,
    required this.proofError,
    required this.preparing,
    required this.onPickProof,
  });

  final String? qrisPath;
  final int total;
  final String? proofPath;
  final int? proofBytes;
  final String? proofError;
  final bool preparing;
  final VoidCallback? onPickProof;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? qris = qrisPath;
    final String? proof = proofPath;
    return Column(
      key: const Key('qris_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: <Widget>[
                const Text('Total Tagihan'),
                Text(
                  formatRupiah(total),
                  key: const Key('qris_total'),
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                if (qris == null)
                  Container(
                    key: const Key('qris_missing'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Gambar QRIS belum diterima dari Kasir. Minta Kasir mengunggah '
                      'QRIS, atau pilih pembayaran Tunai.',
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  )
                else ...<Widget>[
                  GestureDetector(
                    key: const Key('qris_image'),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (BuildContext dialogContext) =>
                          _ZoomDialog(path: qris),
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 340),
                      child: Image.file(
                        File(qris),
                        fit: BoxFit.contain,
                        errorBuilder:
                            (
                              BuildContext context,
                              Object error,
                              StackTrace? stack,
                            ) => const Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'Gambar QRIS tidak dapat ditampilkan.',
                              ),
                            ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Pindai QRIS di atas dengan aplikasi bank/e-wallet Anda, bayar sesuai '
                    'total, lalu kembali ke sini dan unggah bukti pembayaran. Ketuk gambar '
                    'untuk memperbesar.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('pick_proof_button'),
          onPressed: preparing ? null : onPickProof,
          icon: preparing
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.add_a_photo_outlined),
          label: Text(
            proof == null
                ? 'Ambil Foto / Pilih Bukti Bayar'
                : 'Ganti Bukti Bayar',
          ),
        ),
        if (proof != null) ...<Widget>[
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.file(
                  File(proof),
                  key: const Key('proof_preview'),
                  width: 64,
                  height: 64,
                  fit: BoxFit.cover,
                  errorBuilder:
                      (BuildContext context, Object error, StackTrace? stack) =>
                          const SizedBox(
                            width: 64,
                            height: 64,
                            child: Icon(Icons.broken_image_outlined),
                          ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Bukti siap dikirim (${((proofBytes ?? 0) / 1024).ceil()} KB)',
                  key: const Key('proof_ready'),
                ),
              ),
            ],
          ),
        ],
        if (proofError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            proofError!,
            key: const Key('proof_error'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        if (proof == null && qris != null && !preparing)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Bukti pembayaran wajib dilampirkan sebelum pesanan dikirim.',
              key: Key('proof_required'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13),
            ),
          ),
      ],
    );
  }
}

class _ZoomDialog extends StatelessWidget {
  const _ZoomDialog({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 6,
              child: Center(child: Image.file(File(path), fit: BoxFit.contain)),
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              child: IconButton.filled(
                tooltip: 'Tutup',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
