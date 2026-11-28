import 'package:ordermeja/kasir/data/wakelock_controller.dart';

/// Wakelock palsu: mencatat urutan panggilan ke daftar [events] bersama.
class FakeWakelockController implements WakelockController {
  FakeWakelockController([List<String>? events]) : events = events ?? <String>[];

  final List<String> events;
  bool failEnable = false;

  @override
  Future<void> enable() async {
    events.add('wakelock_on');
    if (failEnable) {
      throw StateError('wakelock gagal');
    }
  }

  @override
  Future<void> disable() async {
    events.add('wakelock_off');
  }
}
