import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Percobaan PIN gagal dan batas jeda; disimpan agar menutup-buka aplikasi
/// tidak menghapus jeda.
class PinAttemptState {
  const PinAttemptState({this.failedAttempts = 0, this.lockedUntil});

  final int failedAttempts;
  final DateTime? lockedUntil;
}

abstract class PinAttemptStore {
  Future<PinAttemptState> load();

  Future<void> save(PinAttemptState state);
}

/// Penyimpanan di SharedPreferences.
class SharedPrefsPinAttemptStore implements PinAttemptStore {
  const SharedPrefsPinAttemptStore();

  static const String failedAttemptsKey = 'kasir_pin_failed_attempts';
  static const String lockedUntilKey = 'kasir_pin_locked_until_ms';

  @override
  Future<PinAttemptState> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final int attempts = max(0, prefs.getInt(failedAttemptsKey) ?? 0);
    final int? lockedMs = prefs.getInt(lockedUntilKey);
    return PinAttemptState(
      failedAttempts: attempts,
      lockedUntil: lockedMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lockedMs),
    );
  }

  @override
  Future<void> save(PinAttemptState state) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt(failedAttemptsKey, state.failedAttempts);
    final DateTime? lockedUntil = state.lockedUntil;
    if (lockedUntil == null) {
      await prefs.remove(lockedUntilKey);
    } else {
      await prefs.setInt(lockedUntilKey, lockedUntil.millisecondsSinceEpoch);
    }
  }
}
