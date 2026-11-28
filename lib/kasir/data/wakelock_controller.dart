import 'package:wakelock_plus/wakelock_plus.dart';

/// Menjaga layar Kasir tetap menyala selama warung buka. Dipisah sebagai
/// antarmuka agar logika Kasir bisa diuji tanpa platform.
abstract class WakelockController {
  Future<void> enable();

  Future<void> disable();
}

/// Implementasi nyata memakai `wakelock_plus`.
class WakelockPlusController implements WakelockController {
  const WakelockPlusController();

  @override
  Future<void> enable() => WakelockPlus.enable();

  @override
  Future<void> disable() => WakelockPlus.disable();
}
