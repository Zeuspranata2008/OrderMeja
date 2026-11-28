import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/firebase_sync_service.dart';
import 'package:ordermeja/kasir/data/kasir_data_types.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';
import 'package:ordermeja/shared/models/order_model.dart';

OrderModel _order(
  String id, {
  String table = 'MEJA_01',
  int total = 20000,
  String? proofPath,
  String paymentMethod = PaymentMethod.cash,
}) {
  return OrderModel(
    id: id,
    tableNumber: table,
    totalAmount: total,
    paymentMethod: paymentMethod,
    paymentProofPath: proofPath,
    status: OrderStatus.completed,
    createdAt: DateTime(2026, 11, 25, 12),
    items: <OrderItemModel>[
      OrderItemModel(
        id: '$id-i1',
        orderId: id,
        menuId: 'm1',
        menuName: 'Nasi Goreng',
        qty: 2,
        price: 10000,
        notes: 'pedas',
      ),
    ],
  );
}

class _FakeStore implements SyncLocalStore {
  _FakeStore(this.orders, this.log, {this.failMarkFor = const <String>{}});

  final List<OrderModel> orders;
  final List<String> log;
  final Set<String> failMarkFor;
  final Set<String> synced = <String>{};

  @override
  Future<List<OrderModel>> getUnsyncedOrders() async {
    return orders.where((OrderModel o) => !synced.contains(o.id)).toList();
  }

  @override
  Future<bool> markSynced(String orderId) async {
    if (failMarkFor.contains(orderId)) {
      throw const KasirException('Database terkunci.');
    }
    log.add('mark:$orderId');
    synced.add(orderId);
    return true;
  }
}

class _FakeBackend implements CloudSyncBackend {
  _FakeBackend(this.log, {this.initError, Map<String, Object>? saveErrors})
    : saveErrors = saveErrors ?? <String, Object>{};

  final List<String> log;
  final Object? initError;

  /// orderId -> error yang dilempar saat saveOrder.
  final Map<String, Object> saveErrors;
  final Map<String, Map<String, dynamic>> saved =
      <String, Map<String, dynamic>>{};

  @override
  Future<void> initialize() async {
    log.add('init');
    final Object? error = initError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<String> uploadProof({
    required String warungId,
    required String orderId,
    required String localPath,
  }) async {
    log.add('upload:$orderId');
    return 'https://fake.storage/$warungId/$orderId.jpg';
  }

  @override
  Future<void> saveOrder({
    required String warungId,
    required String orderId,
    required Map<String, dynamic> data,
  }) async {
    final Object? error = saveErrors[orderId];
    if (error != null) {
      throw error;
    }
    log.add('save:$orderId');
    saved[orderId] = data;
  }
}

FirebaseSyncService _service(
  _FakeStore store,
  _FakeBackend backend, {
  Future<bool> Function()? online,
  Future<bool> Function(String)? fileExists,
}) {
  return FirebaseSyncService(
    store: store,
    backend: backend,
    hasInternet: online ?? () async => true,
    fileExists: fileExists ?? (String _) async => true,
  );
}

void main() {
  group('FirebaseSyncService', () {
    test('sukses: tiap pesanan ditandai segera setelah tersimpan', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[
        _order('A', proofPath: '/tmp/a.jpg', paymentMethod: PaymentMethod.qris),
        _order('B', total: 30000),
        _order('C', total: 15000),
      ], log);
      final _FakeBackend backend = _FakeBackend(log);

      final SyncReport report = await _service(
        store,
        backend,
      ).syncUnsynced(warungId: 'WARUNG_01');

      expect(report.totalPending, 3);
      expect(report.succeeded, 3);
      expect(report.failures, isEmpty);
      expect(report.skipped, 0);
      expect(report.hasFatal, isFalse);
      expect(report.isFullSuccess, isTrue);
      expect(store.synced, <String>{'A', 'B', 'C'});
      // Penandaan lokal terjadi per pesanan, bukan sekaligus di akhir.
      expect(log, <String>[
        'init',
        'upload:A',
        'save:A',
        'mark:A',
        'save:B',
        'mark:B',
        'save:C',
        'mark:C',
      ]);
      final Map<String, dynamic> docA = backend.saved['A']!;
      expect(docA['proofUrl'], 'https://fake.storage/WARUNG_01/A.jpg');
      expect(docA['proofMissing'], isFalse);
      expect(docA['totalAmount'], 20000);
      expect(docA['warungId'], 'WARUNG_01');
      final List<dynamic> items = docA['items'] as List<dynamic>;
      expect(items, hasLength(1));
      expect((items.first as Map<String, dynamic>)['subtotal'], 20000);
      expect(backend.saved['B']!['proofUrl'], isNull);
    });

    test('gagal sebagian: pesanan lain tetap diproses', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[
        _order('A'),
        _order('B', table: 'MEJA_02'),
        _order('C'),
      ], log);
      final _FakeBackend backend = _FakeBackend(
        log,
        saveErrors: <String, Object>{
          'B': const CloudSyncException(
            CloudErrorKind.unknown,
            'Dokumen ditolak.',
          ),
        },
      );

      final SyncReport report = await _service(
        store,
        backend,
      ).syncUnsynced(warungId: 'WARUNG_01');

      expect(report.succeeded, 2);
      expect(report.failures, hasLength(1));
      expect(report.failures.first.orderId, 'B');
      expect(report.failures.first.tableNumber, 'MEJA_02');
      expect(report.failures.first.message, 'Dokumen ditolak.');
      expect(report.skipped, 0);
      expect(report.hasFatal, isFalse);
      expect(report.isFullSuccess, isFalse);
      expect(store.synced, <String>{'A', 'C'});
      expect(log, containsAllInOrder(<String>['mark:A', 'save:C', 'mark:C']));
    });

    test(
      'exception tak dikenal dicatat per pesanan dengan detailnya',
      () async {
        final List<String> log = <String>[];
        final _FakeStore store = _FakeStore(<OrderModel>[
          _order('A'),
          _order('B'),
        ], log);
        final _FakeBackend backend = _FakeBackend(
          log,
          saveErrors: <String, Object>{'A': StateError('boom')},
        );

        final SyncReport report = await _service(
          store,
          backend,
        ).syncUnsynced(warungId: 'WARUNG_01');

        expect(report.succeeded, 1);
        expect(report.failures.single.orderId, 'A');
        expect(report.failures.single.message, contains('boom'));
        expect(store.synced, <String>{'B'});
      },
    );

    test(
      'gagal menandai lokal: dilaporkan, pesanan lain tetap jalan',
      () async {
        final List<String> log = <String>[];
        final _FakeStore store = _FakeStore(
          <OrderModel>[_order('A'), _order('B')],
          log,
          failMarkFor: <String>{'A'},
        );
        final _FakeBackend backend = _FakeBackend(log);

        final SyncReport report = await _service(
          store,
          backend,
        ).syncUnsynced(warungId: 'WARUNG_01');

        expect(report.succeeded, 1);
        expect(report.failures.single.orderId, 'A');
        expect(report.failures.single.message, contains('Terkirim ke cloud'));
        expect(store.synced, <String>{'B'});
      },
    );

    test('Firebase belum dikonfigurasi (CloudSyncException)', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[
        _order('A'),
        _order('B'),
      ], log);
      final _FakeBackend backend = _FakeBackend(
        log,
        initError: const CloudSyncException(
          CloudErrorKind.notConfigured,
          FirebaseSyncService.notConfiguredMessage,
        ),
      );

      final SyncReport report = await _service(
        store,
        backend,
      ).syncUnsynced(warungId: 'WARUNG_01');

      expect(report.hasFatal, isTrue);
      expect(report.fatalKind, CloudErrorKind.notConfigured);
      expect(report.fatalMessage, contains('google-services.json'));
      expect(report.succeeded, 0);
      expect(report.skipped, 2);
      expect(store.synced, isEmpty);
      expect(log, <String>['init']);
    });

    test(
      'Firebase.initializeApp melempar exception mentah -> notConfigured',
      () async {
        final List<String> log = <String>[];
        final _FakeStore store = _FakeStore(<OrderModel>[_order('A')], log);
        final _FakeBackend backend = _FakeBackend(
          log,
          initError: Exception('No Firebase App'),
        );

        final SyncReport report = await _service(
          store,
          backend,
        ).syncUnsynced(warungId: 'WARUNG_01');

        expect(report.fatalKind, CloudErrorKind.notConfigured);
        expect(report.fatalMessage, contains('google-services.json'));
        expect(store.synced, isEmpty);
      },
    );

    test('offline sebelum mulai: tidak ada yang dikirim', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[
        _order('A'),
        _order('B'),
      ], log);
      final _FakeBackend backend = _FakeBackend(log);

      final SyncReport report = await _service(
        store,
        backend,
        online: () async => false,
      ).syncUnsynced(warungId: 'WARUNG_01');

      expect(report.fatalKind, CloudErrorKind.offline);
      expect(report.fatalMessage, contains('Tidak ada koneksi internet'));
      expect(report.skipped, 2);
      expect(store.synced, isEmpty);
      expect(log, isNot(contains('save:A')));
    });

    test('pengecekan internet yang melempar dianggap offline', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[_order('A')], log);

      final SyncReport report = await _service(
        store,
        _FakeBackend(log),
        online: () async => throw Exception('dns'),
      ).syncUnsynced(warungId: 'WARUNG_01');

      expect(report.fatalKind, CloudErrorKind.offline);
    });

    test(
      'putus di tengah sync: yang sukses tetap tertandai, sisanya dilewati',
      () async {
        final List<String> log = <String>[];
        final _FakeStore store = _FakeStore(<OrderModel>[
          _order('A'),
          _order('B'),
          _order('C'),
        ], log);
        final _FakeBackend backend = _FakeBackend(
          log,
          saveErrors: <String, Object>{
            'B': const CloudSyncException(
              CloudErrorKind.offline,
              FirebaseSyncService.offlineMessage,
            ),
          },
        );

        final SyncReport report = await _service(
          store,
          backend,
        ).syncUnsynced(warungId: 'WARUNG_01');

        expect(report.succeeded, 1);
        expect(report.failures.single.orderId, 'B');
        expect(report.failures.single.kind, CloudErrorKind.offline);
        expect(report.skipped, 1);
        expect(report.fatalKind, CloudErrorKind.offline);
        expect(store.synced, <String>{'A'});
        expect(log, isNot(contains('save:C')));
      },
    );

    test('tidak ada pesanan: Firebase tidak disentuh', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[], log);

      final SyncReport report = await _service(
        store,
        _FakeBackend(log),
      ).syncUnsynced(warungId: 'WARUNG_01');

      expect(report.nothingToSync, isTrue);
      expect(report.hasFatal, isFalse);
      expect(log, isEmpty);
    });

    test(
      'file bukti hilang: pesanan tetap tersinkron dengan peringatan',
      () async {
        final List<String> log = <String>[];
        final _FakeStore store = _FakeStore(<OrderModel>[
          _order(
            'ORDER-LONG-ID-1',
            table: 'MEJA_04',
            proofPath: '/hilang.jpg',
            paymentMethod: PaymentMethod.qris,
          ),
        ], log);
        final _FakeBackend backend = _FakeBackend(log);

        final SyncReport report = await _service(
          store,
          backend,
          fileExists: (String _) async => false,
        ).syncUnsynced(warungId: 'WARUNG_01');

        expect(report.succeeded, 1);
        expect(report.warnings, hasLength(1));
        expect(report.warnings.single, contains('MEJA_04'));
        expect(backend.saved['ORDER-LONG-ID-1']!['proofMissing'], isTrue);
        expect(backend.saved['ORDER-LONG-ID-1']!['proofUrl'], isNull);
        expect(log, isNot(contains('upload:ORDER-LONG-ID-1')));
        expect(store.synced, <String>{'ORDER-LONG-ID-1'});
      },
    );

    test(
      'sync ulang: hanya pesanan gagal yang dikirim lagi (idempotent)',
      () async {
        final List<String> log = <String>[];
        final _FakeStore store = _FakeStore(<OrderModel>[
          _order('A'),
          _order('B'),
        ], log);

        final _FakeBackend failing = _FakeBackend(
          log,
          saveErrors: <String, Object>{
            'B': const CloudSyncException(CloudErrorKind.unknown, 'Gagal.'),
          },
        );
        final SyncReport first = await _service(
          store,
          failing,
        ).syncUnsynced(warungId: 'WARUNG_01');
        expect(first.succeeded, 1);
        expect(store.synced, <String>{'A'});

        final _FakeBackend healthy = _FakeBackend(log);
        final SyncReport second = await _service(
          store,
          healthy,
        ).syncUnsynced(warungId: 'WARUNG_01');
        expect(second.totalPending, 1);
        expect(second.succeeded, 1);
        expect(healthy.saved.keys, <String>['B']);
        expect(store.synced, <String>{'A', 'B'});
        expect(log.where((String e) => e == 'save:A'), hasLength(1));
      },
    );

    test('progres naik monoton dan berakhir lengkap', () async {
      final List<String> log = <String>[];
      final _FakeStore store = _FakeStore(<OrderModel>[
        _order('A'),
        _order('B'),
        _order('C'),
      ], log);
      final List<SyncProgress> events = <SyncProgress>[];

      await _service(
        store,
        _FakeBackend(log),
      ).syncUnsynced(warungId: 'WARUNG_01', onProgress: events.add);

      expect(events, isNotEmpty);
      for (int i = 1; i < events.length; i++) {
        expect(
          events[i].completed,
          greaterThanOrEqualTo(events[i - 1].completed),
        );
      }
      expect(events.first.completed, 0);
      expect(events.last.completed, 3);
      expect(events.last.succeeded, 3);
      expect(events.last.failed, 0);
      expect(events.last.fraction, 1.0);
    });
  });
}
