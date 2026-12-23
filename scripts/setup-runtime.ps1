# 本地兼容入口。已有运行库只校验，显式传入 FFmpeg 时才构建。
param([string]$FFmpegExe = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$node = Join-Path $root 'runtime\node.exe'
$python = Join-Path $root 'runtime\python\python.exe'
if ($FFmpegExe) {
  & (Join-Path $PSScriptRoot 'build-runtime.ps1') -FFmpegExe $FFmpegExe
  if ($LASTEXITCODE -ne 0) { throw 'Windows 运行库构建失败。' }
}
if (-not (Test-Path -LiteralPath $node) -or -not (Test-Path -LiteralPath $python)) {
  throw '源码不含运行库。请使用完整安装包，或参考 docs/打包与签名.md 准备依赖后传入 -FFmpegExe。'
}
& $node (Join-Path $PSScriptRoot 'runtime-integrity.js')
if ($LASTEXITCODE -ne 0) { throw '运行库校验失败，请检查或重新构建 runtime 目录。' }
& $node -v
& $python -B -c "import wechatauto, psutil, win32com; print('Python bridge imports ok')"
if ($LASTEXITCODE -ne 0) { throw 'Python 桥接依赖加载失败。' }
Write-Host '运行库已就绪。' -ForegroundColor Green
