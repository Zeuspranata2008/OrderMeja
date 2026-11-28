-- Pesanan uji untuk tab "Pesanan" Kasir. HANYA untuk build debug.
-- Menyisipkan 3 pesanan hari ini (waktu lokal): tunai PENDING, QRIS PENDING
-- dengan foto bukti, dan tunai COOKING.
-- Pastikan sudah Setup Toko (baris kasir_config ada) dan aplikasi Kasir DITUTUP
-- sebelum database dimasukkan kembali. Lihat langkah di ringkasan Fase 3B.

INSERT INTO orders
  (id, table_number, total_amount, payment_method, payment_proof_path, status, created_at, is_synced)
VALUES
  ('uji-0001', 'MEJA_04', 41000, 'CASH', NULL, 'PENDING',
   strftime('%Y-%m-%dT%H:%M:%f', 'now', 'localtime', '-2 minutes'), 0),
  ('uji-0002', 'MEJA_07', 36000, 'QRIS', '/data/user/0/com.ordermeja.pos.kasir/files/bukti_uji.jpg', 'PENDING',
   strftime('%Y-%m-%dT%H:%M:%f', 'now', 'localtime', '-5 minutes'), 0),
  ('uji-0003', 'MEJA_02', 15000, 'CASH', NULL, 'COOKING',
   strftime('%Y-%m-%dT%H:%M:%f', 'now', 'localtime', '-12 minutes'), 0);

INSERT INTO order_items (id, order_id, menu_id, menu_name, qty, price, notes) VALUES
  ('uji-0001_0', 'uji-0001', 'nasi', 'Nasi Goreng', 2, 18000, 'pedas'),
  ('uji-0001_1', 'uji-0001', 'teh',  'Es Teh',      1, 5000,  ''),
  ('uji-0002_0', 'uji-0002', 'nasi', 'Nasi Goreng', 2, 18000, ''),
  ('uji-0003_0', 'uji-0003', 'soto', 'Soto Ayam',   1, 15000, 'tanpa seledri');
