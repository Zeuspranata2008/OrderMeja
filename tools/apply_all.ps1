# Jalankan dari folder induk tempat proyek 'ordermeja' berada (atau di dalam folder proyek):
#   powershell -ExecutionPolicy Bypass -File tools\apply_all.ps1
$ErrorActionPreference = "Stop"

$BundleRoot = Split-Path -Parent $PSScriptRoot
if (Test-Path "pubspec.yaml") {
    $ProjectDir = (Get-Location).Path
} else {
    $ProjectDir = Join-Path (Get-Location).Path "ordermeja"
    if (-not (Test-Path (Join-Path $ProjectDir "pubspec.yaml"))) {
        flutter create --org com.ordermeja.pos --platforms android --project-name ordermeja ordermeja
    }
}

Set-Location $ProjectDir

flutter pub add provider nearby_connections permission_handler mobile_scanner `
  image_picker flutter_image_compress qr_flutter pdf printing sqflite `
  path_provider path shared_preferences intl firebase_core cloud_firestore `
  firebase_storage uuid crypto wakelock_plus device_info_plus
flutter pub add --dev sqflite_common_ffi
flutter pub get

python "$BundleRoot\tools\patch_gradle.py" $ProjectDir

foreach ($item in @(".run", "android", "lib", "test", "tools", "PROJECT_SPEC.md")) {
    $src = Join-Path $BundleRoot $item
    if (Test-Path $src) {
        Copy-Item -Path $src -Destination $ProjectDir -Recurse -Force
    }
}

Remove-Item -Force -ErrorAction SilentlyContinue "lib\main.dart", "test\widget_test.dart"

python "tools\check_pelanggan_imports.py" .
flutter analyze
flutter test
