import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'pelanggan/providers/pelanggan_provider.dart';
import 'pelanggan/screens/scan_qr_screen.dart';
import 'shared/constants/app_theme.dart';
import 'shared/services/nearby_p2p_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('id_ID');
  runApp(const PelangganApp());
}

class PelangganApp extends StatelessWidget {
  const PelangganApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<PelangganProvider>(
      create: (BuildContext context) => PelangganProvider(
        // Batas 12 detik mencari Kasir sesuai spec.
        service: NearbyP2PService(discoveryTimeout: const Duration(seconds: 12)),
      )..init(),
      child: MaterialApp(
        title: 'OrderMeja',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.pelanggan,
        navigatorObservers: <NavigatorObserver>[scanRouteObserver],
        home: const ScanQrScreen(),
      ),
    );
  }
}
