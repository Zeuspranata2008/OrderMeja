import 'package:ordermeja/kasir/data/pin_attempt_store.dart';

/// Penyimpanan percobaan PIN di memori (menggantikan SharedPreferences).
/// Instans yang sama dipakai bersama antar-provider untuk meniru restart app.
class MemoryPinAttemptStore implements PinAttemptStore {
  PinAttemptState state = const PinAttemptState();
  int saveCount = 0;

  @override
  Future<PinAttemptState> load() async => state;

  @override
  Future<void> save(PinAttemptState value) async {
    state = value;
    saveCount++;
  }
}
