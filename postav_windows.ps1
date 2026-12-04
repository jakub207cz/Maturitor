# Sestaví Maturitor pro Windows na tomto počítači.
# Potřebuje: Flutter SDK (https://docs.flutter.dev/get-started/install/windows/desktop)
# a Visual Studio 2022 s úlohou "Desktop development with C++".
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
flutter doctor
flutter pub get
flutter build windows --release
$out = Join-Path $PSScriptRoot "build\windows\x64\runner\Release"
Write-Host "`nHotovo! Aplikace je ve složce: $out (spusť maturitor.exe)" -ForegroundColor Green
explorer $out
