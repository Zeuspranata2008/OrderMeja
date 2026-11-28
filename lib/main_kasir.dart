import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'kasir/data/database_helper.dart';
import 'kasir/data/pin_attempt_store.dart';
import 'kasir/providers/kasir_provider.dart';
import 'kasir/screens/kasir_login_screen.dart';
import 'kasir/screens/kasir_main_screen.dart';
import 'shared/constants/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('id_ID');
  runApp(const KasirApp());
}

class KasirApp extends StatelessWidget {
  const KasirApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<DatabaseHelper>(
          create: (BuildContext context) => DatabaseHelper(),
          dispose: (BuildContext context, DatabaseHelper database) =>
              database.close(),
        ),
        ChangeNotifierProvider<KasirProvider>(
          create: (BuildContext context) => KasirProvider(
            database: context.read<DatabaseHelper>(),
            pinStore: const SharedPrefsPinAttemptStore(),
          )..initialize(),
        ),
      ],
      child: MaterialApp(
        title: 'OrderMeja Kasir',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.kasir,
        home: const _KasirRoot(),
      ),
    );
  }
}

/// Memilih layar: login/setup bila belum masuk, layar utama bila sudah.
class _KasirRoot extends StatelessWidget {
  const _KasirRoot();

  @override
  Widget build(BuildContext context) {
    final bool loggedIn = context.select<KasirProvider, bool>(
      (KasirProvider provider) => provider.isLoggedIn,
    );
    return loggedIn ? const KasirMainScreen() : const KasirLoginScreen();
  }
}
