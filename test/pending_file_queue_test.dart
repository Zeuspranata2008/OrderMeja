import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/shared/services/pending_file_queue.dart';

import 'support/test_utils.dart';

void main() {
  late List<String> expired;
  late PendingFileQueue<String> queue;

  setUp(() {
    expired = <String>[];
    queue = PendingFileQueue<String>(
      timeout: const Duration(milliseconds: 60),
      onExpired: (int fileId, String item) => expired.add('$fileId:$item'),
    );
  });

  tearDown(() => queue.clear());

  test('release mengembalikan item dan membatalkan timeout', () async {
    queue.add(1, 'a');
    queue.add(1, 'b');
    queue.add(2, 'c');
    expect(queue.length, 3);
    expect(queue.release(1), equals(<String>['a', 'b']));
    expect(queue.length, 1);
    await settle(150);
    expect(expired, equals(<String>['2:c']));
  });

  test('timeout memanggil onExpired dan mengosongkan antrean', () async {
    queue.add(9, 'order');
    expect(queue.containsFile(9), isTrue);
    await waitFor(() => expired.isNotEmpty, reason: 'timeout');
    expect(expired, equals(<String>['9:order']));
    expect(queue.length, 0);
    expect(queue.containsFile(9), isFalse);
  });

  test('expire memanggil onExpired segera untuk semua item file itu', () {
    queue.add(5, 'a');
    queue.add(5, 'b');
    queue.add(6, 'c');
    queue.expire(5);
    expect(expired, equals(<String>['5:a', '5:b']));
    expect(queue.length, 1);
  });

  test('release untuk file tanpa antrean mengembalikan daftar kosong', () {
    expect(queue.release(404), isEmpty);
  });

  test('discardWhere membuang tanpa callback dan membatalkan timer', () async {
    queue.add(1, 'keep');
    queue.add(1, 'drop');
    queue.add(2, 'drop');
    queue.discardWhere((String item) => item == 'drop');
    expect(queue.length, 1);
    await settle(150);
    expect(expired, equals(<String>['1:keep']));
  });

  test('clear membatalkan semua timer tanpa callback', () async {
    queue.add(1, 'a');
    queue.clear();
    await settle(150);
    expect(expired, isEmpty);
    expect(queue.length, 0);
  });
}
