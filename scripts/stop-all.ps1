# 鲸鲸 · 一键终止所有
# 停掉：本目录的鲸鲸服务与微信桥接，并写 data\PAUSED 防止被启动器自动拉起
# 不关闭启动器窗口：请先关掉启动器，再运行 powershell -File scripts\stop-all.ps1
param(
  [switch]$Quiet,
  [string]$AppRoot = ''
)

$utf8 = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = $utf8 } catch { }
$OutputEncoding = $utf8

$ErrorActionPreference = 'Continue'

$root = if ($AppRoot) { [IO.Path]::GetFullPath($AppRoot) } else { Split-Path -Parent $PSScriptRoot }
if (-not $root) { $root = (Get-Location).Path }
Set-Location $root
$dataDir = Join-Path $root 'data'

# GetFullPath 会把 RUNNER~1 这类 8.3 短路径展开成长路径，而进程命令行可能仍保留
# 启动时的短路径。两种写法都按同一个安装目录处理，避免把本目录服务误判为未运行。
$rootMatches = @()
if ($AppRoot -and [IO.Path]::IsPathRooted($AppRoot)) {
  $rootMatches += $AppRoot.Trim().TrimEnd('\')
}
$rootFull = $root.Trim().TrimEnd('\')
if ($rootFull -and ($rootMatches -notcontains $rootFull)) { $rootMatches += $rootFull }
try {
  $shortRoot = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($root).ShortPath
  if ($shortRoot -and ($rootMatches -notcontains $shortRoot)) { $rootMatches += $shortRoot }
} catch { }

function Say($msg, $color = 'Gray') {
  if (-not $Quiet) { Write-Host $msg -ForegroundColor $color }
}

Say ''
Say '  ==========================================' 'Cyan'
Say '    正在终止鲸鲸的所有进程' 'Cyan'
Say '  ==========================================' 'Cyan'
Say ''

# 1) 先立暂停标记：启动器看到它就不会再把桥接拉起来
try {
  New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
  Set-Content -LiteralPath (Join-Path $dataDir 'PAUSED') -Value ([string](Get-Date -Format 'o')) -Encoding UTF8
  Say '  · 已写入 data\PAUSED（防止自动重启）'
} catch {
  Say ('  ! 写 PAUSED 失败：' + $_.Exception.Message) 'Yellow'
}

$patterns = @(
  @{ Match = 'bridge\__main__.py'; Label = '微信桥接' },
  @{ Match = 'server.js';            Label = '鲸鲸服务' }
)

function Find-Targets {
  $found = @()
  $procs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue
  foreach ($p in $patterns) {
    foreach ($proc in $procs) {
      if (-not $proc.CommandLine) { continue }
      if ($proc.ProcessId -eq $PID) { continue }
      if ($proc.CommandLine -notlike ('*' + $p.Match + '*')) { continue }
      # 必须属于本项目，避免误伤同名的别的 node / python
      $underRoot = $proc.CommandLine.IndexOf($root, [StringComparison]::OrdinalIgnoreCase) -ge 0
      if (-not $underRoot) {
        foreach ($rootMatch in $rootMatches) {
          if ($proc.CommandLine.IndexOf([string]$rootMatch, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $underRoot = $true
            break
          }
        }
      }
      if (-not $underRoot) { continue }
      # 别碰 DeepSeek Harness 自己的子进程，只杀真正跑 server.js 的那个
      if ($proc.Name -eq 'DSH Desktop.exe' -and $p.Match -ne 'server.js') { continue }
      $found += [pscustomobject]@{ Pid = $proc.ProcessId; Label = $p.Label }
    }
  }
  return $found
}

# 停止前先保存当前记忆；失败时保留服务，避免强杀丢掉尚未写盘的数据。
$port = 0
try {
  $value = [int](Get-Content -LiteralPath (Join-Path $dataDir 'server-port.txt') -Raw -ErrorAction Stop)
  if ($value -gt 0 -and $value -lt 65536) { $port = $value }
} catch { }
$serviceIds = @(Find-Targets | Where-Object { $_.Label -eq '鲸鲸服务' } | ForEach-Object { [int]$_.Pid })
if ($serviceIds.Count -gt 0) {
  try {
    if (-not $port) { throw '未发现 HTTP 监听记录。若使用桌面本地连接，请从启动器停止内核后再运行此脚本。' }
    $health = Invoke-RestMethod -Uri "http://127.0.0.1:$port/healthz" -TimeoutSec 3 -ErrorAction Stop
    if ($health.ok -ne $true -or $health.up -ne $true -or $health.service -ne 'whale-girl' -or -not $health.pid -or $serviceIds -notcontains [int]$health.pid) {
      throw '无法确认本目录的内核身份'
    }
    $lockFile = Join-Path $dataDir '.data.lock'
    $owner = Get-Content -LiteralPath $lockFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    if ($owner.version -ne 1 -or -not $owner.pid -or -not $owner.host) { throw '无法确认本目录的数据锁身份' }
    if (([string]$owner.host) -ine ([Environment]::MachineName)) { throw '数据锁来自另一台主机' }
    if ([int]$owner.pid -ne [int]$health.pid) { throw '无法确认本目录的数据锁身份' }
    $configPath = Join-Path $root 'data\config.json'
    if (-not (Test-Path -LiteralPath $configPath)) { $configPath = Join-Path $root 'config.json' }
    $settings = Get-Content -LiteralPath $configPath -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json
    $token = if ($null -ne $settings.gateway.wechat.inboundToken) { [string]$settings.gateway.wechat.inboundToken } else { 'change-me-wechat' }
    $headers = @{}
    if ($token) { $headers['x-bot-token'] = $token }
    $saved = Invoke-RestMethod -Headers $headers -Uri "http://127.0.0.1:$port/api/runtime/prepare-stop" -Method Post -ContentType 'application/json' -Body '{}' -TimeoutSec 10 -ErrorAction Stop
    if (-not $saved.ok) { throw '记忆保存失败' }
    Say '  · 最新记忆已保存并备份'
  } catch {
    Say ('  保存未完成，已取消终止，服务保留运行：' + $_.Exception.Message) 'Yellow'
    exit 1
  }
}

# 2) 多轮清扫：杀父进程的时候可能正好有子进程在启动，多扫两遍才干净
$killed = New-Object System.Collections.ArrayList
for ($pass = 1; $pass -le 3; $pass++) {
  $targets = @(Find-Targets | Sort-Object Pid -Unique)
  if ($targets.Count -eq 0) { break }
  foreach ($t in $targets) {
    if ($t.Pid -eq $PID) { continue }
    $null = & taskkill.exe /PID $t.Pid /T /F 2>&1
    if ($LASTEXITCODE -eq 0) {
      [void]$killed.Add(('{0} pid {1}' -f $t.Label, $t.Pid))
      Say ('  · 已停止 ' + $t.Label + ' pid ' + $t.Pid)
    }
  }
  Start-Sleep -Milliseconds 700
}

# 3) 确认结果
Start-Sleep -Milliseconds 700
$left = @(Find-Targets | Sort-Object Pid -Unique)

Say ''
if ($left.Count -eq 0) {
  if ($killed.Count -eq 0) {
    Say '  没有在跑的东西，已经是停着的状态。' 'Green'
  } else {
    Say ('  已全部终止，共 ' + $killed.Count + ' 个进程。') 'Green'
  }
} else {
  Say '  还有没停干净的：' 'Yellow'
  foreach ($x in $left) { Say ('    - ' + $x.Label + ' pid ' + $x.Pid) 'Yellow' }
  Say '  再运行一次这个脚本，或者用任务管理器结束。' 'Yellow'
}
Say ''
Say '  恢复方法：重新打开 WhaleLauncher.exe 点「启动」（它会清掉 data\PAUSED）'
Say ''
