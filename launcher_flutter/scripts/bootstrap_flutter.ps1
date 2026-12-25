# Flutter SDK bootstrap.
# The SDK is intentionally not downloaded by the repository. Install Flutter,
# put it on PATH, then run this from launcher_flutter/.
$ErrorActionPreference = 'Stop'
$flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $flutter) {
  throw 'Flutter SDK not found on PATH. Install the stable SDK and rerun this script.'
}
Write-Host "Using $($flutter.Source)"
flutter --version
flutter create --platforms=windows,linux,macos --project-name whale_launcher --org com.whalegirl .
flutter pub get
Write-Host 'Platform runners generated. Existing lib/, test/, and pubspec.yaml were kept by Flutter create.'
