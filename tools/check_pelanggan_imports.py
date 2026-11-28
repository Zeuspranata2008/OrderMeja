#!/usr/bin/env python3
"""Memastikan flavor Pelanggan tidak menyentuh Kasir maupun Firebase.

Menelusuri seluruh graf impor (relatif dan package:ordermeja/...) mulai dari
lib/main_pelanggan.dart, lalu memeriksa:
  1. tidak ada berkas di bawah lib/kasir/ yang terjangkau;
  2. tidak ada impor firebase_core, cloud_firestore, firebase_storage, atau
     package firebase lain;
  3. semua berkas di lib/pelanggan/ (termasuk yang tak terjangkau) bersih juga.

Pemakaian: python3 tools/check_pelanggan_imports.py [path-proyek]
Keluar dengan kode 1 bila ada pelanggaran.
"""
import os
import re
import sys

root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
lib = os.path.join(root, "lib")
IMPORT = re.compile(r"""^\s*(?:import|export)\s+['"]([^'"]+)['"]""", re.M)
FORBIDDEN_PACKAGES = ("firebase", "cloud_firestore")


def resolve(importer, target):
    if target.startswith("dart:"):
        return None, None
    if target.startswith("package:ordermeja/"):
        return os.path.join(lib, target[len("package:ordermeja/"):]), None
    if target.startswith("package:"):
        return None, target
    return os.path.normpath(os.path.join(os.path.dirname(importer), target)), None


violations = []
seen = set()
queue = [os.path.join(lib, "main_pelanggan.dart")]
for dirpath, _, files in os.walk(os.path.join(lib, "pelanggan")):
    queue += [os.path.join(dirpath, f) for f in files if f.endswith(".dart")]

while queue:
    path = queue.pop()
    if path in seen:
        continue
    seen.add(path)
    rel = os.path.relpath(path, lib)
    if not os.path.exists(path):
        violations.append(f"berkas tidak ditemukan: {rel}")
        continue
    if rel.startswith("kasir" + os.sep):
        violations.append(f"modul Kasir terjangkau: {rel}")
    for target in IMPORT.findall(open(path, encoding="utf-8").read()):
        file_target, package = resolve(path, target)
        if package is not None:
            name = package[len("package:"):].split("/")[0]
            if name.startswith(FORBIDDEN_PACKAGES):
                violations.append(f"{rel} mengimpor paket terlarang: {package}")
        elif file_target is not None:
            queue.append(file_target)

reachable = sorted(os.path.relpath(p, lib) for p in seen)
print(f"{len(reachable)} berkas Dart ditelusuri dari main_pelanggan.dart dan lib/pelanggan/")
if violations:
    print("PELANGGARAN:")
    for v in sorted(set(violations)):
        print("  -", v)
    sys.exit(1)
print("OK: tidak ada impor kasir/ atau Firebase di flavor Pelanggan.")
