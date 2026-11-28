import 'dart:async';

/// Antrean item yang menunggu sebuah file (berdasarkan payload id) selesai
/// diterima. Tiap item punya timeout sendiri.
///
/// Dipakai untuk race condition file vs JSON: pesan yang merujuk file yang
/// belum selesai diantrekan, lalu dilepas lewat [release] ketika file selesai,
/// atau diteruskan ke [onExpired] bila timeout / file gagal ([expire]).
class PendingFileQueue<T> {
  PendingFileQueue({required this.timeout, required this.onExpired});

  final Duration timeout;

  /// Dipanggil untuk item yang kedaluwarsa (timeout atau [expire]).
  final void Function(int fileId, T item) onExpired;

  final Map<int, List<_Entry<T>>> _entries = <int, List<_Entry<T>>>{};

  /// Jumlah item yang sedang menunggu.
  int get length {
    int total = 0;
    for (final List<_Entry<T>> list in _entries.values) {
      total += list.length;
    }
    return total;
  }

  bool containsFile(int fileId) => _entries.containsKey(fileId);

  /// Mulai menunggu [fileId] untuk [item]; timeout berjalan sejak sekarang.
  void add(int fileId, T item) {
    final _Entry<T> entry = _Entry<T>(item);
    entry.timer = Timer(timeout, () {
      _remove(fileId, entry);
      onExpired(fileId, item);
    });
    _entries.putIfAbsent(fileId, () => <_Entry<T>>[]).add(entry);
  }

  /// File selesai: keluarkan semua item yang menunggunya (timer dibatalkan).
  List<T> release(int fileId) {
    final List<_Entry<T>>? list = _entries.remove(fileId);
    if (list == null) {
      return <T>[];
    }
    final List<T> items = <T>[];
    for (final _Entry<T> entry in list) {
      entry.timer?.cancel();
      items.add(entry.item);
    }
    return items;
  }

  /// File gagal: panggil [onExpired] segera untuk semua item yang menunggunya.
  void expire(int fileId) {
    for (final T item in release(fileId)) {
      onExpired(fileId, item);
    }
  }

  /// Buang item yang memenuhi [test] tanpa memanggil [onExpired].
  void discardWhere(bool Function(T item) test) {
    final List<int> emptied = <int>[];
    _entries.forEach((int fileId, List<_Entry<T>> list) {
      list.removeWhere((_Entry<T> entry) {
        if (test(entry.item)) {
          entry.timer?.cancel();
          return true;
        }
        return false;
      });
      if (list.isEmpty) {
        emptied.add(fileId);
      }
    });
    emptied.forEach(_entries.remove);
  }

  /// Batalkan semua timer dan kosongkan antrean tanpa callback.
  void clear() {
    for (final List<_Entry<T>> list in _entries.values) {
      for (final _Entry<T> entry in list) {
        entry.timer?.cancel();
      }
    }
    _entries.clear();
  }

  void _remove(int fileId, _Entry<T> entry) {
    final List<_Entry<T>>? list = _entries[fileId];
    if (list == null) {
      return;
    }
    list.remove(entry);
    if (list.isEmpty) {
      _entries.remove(fileId);
    }
  }
}

class _Entry<T> {
  _Entry(this.item);

  final T item;
  Timer? timer;
}
