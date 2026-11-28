/// Helper kecil untuk membaca field dari Map (sqflite maupun JSON P2P).
///
/// Semua fungsi melempar [FormatException] berpesan Bahasa Indonesia bila field
/// hilang atau bertipe salah, sehingga data dari jaringan tidak pernah
/// menyebabkan crash tak tertangani di pemanggil yang menangkap exception ini.
library;

Never _invalid(String key, String expected) {
  throw FormatException('Field "$key" harus berupa $expected.');
}

/// String wajib dan tidak boleh kosong.
String readString(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is! String || value.isEmpty) {
    _invalid(key, 'teks tidak kosong');
  }
  return value;
}

/// String wajib, boleh kosong.
String readStringAllowEmpty(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is! String) {
    _invalid(key, 'teks');
  }
  return value;
}

/// String opsional: null jika tidak ada, error jika ada tetapi bukan String.
String? readOptionalString(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    _invalid(key, 'teks');
  }
  return value;
}

/// Bilangan bulat wajib (double seperti 1.5 atau 1.0 ditolak).
int readInt(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is! int) {
    _invalid(key, 'bilangan bulat');
  }
  return value;
}

/// Bilangan bulat wajib >= 0.
int readNonNegativeInt(Map<String, Object?> map, String key) {
  final int value = readInt(map, key);
  if (value < 0) {
    _invalid(key, 'bilangan bulat tidak negatif');
  }
  return value;
}

/// Bilangan bulat opsional.
int? readOptionalInt(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) {
    return null;
  }
  if (value is! int) {
    _invalid(key, 'bilangan bulat');
  }
  return value;
}

/// Boolean wajib. Menerima true/false (JSON) dan 1/0 (SQLite).
bool readBool(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is bool) {
    return value;
  }
  if (value is int && (value == 0 || value == 1)) {
    return value == 1;
  }
  _invalid(key, 'boolean (true/false atau 1/0)');
}

/// Tanggal ISO 8601 wajib.
DateTime readDateTime(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  final DateTime? parsed = value is String ? DateTime.tryParse(value) : null;
  if (parsed == null) {
    _invalid(key, 'tanggal ISO 8601');
  }
  return parsed;
}

/// Daftar objek wajib. Setiap elemen harus Map dengan kunci String.
List<Map<String, Object?>> readMapList(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is! List<Object?>) {
    _invalid(key, 'daftar');
  }
  final List<Map<String, Object?>> result = <Map<String, Object?>>[];
  for (final Object? element in value) {
    if (element is! Map<Object?, Object?>) {
      _invalid(key, 'daftar objek');
    }
    final Map<String, Object?> converted = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in element.entries) {
      final Object? entryKey = entry.key;
      if (entryKey is! String) {
        _invalid(key, 'daftar objek dengan kunci teks');
      }
      converted[entryKey] = entry.value;
    }
    result.add(converted);
  }
  return result;
}
