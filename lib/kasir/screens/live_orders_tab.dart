import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/currency_format.dart';
import '../../shared/models/order_item_model.dart';
import '../../shared/models/order_model.dart';
import '../../shared/services/permission_service.dart';
import '../providers/kasir_provider.dart';
import 'image_viewer_screen.dart';

/// Tab "Pesanan": status warung (Switch Buka Warung), Omzet Hari Ini, dan
/// daftar pesanan real-time dengan tombol progres status.
class LiveOrdersTab extends StatefulWidget {
  const LiveOrdersTab({super.key, this.permissionService});

  /// Untuk pengujian; bawaan membuat [PermissionService] sendiri.
  final PermissionService? permissionService;

  @override
  State<LiveOrdersTab> createState() => _LiveOrdersTabState();
}

class _LiveOrdersTabState extends State<LiveOrdersTab> {
  late final PermissionService _permissions =
      widget.permissionService ?? PermissionService();

  Future<bool> _ensureP2pPermissions() async {
    // Dipanggil provider setelah await; tab bisa sudah tidak terpasang.
    if (!mounted) {
      return false;
    }
    return _permissions.ensureP2pPermissions(context);
  }

  Future<void> _toggleWarung(bool open) async {
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    try {
      if (!open) {
        await provider.closeWarung();
        return;
      }
      final WarungOpenResult result = await provider.openWarung(
        ensurePermissions: _ensureP2pPermissions,
      );
      final String? error = provider.p2pError;
      if (result != WarungOpenResult.opened && error != null) {
        messenger.showSnackBar(SnackBar(content: Text(error)));
      }
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Gagal mengubah status warung. Coba lagi.'),
        ),
      );
    }
  }

  Future<void> _advance(OrderModel order) async {
    final KasirProvider provider = context.read<KasirProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    String? error;
    try {
      error = await provider.advanceOrder(order.id);
    } catch (_) {
      error = 'Gagal memperbarui status pesanan. Coba lagi.';
    }
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final KasirProvider provider = context.watch<KasirProvider>();
    final List<OrderModel> orders = provider.displayOrders;
    return Column(
      children: <Widget>[
        _StatusBar(
          isOpen: provider.isWarungOpen,
          isBusy: provider.isOpenBusy,
          clientCount: provider.connectedClientCount,
          error: provider.p2pError,
          onToggle: _toggleWarung,
          onDismissError: provider.clearP2pError,
        ),
        _RevenueCard(revenue: provider.todayRevenue, orderCount: orders.length),
        Expanded(
          child: orders.isEmpty
              ? const _EmptyOrders()
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  itemCount: orders.length,
                  itemBuilder: (BuildContext context, int index) {
                    final OrderModel order = orders[index];
                    return _OrderCard(
                      key: ValueKey<String>(order.id),
                      order: order,
                      isBusy: provider.isOrderBusy(order.id),
                      onAdvance: () => _advance(order),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// =============================================================================
// Status bar
// =============================================================================

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.isOpen,
    required this.isBusy,
    required this.clientCount,
    required this.error,
    required this.onToggle,
    required this.onDismissError,
  });

  final bool isOpen;
  final bool isBusy;
  final int clientCount;
  final String? error;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDismissError;

  @override
  Widget build(BuildContext context) {
    final Color background = isOpen
        ? Colors.green.shade700
        : Colors.grey.shade600;
    const TextStyle onColor = TextStyle(color: Colors.white);
    return Material(
      key: const Key('status_bar'),
      color: background,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  isOpen
                      ? Icons.storefront
                      : Icons.store_mall_directory_outlined,
                  color: Colors.white,
                  size: 32,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        isOpen ? 'WARUNG BUKA' : 'WARUNG TUTUP',
                        key: const Key('status_title'),
                        style: onColor.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        isOpen
                            ? '$clientCount pelanggan terhubung'
                            : 'Nyalakan agar pelanggan bisa memesan',
                        key: const Key('status_subtitle'),
                        style: onColor,
                      ),
                    ],
                  ),
                ),
                if (isBusy)
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                else
                  Switch(
                    key: const Key('warung_switch'),
                    value: isOpen,
                    onChanged: onToggle,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                const Icon(
                  Icons.screen_lock_portrait,
                  color: Colors.white,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Biarkan layar Kasir menyala dan app tetap terbuka',
                    key: const Key('screen_warning'),
                    style: onColor.copyWith(fontSize: 13),
                  ),
                ),
              ],
            ),
            if (error != null) ...<Widget>[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        error!,
                        key: const Key('status_error'),
                        style: onColor.copyWith(fontSize: 13),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Tutup pesan',
                      icon: const Icon(
                        Icons.close,
                        color: Colors.white,
                        size: 18,
                      ),
                      onPressed: onDismissError,
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// Omzet Hari Ini
// =============================================================================

class _RevenueCard extends StatelessWidget {
  const _RevenueCard({required this.revenue, required this.orderCount});

  final int revenue;
  final int orderCount;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.payments_outlined,
              size: 36,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text('Omzet Hari Ini'),
                  Text(
                    formatRupiah(revenue),
                    key: const Key('revenue_value'),
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            Text('$orderCount pesanan', key: const Key('order_count')),
          ],
        ),
      ),
    );
  }
}

class _EmptyOrders extends StatelessWidget {
  const _EmptyOrders();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Belum ada pesanan hari ini.\nPesanan pelanggan akan muncul di sini.',
          key: Key('empty_orders'),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

// =============================================================================
// Kartu pesanan
// =============================================================================

class _OrderCard extends StatelessWidget {
  const _OrderCard({
    super.key,
    required this.order,
    required this.isBusy,
    required this.onAdvance,
  });

  final OrderModel order;
  final bool isBusy;
  final VoidCallback onAdvance;

  /// Label tombol progresif; null bila pesanan sudah selesai.
  static String? actionLabel(String status) {
    switch (status) {
      case OrderStatus.pending:
        return 'Konfirmasi & Masak';
      case OrderStatus.cooking:
        return 'Siap Diantar';
      case OrderStatus.ready:
        return 'Selesai';
      default:
        return null;
    }
  }

  static String _time(DateTime value) {
    final DateTime local = value.toLocal();
    final String hh = local.hour.toString().padLeft(2, '0');
    final String mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool isQris = order.paymentMethod == PaymentMethod.qris;
    final String? proofPath = order.paymentProofPath;
    final String? label = actionLabel(order.status);
    return Card(
      key: Key('order_card_${order.id}'),
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Meja ${order.tableNumber}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Text(_time(order.createdAt)),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: <Widget>[
                _Badge(
                  key: Key('status_${order.id}'),
                  text: OrderStatus.label(order.status),
                  color: theme.colorScheme.primary,
                ),
                if (isQris)
                  _Badge(
                    key: Key('qris_badge_${order.id}'),
                    text: 'QRIS (Konfirmasi)',
                    color: Colors.orange.shade800,
                  )
                else
                  _Badge(text: 'Tunai', color: Colors.blueGrey.shade600),
              ],
            ),
            const SizedBox(height: 10),
            for (final OrderItemModel item in order.items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  item.notes.isEmpty
                      ? '${item.qty}x ${item.menuName}'
                      : '${item.qty}x ${item.menuName}  (${item.notes})',
                ),
              ),
            const Divider(height: 20),
            Row(
              children: <Widget>[
                if (isQris && proofPath != null) ...<Widget>[
                  _ProofThumbnail(orderId: order.id, path: proofPath),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    formatRupiah(order.totalAmount),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (label != null)
                  // AppTheme memberi FilledButton lebar minimum tak hingga; di dalam
                  // Row itu memicu error layout, jadi ditimpa untuk tombol ini.
                  FilledButton(
                    key: Key('advance_${order.id}'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 44),
                    ),
                    onPressed: isBusy ? null : onAdvance,
                    child: Text(label),
                  )
                else
                  const Icon(Icons.check_circle, color: Colors.green),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({super.key, required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

// =============================================================================
// Bukti pembayaran
// =============================================================================

class _ProofThumbnail extends StatelessWidget {
  const _ProofThumbnail({required this.orderId, required this.path});

  final String orderId;
  final String path;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: Key('proof_thumb_$orderId'),
      onTap: () => ImageViewerScreen.open(context, path, 'Bukti Pembayaran'),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.file(
          File(path),
          width: 64,
          height: 64,
          fit: BoxFit.cover,
          cacheWidth: 192,
          errorBuilder:
              (BuildContext context, Object error, StackTrace? stack) {
                return const SizedBox(
                  width: 64,
                  height: 64,
                  child: Icon(Icons.broken_image_outlined),
                );
              },
        ),
      ),
    );
  }
}
