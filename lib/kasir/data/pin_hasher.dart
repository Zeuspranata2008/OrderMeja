import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Hash PIN: SHA-256 dengan salt acak, disimpan sebagai 'salt:hash'.
///
/// - salt: 16 byte acak (32 karakter hex).
/// - hash: hex SHA-256 dari UTF-8 teks `<salt>:<pin>`.
/// PIN asli tidak pernah disimpan.
class PinHasher {
  PinHasher._();

  static const int pinLength = 6;
  static const int saltBytes = 16;

  static final RegExp _pinPattern = RegExp(r'^[0-9]{6}$');
  static final RegExp _saltPattern = RegExp(r'^[0-9a-f]{32}$');
  static final RegExp _hashPattern = RegExp(r'^[0-9a-f]{64}$');

  /// True bila [pin] tepat 6 digit angka.
  static bool isValidPin(String pin) => _pinPattern.hasMatch(pin);

  /// Membuat 'salt:hash' dengan salt acak. [random] hanya untuk pengujian.
  static String hash(String pin, {Random? random}) {
    final Random source = random ?? Random.secure();
    final StringBuffer salt = StringBuffer();
    for (int i = 0; i < saltBytes; i++) {
      salt.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return hashWithSalt(pin, salt.toString());
  }

  /// Membuat 'salt:hash' dengan salt yang diberikan (32 karakter hex huruf kecil).
  static String hashWithSalt(String pin, String saltHex) {
    if (!_saltPattern.hasMatch(saltHex)) {
      throw ArgumentError.value(saltHex, 'saltHex', 'Salt harus 32 karakter hex.');
    }
    return '$saltHex:${_digest(saltHex, pin)}';
  }

  /// True bila format [stored] adalah 'salt:hash' yang valid.
  static bool isValidStoredFormat(String stored) {
    final List<String> parts = stored.split(':');
    return parts.length == 2 &&
        _saltPattern.hasMatch(parts[0]) &&
        _hashPattern.hasMatch(parts[1]);
  }

  /// Memverifikasi [pin] terhadap [stored]. Data rusak menghasilkan false
  /// (tidak melempar). Perbandingan dilakukan tanpa berhenti di karakter
  /// pertama yang berbeda.
  static bool verify(String pin, String stored) {
    if (!isValidStoredFormat(stored)) {
      return false;
    }
    final List<String> parts = stored.split(':');
    final String expected = parts[1];
    final String actual = _digest(parts[0], pin);
    int difference = 0;
    for (int i = 0; i < expected.length; i++) {
      difference |= expected.codeUnitAt(i) ^ actual.codeUnitAt(i);
    }
    return difference == 0;
  }

  static String _digest(String saltHex, String pin) {
    return sha256.convert(utf8.encode('$saltHex:$pin')).toString();
  }
}
