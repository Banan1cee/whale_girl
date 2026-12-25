# Validation entry point used before review. It never edits generated indexes.
param(
  [string]$Flutter = ''
)
$ErrorActionPreference = 'Stop'

if (-not $Flutter) {
  $command = Get-Command flutter -ErrorAction SilentlyContinue
  if ($command) {
    $Flutter = $command.Source
  } elseif (Test-Path 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat') {
    $Flutter = 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat'
  }
}
if (-not $Flutter -or -not (Test-Path -LiteralPath $Flutter)) {
  throw 'Flutter SDK not found. Put flutter on PATH or pass -Flutter <path-to-flutter.bat>.'
}

$bin = Split-Path -Parent $Flutter
$dart = Join-Path $bin 'dart.bat'
if (-not (Test-Path -LiteralPath $dart)) {
  $dart = Join-Path $bin 'dart'
}

& $Flutter pub get
& $dart format --output=none --set-exit-if-changed lib test integration_test
& $Flutter analyze
& $Flutter test
& $Flutter build bundle
if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
  & $Flutter build windows
}
