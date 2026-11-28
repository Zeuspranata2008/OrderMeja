import 'package:flutter_test/flutter_test.dart';
import 'package:ordermeja/pelanggan/data/cart.dart';
import 'package:ordermeja/shared/models/menu_model.dart';
import 'package:ordermeja/shared/models/order_item_model.dart';

const MenuModel _nasi = MenuModel(id: 'nasi', name: 'Nasi Goreng', category: 'Makanan', price: 18000);
const MenuModel _teh = MenuModel(id: 'teh', name: 'Es Teh', category: 'Minuman', price: 5000);
const MenuModel _soto = MenuModel(id: 'soto', name: 'Soto Ayam', category: 'Makanan', price: 15000, isAvailable: false);

void main() {
  group('Jumlah dan total', () {
    test('keranjang kosong', () {
      final Cart cart = Cart();
      expect(cart.isEmpty, isTrue);
      expect(cart.totalItems, 0);
      expect(cart.totalAmount, 0);
      expect(cart.lines, isEmpty);
    });

    test('add menambah qty satu per satu', () {
      final Cart cart = Cart();
      expect(cart.add(_nasi), isTrue);
      expect(cart.qtyOf('nasi'), 1);
      expect(cart.add(_nasi), isTrue);
      expect(cart.add(_nasi), isTrue);
      expect(cart.qtyOf('nasi'), 3);
      expect(cart.lines, hasLength(1));
    });

    test('total item = jumlah semua porsi; total harga = SUM(qty x harga)', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_nasi);
      cart.add(_teh);
      cart.add(_teh);
      cart.add(_teh);
      expect(cart.totalItems, 5);
      expect(cart.totalAmount, 2 * 18000 + 3 * 5000);
    });

    test('remove mengurangi qty dan menghapus baris saat 0', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_nasi);
      cart.remove('nasi');
      expect(cart.qtyOf('nasi'), 1);
      expect(cart.totalAmount, 18000);
      cart.remove('nasi');
      expect(cart.qtyOf('nasi'), 0);
      expect(cart.isEmpty, isTrue);
      cart.remove('nasi'); // aman walau sudah tidak ada
      cart.remove('tidak-ada');
      expect(cart.isEmpty, isTrue);
    });

    test('removeLine menghapus seluruh porsi sekaligus', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_nasi);
      cart.add(_teh);
      cart.removeLine('nasi');
      expect(cart.qtyOf('nasi'), 0);
      expect(cart.totalItems, 1);
    });

    test('batas 99 porsi per menu', () {
      final Cart cart = Cart();
      for (int i = 0; i < Cart.maxQtyPerItem; i++) {
        expect(cart.add(_nasi), isTrue, reason: 'ke-${i + 1}');
      }
      expect(cart.add(_nasi), isFalse);
      expect(cart.qtyOf('nasi'), 99);
    });

    test('urutan baris = urutan pertama kali ditambahkan', () {
      final Cart cart = Cart();
      cart.add(_teh);
      cart.add(_nasi);
      cart.add(_teh);
      expect(cart.lines.map((CartLine l) => l.menu.id).toList(), equals(<String>['teh', 'nasi']));
    });

    test('clear mengosongkan semuanya', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.setNotes('nasi', 'pedas');
      cart.clear();
      expect(cart.isEmpty, isTrue);
      expect(cart.notesOf('nasi'), '');
    });
  });

  group('Menu habis tidak bisa dipesan', () {
    test('add menu habis ditolak dan keranjang tetap kosong', () {
      final Cart cart = Cart();
      expect(cart.add(_soto), isFalse);
      expect(cart.isEmpty, isTrue);
    });

    test('menu yang menjadi habis setelah di keranjang: tidak bisa ditambah lagi, tetapi bisa dikurangi', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_nasi);
      cart.syncWith(<MenuModel>[_nasi.copyWith(isAvailable: false), _teh]);
      expect(cart.hasBlockedLines, isTrue);
      expect(cart.blockedLines.single.menu.id, 'nasi');
      expect(cart.add(_nasi.copyWith(isAvailable: false)), isFalse);
      cart.remove('nasi');
      expect(cart.qtyOf('nasi'), 1);
      cart.remove('nasi');
      expect(cart.hasBlockedLines, isFalse);
    });
  });

  group('Catatan per item', () {
    test('catatan tersimpan per menu dan dipangkas', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_teh);
      cart.setNotes('nasi', '  pedas, tanpa bawang  ');
      expect(cart.notesOf('nasi'), 'pedas, tanpa bawang');
      expect(cart.notesOf('teh'), '');
    });

    test('catatan dibatasi 100 karakter', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.setNotes('nasi', 'x' * 150);
      expect(cart.notesOf('nasi').length, Cart.maxNotesLength);
    });

    test('catatan untuk menu yang belum ada di keranjang diabaikan', () {
      final Cart cart = Cart();
      cart.setNotes('nasi', 'pedas');
      expect(cart.isEmpty, isTrue);
      expect(cart.notesOf('nasi'), '');
    });

    test('catatan bertahan saat qty berubah, hilang saat baris dihapus', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.setNotes('nasi', 'pedas');
      cart.add(_nasi);
      expect(cart.notesOf('nasi'), 'pedas');
      cart.remove('nasi');
      expect(cart.notesOf('nasi'), 'pedas');
      cart.remove('nasi');
      cart.add(_nasi);
      expect(cart.notesOf('nasi'), ''); // baris baru, catatan lama tidak ikut
    });

    test('catatan kosong atau spasi saja menjadi string kosong', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.setNotes('nasi', 'pedas');
      cart.setNotes('nasi', '   ');
      expect(cart.notesOf('nasi'), '');
    });
  });

  group('Sinkron dengan daftar menu terbaru dari Kasir', () {
    test('harga terbaru dipakai untuk total', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_nasi);
      cart.syncWith(<MenuModel>[_nasi.copyWith(price: 20000), _teh]);
      expect(cart.totalAmount, 40000);
      expect(cart.hasBlockedLines, isFalse);
    });

    test('menu yang dihapus Kasir ditandai hilang (blocked)', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_teh);
      cart.syncWith(<MenuModel>[_teh]);
      expect(cart.blockedLines.single.menu.id, 'nasi');
      expect(cart.blockedLines.single.missing, isTrue);
      // Muncul lagi di daftar -> tidak lagi hilang.
      cart.syncWith(<MenuModel>[_nasi, _teh]);
      expect(cart.hasBlockedLines, isFalse);
    });

    test('menu habis lalu tersedia lagi', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.syncWith(<MenuModel>[_nasi.copyWith(isAvailable: false)]);
      expect(cart.hasBlockedLines, isTrue);
      cart.syncWith(<MenuModel>[_nasi]);
      expect(cart.hasBlockedLines, isFalse);
    });
  });

  group('Baris untuk NEW_ORDER', () {
    test('berisi menuId, qty, catatan; tanpa harga', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      cart.add(_nasi);
      cart.setNotes('nasi', 'pedas');
      cart.add(_teh);
      final List<OrderLineRequest> lines = cart.toRequestLines();
      expect(lines, hasLength(2));
      expect(lines[0].menuId, 'nasi');
      expect(lines[0].qty, 2);
      expect(lines[0].notes, 'pedas');
      expect(lines[1].menuId, 'teh');
      expect(lines[1].notes, '');
      expect(lines[0].toJson().containsKey('price'), isFalse);
    });

    test('signature berubah bila qty, catatan, atau isi berubah', () {
      final Cart cart = Cart();
      cart.add(_nasi);
      final String a = cart.signature;
      cart.add(_nasi);
      final String b = cart.signature;
      cart.setNotes('nasi', 'pedas');
      final String c = cart.signature;
      cart.add(_teh);
      final String d = cart.signature;
      expect(<String>{a, b, c, d}, hasLength(4));
    });
  });
}
