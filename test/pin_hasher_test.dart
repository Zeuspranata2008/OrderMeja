import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/kasir/data/pin_hasher.dart';

void main() {
  group('PinHasher.hash', () {
    test("berformat 'salt:hash' (32 hex : 64 hex) dan tidak memuat PIN asli", () {
      final String stored = PinHasher.hash('123456');
      expect(RegExp(r'^[0-9a-f]{32}:[0-9a-f]{64}$').hasMatch(stored), isTrue);
      expect(stored, isNot(equals('123456')));
      expect(PinHasher.isValidStoredFormat(stored), isTrue);
    });

    test('salt acak: PIN sama menghasilkan hasil berbeda, keduanya terverifikasi', () {
      final String a = PinHasher.hash('123456');
      final String b = PinHasher.hash('123456');
      expect(a, isNot(equals(b)));
      expect(a.split(':').first, isNot(equals(b.split(':').first)));
      expect(PinHasher.verify('123456', a), isTrue);
      expect(PinHasher.verify('123456', b), isTrue);
    });

    test('vektor uji SHA-256 yang dihitung independen (Python hashlib)', () {
      expect(
        PinHasher.hashWithSalt('123456', '00112233445566778899aabbccddeeff'),
        '00112233445566778899aabbccddeeff:'
        '4f9ac7ae71cf56cee74feae26deb5b857d11d4039f0e05a7f43aeca882741017',
      );
      expect(
        PinHasher.hashWithSalt('000000', 'ffeeddccbbaa99887766554433221100'),
        'ffeeddccbbaa99887766554433221100:'
        '278ced4f2ecdc8e5b46bc18d5b1961938c0394d67dce480e9011ba69b854f404',
      );
    });

    test('Random yang diinjeksi menghasilkan salt yang dapat diulang', () {
      expect(
        PinHasher.hash('654321', random: Random(7)),
        PinHasher.hash('654321', random: Random(7)),
      );
    });

    test('salt tidak valid ditolak', () {
      expect(() => PinHasher.hashWithSalt('123456', 'pendek'), throwsArgumentError);
      expect(
        () => PinHasher.hashWithSalt('123456', 'ZZ112233445566778899aabbccddeeff'),
        throwsArgumentError,
      );
    });
  });

  group('PinHasher.verify', () {
    final String stored = PinHasher.hash('123456');

    test('PIN benar lolos, PIN salah ditolak', () {
      expect(PinHasher.verify('123456', stored), isTrue);
      expect(PinHasher.verify('123457', stored), isFalse);
      expect(PinHasher.verify('000000', stored), isFalse);
      expect(PinHasher.verify('', stored), isFalse);
      expect(PinHasher.verify('1234567', stored), isFalse);
    });

    test('data tersimpan rusak menghasilkan false tanpa melempar', () {
      const List<String> broken = <String>[
        '',
        'abc',
        'a:b:c',
        ':',
        '00112233445566778899aabbccddeeff:',
        ':4f9ac7ae71cf56cee74feae26deb5b857d11d4039f0e05a7f43aeca882741017',
        '00112233445566778899aabbccddeeff:xyz',
        '123456', // PIN plaintext tidak boleh dianggap valid
      ];
      for (final String value in broken) {
        expect(PinHasher.verify('123456', value), isFalse, reason: 'nilai: $value');
        expect(PinHasher.isValidStoredFormat(value), isFalse, reason: 'nilai: $value');
      }
    });

    test('hash huruf besar (tidak kanonik) ditolak formatnya', () {
      final String upper = stored.toUpperCase();
      expect(PinHasher.verify('123456', upper), isFalse);
    });
  });

  group('PinHasher.isValidPin', () {
    test('hanya tepat 6 digit angka', () {
      expect(PinHasher.isValidPin('123456'), isTrue);
      expect(PinHasher.isValidPin('000000'), isTrue);
      for (final String bad in <String>['', '12345', '1234567', 'abcdef', '12 456', '12345a', '１２３４５６']) {
        expect(PinHasher.isValidPin(bad), isFalse, reason: 'nilai: $bad');
      }
    });
  });
}
