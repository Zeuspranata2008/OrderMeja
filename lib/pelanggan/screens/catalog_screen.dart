import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../shared/constants/currency_format.dart';
import '../../shared/models/menu_model.dart';
import '../../shared/services/nearby_p2p_service.dart';
import '../../shared/services/permission_service.dart';
import '../data/cart.dart';
import '../data/order_messages.dart';
import '../providers/pelanggan_provider.dart';
import 'checkout_screen.dart';
import 'order_tracking_screen.dart';

/// Ikon untuk kategori menu (menu tidak memakai foto).
IconData categoryIconFor(String category) {
  final String c = category.toLowerCase();
  bool has(List<String> words) => words.any(c.contains);
  if (has(<String>[
    'minum',
    'drink',
    'kopi',
    'coffee',
    'teh',
    'jus',
    'juice',
  ])) {
    return Icons.local_cafe_outlined;
  }
  if (has(<String>['snack', 'camil', 'gorengan', 'kudap', 'cemilan'])) {
    return Icons.cookie_outlined;
  }
  if (has(<String>['dessert', 'manis', 'es ', 'ice'])) {
    return Icons.icecream_outlined;
  }
  if (has(<String>['sup', 'soto', 'bakso', 'mie', 'ramen'])) {
    return Icons.ramen_dining_outlined;
  }
  if (has(<String>['makan', 'nasi', 'utama', 'main'])) {
    return Icons.restaurant_outlined;
  }
  return Icons.restaurant_menu_outlined;
}

/// Daftar menu untuk dipesan, dengan floating bar keranjang di bawah.
class CatalogScreen extends StatelessWidget {
  const CatalogScreen({super.key});

  Future<void> _confirmLeave(BuildContext context) async {
    final PelangganProvider provider = context.read<PelangganProvider>();
    final NavigatorState navigator = Navigator.of(context);
    final bool hasCart = !provider.cart.isEmpty;
    if (hasCart) {
      final bool? leave = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            title: const Text('Keluar dari meja?'),
            content: const Text('Keranjang Anda akan dikosongkan.'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Tetap di Sini'),
              ),
              TextButton(
                key: const Key('leave_confirm'),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Keluar'),
              ),
            ],
          );
        },
      );
      if (leave != true) {
        return;
      }
    }
    await provider.leaveTable();
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    final String table = provider.tableNumber ?? '';
    final Map<String, List<MenuModel>> byCategory = <String, List<MenuModel>>{};
    for (final MenuModel menu in provider.menus) {
      byCategory.putIfAbsent(menu.category, () => <MenuModel>[]).add(menu);
    }
    final List<String> categories = byCategory.keys.toList()
      ..sort(
        (String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()),
      );
    for (final List<MenuModel> list in byCategory.values) {
      list.sort(
        (MenuModel a, MenuModel b) =>
            a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) {
          _confirmLeave(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            provider.warungName.isEmpty ? 'OrderMeja' : provider.warungName,
            key: const Key('catalog_title'),
          ),
          actions: <Widget>[
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Chip(
                key: const Key('table_badge'),
                avatar: const Icon(Icons.table_restaurant_outlined, size: 18),
                label: Text(
                  tableBadge(table),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: <Widget>[
            const _ConnectionBanner(),
            const _ActiveOrderBanner(),
            Expanded(
              child: provider.menus.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'Belum ada menu yang tersedia.',
                          key: Key('catalog_empty'),
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      children: <Widget>[
                        for (final String category in categories) ...<Widget>[
                          _CategoryHeader(category: category),
                          for (final MenuModel menu in byCategory[category]!)
                            _MenuTile(
                              key: ValueKey<String>(menu.id),
                              menu: menu,
                            ),
                        ],
                      ],
                    ),
            ),
            if (!provider.cart.isEmpty) const _CartBar(),
          ],
        ),
      ),
    );
  }
}

class _CategoryHeader extends StatelessWidget {
  const _CategoryHeader({required this.category});

  final String category;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
      child: Row(
        children: <Widget>[
          Icon(categoryIconFor(category), color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            category,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionBanner extends StatelessWidget {
  const _ConnectionBanner();

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    if (provider.isConnected) {
      return const SizedBox.shrink();
    }
    final bool failed =
        provider.linkState == P2pClientState.failed ||
        provider.linkState == P2pClientState.idle;
    return Material(
      key: const Key('connection_banner'),
      color: failed ? Colors.red.shade700 : Colors.orange.shade800,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                failed
                    ? 'Terputus dari Kasir. Pesanan tidak dapat dikirim.'
                    : 'Menyambung ulang ke Kasir...',
                style: const TextStyle(color: Colors.white),
              ),
            ),
            if (failed)
              TextButton(
                key: const Key('banner_retry'),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                onPressed: () => provider.retryConnect(
                  ensurePermissions: () async {
                    if (!context.mounted) {
                      return false;
                    }
                    return PermissionService().ensureP2pPermissions(context);
                  },
                ),
                child: const Text('Sambung Ulang'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ActiveOrderBanner extends StatelessWidget {
  const _ActiveOrderBanner();

  @override
  Widget build(BuildContext context) {
    final ActiveOrder? order = context.select<PelangganProvider, ActiveOrder?>(
      (PelangganProvider p) => p.activeOrder,
    );
    if (order == null) {
      return const SizedBox.shrink();
    }
    return Card(
      key: const Key('active_order_banner'),
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: ListTile(
        leading: const Icon(Icons.receipt_long_outlined),
        title: Text(stepTitle(order.status)),
        subtitle: const Text('Pesanan Anda sebelumnya'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const OrderTrackingScreen(),
          ),
        ),
      ),
    );
  }
}

class _MenuTile extends StatelessWidget {
  const _MenuTile({super.key, required this.menu});

  final MenuModel menu;

  Future<void> _editNotes(BuildContext context) async {
    final PelangganProvider provider = context.read<PelangganProvider>();
    final String? result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return _NotesSheet(
          menuName: menu.name,
          initial: provider.cart.notesOf(menu.id),
        );
      },
    );
    if (result != null) {
      provider.setNotes(menu.id, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    final ThemeData theme = Theme.of(context);
    final int qty = provider.cart.qtyOf(menu.id);
    final String notes = provider.cart.notesOf(menu.id);
    final bool available = menu.isAvailable;
    final Color? dim = available ? null : theme.disabledColor;

    final Widget controls;
    if (qty == 0) {
      controls = available
          ? IconButton.filled(
              key: Key('add_${menu.id}'),
              tooltip: 'Tambah',
              onPressed: () => provider.addToCart(menu),
              icon: const Icon(Icons.add),
            )
          : Chip(key: Key('soldout_${menu.id}'), label: const Text('Habis'));
    } else {
      controls = Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton.outlined(
            key: Key('remove_${menu.id}'),
            tooltip: 'Kurangi',
            onPressed: () => provider.removeFromCart(menu.id),
            icon: const Icon(Icons.remove),
          ),
          SizedBox(
            width: 32,
            child: Text(
              '$qty',
              key: Key('qty_${menu.id}'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          IconButton.filled(
            key: Key('add_${menu.id}'),
            tooltip: 'Tambah',
            onPressed: available && qty < Cart.maxQtyPerItem
                ? () => provider.addToCart(menu)
                : null,
            icon: const Icon(Icons.add),
          ),
        ],
      );
    }

    return Card(
      key: Key('menu_card_${menu.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: <Widget>[
            CircleAvatar(
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Icon(
                categoryIconFor(menu.category),
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    menu.name,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: dim,
                    ),
                  ),
                  Text(formatRupiah(menu.price), style: TextStyle(color: dim)),
                  if (!available && qty > 0)
                    Text(
                      'Sedang habis. Kurangi hingga 0 untuk menghapus.',
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  if (qty > 0)
                    InkWell(
                      key: Key('notes_${menu.id}'),
                      onTap: () => _editNotes(context),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: <Widget>[
                            const Icon(Icons.edit_note, size: 18),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                notes.isEmpty ? 'Tambah catatan' : notes,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontStyle: notes.isEmpty
                                      ? FontStyle.normal
                                      : FontStyle.italic,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            controls,
          ],
        ),
      ),
    );
  }
}

class _NotesSheet extends StatefulWidget {
  const _NotesSheet({required this.menuName, required this.initial});

  final String menuName;
  final String initial;

  @override
  State<_NotesSheet> createState() => _NotesSheetState();
}

class _NotesSheetState extends State<_NotesSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Catatan untuk ${widget.menuName}',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('notes_field'),
              controller: _controller,
              autofocus: true,
              maxLength: Cart.maxNotesLength,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'mis. tidak pedas, tanpa bawang',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('notes_save'),
              onPressed: () => Navigator.of(context).pop(_controller.text),
              child: const Text('Simpan Catatan'),
            ),
            TextButton(
              key: const Key('notes_clear'),
              onPressed: () => Navigator.of(context).pop(''),
              child: const Text('Hapus Catatan'),
            ),
          ],
        ),
      ),
    );
  }
}

class _CartBar extends StatelessWidget {
  const _CartBar();

  @override
  Widget build(BuildContext context) {
    final PelangganProvider provider = context.watch<PelangganProvider>();
    final Cart cart = provider.cart;
    final ThemeData theme = Theme.of(context);
    return Material(
      key: const Key('cart_bar'),
      elevation: 12,
      color: theme.colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (cart.hasBlockedLines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Ada menu habis di keranjang. Hapus dulu sebelum checkout.',
                    key: const Key('cart_blocked_warning'),
                    style: TextStyle(
                      color: theme.colorScheme.error,
                      fontSize: 13,
                    ),
                  ),
                ),
              Row(
                children: <Widget>[
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${cart.totalItems} item',
                        key: const Key('cart_items'),
                      ),
                      Text(
                        formatRupiah(cart.totalAmount),
                        key: const Key('cart_total'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: FilledButton(
                      key: const Key('checkout_button'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (BuildContext context) =>
                              const CheckoutScreen(),
                        ),
                      ),
                      child: const Text('Lihat Keranjang / Checkout'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
