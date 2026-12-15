param([switch]$Init)
$ErrorActionPreference = 'Stop'
function Invoke-WhaleDocker {
  & docker @args
  if ($LASTEXITCODE) { throw "Docker command failed ($LASTEXITCODE)" }
}
if (!(Test-Path compose.yaml)) { throw 'Run from the existing Compose directory.' }
$override = 'compose.override.yaml'
if ((Test-Path compose.override.yml) -or (Test-Path docker-compose.override.yml) -or
    ((Test-Path $override) -and (Get-Content $override -First 1) -ne '# whale-managed-image')) {
  throw 'Custom Compose override detected. Keep it and upgrade manually.'
}
$model = (Invoke-WhaleDocker compose config --format json | Out-String) | ConvertFrom-Json
$service = $model.services.'whale-girl'
$profile = $service.environment.WHALE_LINUX_PROFILE
$image = switch ($profile) {
  'server-browser' { '@BROWSER@' }
  'server-headless' { '@HEADLESS@' }
  default { throw 'Unknown Whale deployment.' }
}
$old = Invoke-WhaleDocker compose ps -aq whale-girl
if (!$old -and !$Init) { throw 'No prior deployment. Use the full package.' }
if ($Init -and (Test-Path $override) -and $service.image -like "ghcr.io/whalegirl12/whale_girl:$($profile.Substring(7))-*@sha256:*") {
  $image = $service.image
}
if ($image -notmatch '@sha256:[a-f0-9]{64}$') { throw 'Candidate has no published image digest.' }
$tmp = Join-Path $PWD ("whale-image-" + [guid]::NewGuid() + ".yaml")
function Write-WhaleImage([string]$ref) {
  @('# whale-managed-image','services:','  whale-girl:',"    image: $ref") | Set-Content -LiteralPath $tmp -Encoding ascii
}
function Start-WhaleImage {
  Invoke-WhaleDocker compose -f compose.yaml -f $tmp up -d --no-build --pull never --wait --wait-timeout 240 whale-girl
}
try {
  Write-WhaleImage $image
  Invoke-WhaleDocker compose -f compose.yaml -f $tmp pull whale-girl
  Invoke-WhaleDocker image inspect $image | Out-Null
  if ($old) {
    $previous = Invoke-WhaleDocker inspect --format '{{.Image}}' $old
    $rollback = "whale-girl:rollback-$old"
    Invoke-WhaleDocker image tag $previous $rollback
  }
  try { Start-WhaleImage }
  catch {
    if ($old) {
      Write-Warning 'Upgrade failed. Restoring previous image.'
      Write-WhaleImage $rollback
      Start-WhaleImage
    }
    throw
  }
  Move-Item -LiteralPath $tmp -Destination $override -Force
} finally {
  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp }
}
