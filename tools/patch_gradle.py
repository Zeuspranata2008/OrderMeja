#!/usr/bin/env python3
"""Patch Gradle template Flutter (Kotlin DSL) untuk flavor kasir & pelanggan.

Pemakaian: python3 patch_gradle.py <path-proyek-flutter>
Idempotent: aman dijalankan ulang. Berhenti dengan pesan jelas bila bentuk
template tidak dikenali (jangan menebak).
"""
import re
import sys
from pathlib import Path

MARKER = "ORDERMEJA-FLAVOR"
GMS_VERSION = "4.4.2"  # com.google.gms.google-services; periksa versi terbaru bila perlu


def fail(msg: str) -> None:
    print(f"GAGAL: {msg}", file=sys.stderr)
    sys.exit(1)


def sub_once(pattern: str, repl: str, text: str, what: str, flags: int = 0) -> str:
    new_text, n = re.subn(pattern, repl, text, count=1, flags=flags)
    if n != 1:
        fail(f"tidak menemukan {what} di template Gradle. Sesuaikan manual.")
    return new_text


def patch_app(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        print(f"[lewati] {path} sudah dipatch")
        return

    text = sub_once(r'applicationId\s*=\s*"[^"]*"',
                    'applicationId = "com.ordermeja.pos"', text, "applicationId")
    text = sub_once(r'minSdk\s*=\s*[^\n]+', 'minSdk = 26', text, "minSdk")
    text = sub_once(r'targetSdk\s*=\s*[^\n]+', 'targetSdk = 34', text, "targetSdk")

    block = f'''
    // {MARKER}
    // AGP 8+ mematikan resValue secara default; wajib dinyalakan untuk app_name.
    buildFeatures {{
        resValues = true
    }}

    flavorDimensions += "role"
    productFlavors {{
        create("kasir") {{
            dimension = "role"
            applicationIdSuffix = ".kasir"
            resValue("string", "app_name", "OrderMeja Kasir")
        }}
        create("pelanggan") {{
            dimension = "role"
            applicationIdSuffix = ".pelanggan"
            resValue("string", "app_name", "OrderMeja")
        }}
    }}

'''
    text = sub_once(r'^[ \t]*buildTypes\s*\{', lambda m: block + m.group(0), text,
                    "blok buildTypes", flags=re.MULTILINE)

    text = text.rstrip("\n") + f'''

// {MARKER}: plugin google-services hanya untuk build kasir, dan hanya bila
// google-services.json ada, sehingga pelanggan (atau kasir tanpa Firebase)
// tetap bisa build.
val isKasirBuild = gradle.startParameter.taskNames.any {{ it.contains("kasir", ignoreCase = true) }}
if (isKasirBuild && file("src/kasir/google-services.json").exists()) {{
    apply(plugin = "com.google.gms.google-services")
}}
'''
    path.write_text(text, encoding="utf-8")
    print(f"[ok] {path} dipatch")


def patch_settings(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if "com.google.gms.google-services" in text:
        print(f"[lewati] {path} sudah memuat plugin google-services")
        return
    pattern = r'^(\s*)id\("com\.android\.application"\)\s+version\s+"[^"]+"\s+apply\s+false[^\n]*$'

    def add(m: re.Match) -> str:
        indent = m.group(1)
        return (m.group(0) + "\n" + indent +
                f'id("com.google.gms.google-services") version "{GMS_VERSION}" apply false')

    text = sub_once(pattern, add, text, "deklarasi plugin com.android.application",
                    flags=re.MULTILINE)
    path.write_text(text, encoding="utf-8")
    print(f"[ok] {path} dipatch")


def main() -> None:
    if len(sys.argv) != 2:
        fail("pemakaian: patch_gradle.py <path-proyek-flutter>")
    android = Path(sys.argv[1]) / "android"
    app = android / "app" / "build.gradle.kts"
    settings = android / "settings.gradle.kts"
    if not app.exists() or not settings.exists():
        fail("build.gradle.kts / settings.gradle.kts tidak ditemukan. Template "
             "memakai Groovy? Skrip ini hanya mendukung Kotlin DSL.")
    patch_app(app)
    patch_settings(settings)


if __name__ == "__main__":
    main()
