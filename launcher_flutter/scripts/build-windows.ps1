param(
  [Parameter(Mandatory = $true)]
  [string]$Version,
  [string]$Flutter = '',
  [switch]$SkipClean,
  [switch]$VerboseBuild
)

$ErrorActionPreference = 'Stop'

if ($Version -notmatch '^\d+\.\d+(?:\.\d+){0,2}$') {
  throw "Version must contain 2-4 numeric parts: $Version"
}
if (-not $Flutter) {
  $command = Get-Command flutter -ErrorAction SilentlyContinue
  if ($command) {
    $Flutter = $command.Source
  }
}
if (-not $Flutter -or -not (Test-Path -LiteralPath $Flutter)) {
  throw 'Flutter SDK not found. Put flutter on PATH or pass -Flutter <path-to-flutter.bat>.'
}

$project = Split-Path -Parent $PSScriptRoot
$pubspec = Join-Path $project 'pubspec.yaml'
$original = [IO.File]::ReadAllText($pubspec)
$versionLine = [regex]::Match($original, '(?m)^version:\s*\S+\s*$')
if (-not $versionLine.Success) {
  throw 'launcher_flutter/pubspec.yaml has no version line.'
}

# Dart 只接受三段版本，热修号放到 build，Windows 资源仍使用四段数字。
$flutterVersion = $Version -replace '^(\d+\.\d+\.\d+)\.(\d+)$', '$1+$2'
$replacement = "version: $flutterVersion"
$temporary = $original.Remove($versionLine.Index, $versionLine.Length).Insert($versionLine.Index, $replacement)
$utf8 = [Text.UTF8Encoding]::new($false)

try {
  [IO.File]::WriteAllText($pubspec, $temporary, $utf8)

  Push-Location $project
  try {
    if (-not $SkipClean) {
      & $Flutter clean
      if ($LASTEXITCODE -ne 0) { throw 'flutter clean failed.' }
    }

    # flutter build 自带 pub get，避免冷机重复启动 Flutter 工具。
    $arguments = @('build', 'windows', '--release', '--no-tree-shake-icons')
    if ($VerboseBuild) { $arguments = @('--verbose') + $arguments }
    & $Flutter @arguments
    if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed.' }
  } finally {
    Pop-Location
  }

  $release = Join-Path $project 'build\windows\x64\runner\Release'
  $required = @(
    'WhaleLauncher.exe',
    'flutter_windows.dll',
    'launcher_runtime\icudtl.dat',
    'launcher_runtime\app.so',
    'launcher_runtime\flutter_assets\AssetManifest.bin'
  )
  $missing = $required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $release $_)) }
  if ($missing) {
    throw "Flutter Windows release is incomplete: $($missing -join ', ')"
  }

  $exe = Get-Item -LiteralPath (Join-Path $release 'WhaleLauncher.exe')
  if ($exe.VersionInfo.ProductVersion -ne $Version) {
    throw "WhaleLauncher.exe ProductVersion is $($exe.VersionInfo.ProductVersion), expected $Version"
  }

  Write-Output $release
} finally {
  [IO.File]::WriteAllText($pubspec, $original, $utf8)
}
