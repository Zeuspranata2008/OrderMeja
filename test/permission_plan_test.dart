import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/shared/services/permission_service.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  group('PermissionService.planForSdk', () {
    test('API 30 ke bawah: hanya location', () {
      for (final int sdk in <int>[26, 28, 29, 30]) {
        final P2pPermissionPlan plan = PermissionService.planForSdk(sdk);
        expect(plan.permissions, equals(<Permission>[Permission.location]), reason: 'SDK $sdk');
        expect(plan.requiresLocationService, isFalse, reason: 'SDK $sdk');
      }
    });

    test('API 31-32: bluetooth tiga izin plus location, layanan lokasi wajib', () {
      for (final int sdk in <int>[31, 32]) {
        final P2pPermissionPlan plan = PermissionService.planForSdk(sdk);
        expect(
          plan.permissions,
          equals(<Permission>[
            Permission.bluetoothScan,
            Permission.bluetoothAdvertise,
            Permission.bluetoothConnect,
            Permission.location,
          ]),
          reason: 'SDK $sdk',
        );
        expect(plan.requiresLocationService, isTrue, reason: 'SDK $sdk');
      }
    });

    test('API 33+: bluetooth tiga izin plus nearbyWifiDevices', () {
      for (final int sdk in <int>[33, 34, 35]) {
        final P2pPermissionPlan plan = PermissionService.planForSdk(sdk);
        expect(
          plan.permissions,
          equals(<Permission>[
            Permission.bluetoothScan,
            Permission.bluetoothAdvertise,
            Permission.bluetoothConnect,
            Permission.nearbyWifiDevices,
          ]),
          reason: 'SDK $sdk',
        );
        expect(plan.requiresLocationService, isFalse, reason: 'SDK $sdk');
      }
    });

    test('label izin berbahasa Indonesia', () {
      expect(PermissionService.labelOf(Permission.location), 'Lokasi');
      expect(PermissionService.labelOf(Permission.camera), 'Kamera');
      expect(
        PermissionService.labelOf(Permission.nearbyWifiDevices),
        'Perangkat Wi-Fi di sekitar',
      );
    });

    test('sdkInt memakai provider dan di-cache', () async {
      int calls = 0;
      final PermissionService service = PermissionService(
        sdkIntProvider: () async {
          calls++;
          return 31;
        },
      );
      expect(await service.sdkInt(), 31);
      expect(await service.sdkInt(), 31);
      expect(calls, 1);
    });
  });
}
