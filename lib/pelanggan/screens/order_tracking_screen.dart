import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/currency_format.dart';
import '../../shared/models/order_item_model.dart';
import '../../shared/services/nearby_p2p_service.dart';
import '../data/order_messages.dart';
import '../providers/pelanggan_provider.dart';
import 'catalog_screen.dart';

/// Pelacakan pesanan real-time. Saat aplikasi kembali dari aplikasi lain
/// (mis. MBanking / E-Wallet), koneksi P2P disambung ulang ke warung_id dan
/// RECONNECT_SESSION dikirim agar status terbaru diambil dari Kasir.
class OrderTrackingScreen extends StatefulWidget {
  const OrderTrackingScreen({super.key});

  @override
  State<OrderTrackingScreen> createState() => _OrderTrackingScreenState();
}

class _OrderTrackingScreenState extends State<OrderTrackingScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<PelangganProvider>().onAppResumed();
    }
  }

  Future<void> _forget() async {
    final PelangganProvider provider = context.read<PelangganProvider>();
    final NavigatorState navigator = Navigator.of(context);
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('Lupakan pesanan ini?'),
          content: const Text(
            'Pelacakan pesanan dihentikan di HP ini. Pesanan di Kasir tidak '
            'dibatalkan.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            TextButton(
              key: const Key('forget_confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Lupakan'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) {
      return;
    }
    await provider.forgetSession();
    navigator.popUntil((Route<dynamic> route) => route.isFirst);
  }

  void _orderAgain() {
    final PelangganProvider provider = context.read<PelangganProvider>();
    final NavigatorState navigator = Navigator.of(context);
    final bool canOrder = provider.isConnected && provider.menus.isNotEmpty;
    provider.finishOrder();
    if (canOrder) {
      navigator.pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (BuildContext context) => const CatalogScreen()),
        (Route<dynamic> route) => route.isFirst,
      );
    } else {
      navigator.popUntil((Route<dynamic> route) => route.isFirst);
    }
  }

  void _done() {
    context.read<PelangganProvider>().finishOrder();
    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    final ActiveOrder? order = provider.activeOrder;
    if (order == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Status Pesanan')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(Icons.info_outline, size: 48),
                const SizedBox(height: 12),
                const Text(
                  'Pesanan tidak ditemukan. Mungkin sudah selesai atau tidak lagi '
                  'dikenal oleh Kasir.',
                  key: Key('order_missing'),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  key: const Key('missing_back'),
                  onPressed: () => Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst),
                  child: const Text('Kembali ke Awal'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final ThemeData theme = Theme.of(context);
    final int currentIndex = orderSteps.indexOf(order.status);
    return Scaffold(
      appBar: AppBar(
        title: Text('Status Pesanan  \u2022  ${tableBadge(order.tableNumber)}'),
        actions: <Widget>[
          if (!order.isCompleted)
            IconButton(
              key: const Key('forget_button'),
              tooltip: 'Lupakan pesanan ini',
              icon: const Icon(Icons.delete_outline),
              onPressed: _forget,
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          const _LinkBanner(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          tableTitle(order.tableNumber),
                          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        Text(
                          'No. pesanan: ${order.orderId.length > 8 ? order.orderId.substring(0, 8) : order.orderId}',
                          key: const Key('order_id_label'),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          formatRupiah(order.totalAmount),
                          key: const Key('order_total'),
                          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        if (order.paymentMethod != null)
                          Text(order.isQris ? 'Pembayaran: QRIS' : 'Pembayaran: Tunai di Kasir'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                for (int i = 0; i < orderSteps.length; i++)
                  _StepRow(
                    key: Key('step_${orderSteps[i]}'),
                    title: stepTitle(orderSteps[i]),
                    description: stepDescription(orderSteps[i], isQris: order.isQris),
                    state: i < currentIndex
                        ? _StepState.done
                        : (i == currentIndex ? _StepState.current : _StepState.upcoming),
                    isLast: i == orderSteps.length - 1,
                  ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Pesanan Anda',
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        for (final OrderItemModel item in order.items)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(
                              item.notes.isEmpty
                                  ? '${item.qty}x ${item.menuName}'
                                  : '${item.qty}x ${item.menuName}  (${item.notes})',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (order.isCompleted) ...<Widget>[
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('order_again_button'),
                    onPressed: _orderAgain,
                    child: const Text('Pesan Lagi'),
                  ),
                  TextButton(
                    key: const Key('done_button'),
                    onPressed: _done,
                    child: const Text('Selesai'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkBanner extends StatelessWidget {
  const _LinkBanner();

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    final P2pClientState state = provider.linkState;
    if (provider.activeOrder?.isCompleted ?? false) {
      return const SizedBox.shrink();
    }
    final Color color;
    final String text;
    switch (state) {
      case P2pClientState.connected:
        color = Colors.green.shade700;
        text = 'Terhubung ke Kasir';
        break;
      case P2pClientState.searching:
      case P2pClientState.connecting:
      case P2pClientState.reconnecting:
        color = Colors.orange.shade800;
        text = 'Menyambung ulang ke Kasir...';
        break;
      case P2pClientState.idle:
      case P2pClientState.failed:
        color = Colors.red.shade700;
        text = 'Tidak terhubung ke Kasir. Status mungkin belum terbaru.';
        break;
    }
    final bool offline = state == P2pClientState.idle || state == P2pClientState.failed;
    return Material(
      key: const Key('link_banner'),
      color: color,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(child: Text(text, style: const TextStyle(color: Colors.white))),
            if (offline)
              TextButton(
                key: const Key('link_retry'),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                onPressed: provider.onAppResumed,
                child: const Text('Sambung Ulang'),
              ),
          ],
        ),
      ),
    );
  }
}

enum _StepState { done, current, upcoming }

class _StepRow extends StatelessWidget {
  const _StepRow({
    super.key,
    required this.title,
    required this.description,
    required this.state,
    required this.isLast,
  });

  final String title;
  final String description;
  final _StepState state;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool upcoming = state == _StepState.upcoming;
    final Color color = upcoming
        ? theme.disabledColor
        : (state == _StepState.done ? Colors.green.shade700 : theme.colorScheme.primary);
    final IconData icon = state == _StepState.done
        ? Icons.check_circle
        : (state == _StepState.current ? Icons.radio_button_checked : Icons.radio_button_unchecked);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: 36,
            child: Column(
              children: <Widget>[
                Icon(icon, color: color, size: 28),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      color: state == _StepState.done ? Colors.green.shade700 : theme.disabledColor,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: state == _StepState.current ? FontWeight.bold : FontWeight.w500,
                      color: upcoming ? theme.disabledColor : null,
                    ),
                  ),
                  if (state == _StepState.current)
                    Text(description, style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
