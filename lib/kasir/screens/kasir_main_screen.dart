import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/kasir_provider.dart';
import 'live_orders_tab.dart';
import 'menu_crud_tab.dart';
import 'qr_generator_tab.dart';
import 'tutup_buku_tab.dart';

/// Layar utama Kasir setelah login: 4 tab (Pesanan, Menu, QR Meja, Tutup Buku).
class KasirMainScreen extends StatefulWidget {
  const KasirMainScreen({super.key});

  @override
  State<KasirMainScreen> createState() => _KasirMainScreenState();
}

class _KasirMainScreenState extends State<KasirMainScreen> {
  static const int _tutupBukuIndex = 3;

  int _index = 0;

  static const List<Widget> _tabs = <Widget>[
    LiveOrdersTab(),
    MenuCrudTab(),
    QrGeneratorTab(),
    TutupBukuTab(),
  ];

  void _onTabSelected(int index) {
    setState(() => _index = index);
    if (index == _tutupBukuIndex) {
      // Muat ulang ringkasan setiap kali tab dibuka.
      context.read<KasirProvider>().refreshClosing();
    }
  }

  Future<void> _confirmLock() async {
    final KasirProvider provider = context.read<KasirProvider>();
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('Kunci Aplikasi?'),
          content: const Text('Anda perlu memasukkan PIN lagi untuk membuka.'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Kunci'),
            ),
          ],
        );
      },
    );
    if (confirmed ?? false) {
      provider.logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    final String name =
        context.select<KasirProvider, String?>(
          (KasirProvider p) => p.warungName,
        ) ??
        'OrderMeja Kasir';
    return Scaffold(
      appBar: AppBar(
        title: Text(name),
        actions: <Widget>[
          IconButton(
            key: const Key('lock_button'),
            tooltip: 'Kunci aplikasi',
            icon: const Icon(Icons.lock_outline),
            onPressed: _confirmLock,
          ),
        ],
      ),
      body: IndexedStack(index: _index, children: _tabs),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        type: BottomNavigationBarType.fixed,
        onTap: _onTabSelected,
        items: const <BottomNavigationBarItem>[
          BottomNavigationBarItem(
            icon: Icon(Icons.receipt_long),
            label: 'Pesanan',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.restaurant_menu),
            label: 'Menu',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.qr_code_2),
            label: 'QR Meja',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.account_balance_wallet),
            label: 'Tutup Buku',
          ),
        ],
      ),
    );
  }
}
