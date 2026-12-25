# 返回官方 Windows SDK 的 flutter.bat（其余平台的引擎产物不解压）。
param(
  [Parameter(Mandatory = $true)]
  [ValidatePattern('^\d+\.\d+\.\d+$')]
  [string]$Version
)

$ErrorActionPreference = 'Stop'
if (-not $env:RUNNER_TEMP) { throw 'GitHub Actions RUNNER_TEMP is required.' }

$base = 'https://storage.googleapis.com/flutter_infra_release/releases'
$index = Invoke-RestMethod "$base/releases_windows.json" -TimeoutSec 30
$archive = "stable/windows/flutter_windows_${Version}-stable.zip"
$release = @($index.releases | Where-Object {
  $_.channel -eq 'stable' -and $_.version -eq $Version -and $_.archive -eq $archive
})
if ($release.Count -ne 1 -or $release[0].sha256 -notmatch '^[0-9a-f]{64}$') {
  throw "Flutter $Version is missing from the official Windows x64 release index."
}

$destination = Join-Path $env:RUNNER_TEMP "flutter-$Version"
$zip = Join-Path $env:RUNNER_TEMP "flutter-$Version.zip"
$sevenZip = Join-Path $env:ProgramFiles '7-Zip\7z.exe'
if (-not (Test-Path -LiteralPath $sevenZip -PathType Leaf)) { throw '7-Zip is missing from the Windows runner.' }

try {
  & curl.exe --fail --silent --show-error --retry 2 --connect-timeout 10 --max-time 90 -o $zip "$base/$archive" | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "Flutter SDK download failed: $LASTEXITCODE" }
  if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ine $release[0].sha256) {
    throw "Flutter $Version SDK archive failed its SHA-256 check."
  }

  $engine = 'flutter/bin/cache/artifacts/engine'
  & $sevenZip x $zip "-o$destination" -y -bd -bb0 `
    "-x!$engine/android*" "-x!$engine/ios*" "-x!$engine/darwin*" "-x!$engine/linux*" `
    "-x!$engine/windows-arm64*" `
    '-x!flutter/bin/cache/flutter_web_sdk' | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "Flutter SDK extraction failed: $LASTEXITCODE" }

  $flutter = Join-Path $destination 'flutter\bin\flutter.bat'
  if (-not (Test-Path -LiteralPath $flutter -PathType Leaf)) { throw 'Flutter executable missing.' }
  $flutter
} finally {
  Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
}
