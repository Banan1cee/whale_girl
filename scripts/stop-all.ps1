# 鲸鲸 · 一键终止所有
# 停掉：本目录的鲸鲸服务与微信桥接，并写 data\PAUSED 防止被启动器自动拉起
# 桌面内核通过原启动器保存并停止，不关闭启动器窗口。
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
Set-Location -LiteralPath $root -ErrorAction Stop
# 自定义目录只决定文件位置。入口和启动器标识始终按安装目录匹配。
function Resolve-WhaleHome([string]$Value) {
  $text = $Value.Trim()
  if (-not $text) { return '' }
  if ($text -eq '~') { return $profileDir }
  if ($text.StartsWith('~/')) { return [IO.Path]::GetFullPath((Join-Path $profileDir $text.Substring(2))) }
  return [IO.Path]::GetFullPath([IO.Path]::Combine($root, $text))
}
try {
  # 与 platform.resolveRuntimePaths 一致，任一项覆盖都会让另一项采用 XDG 布局。
  $profileDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { [Environment]::GetFolderPath('UserProfile') }
  $dataDir = Resolve-WhaleHome $env:WHALE_DATA_HOME
  $configDir = Resolve-WhaleHome $env:WHALE_CONFIG_HOME
  $useXdg = [bool]($dataDir -or $configDir)
  if (-not $useXdg) {
    $dataDir = Join-Path $root 'data'
    $configDir = $dataDir
  } elseif (-not $dataDir) {
    $base = Resolve-WhaleHome $env:XDG_DATA_HOME
    if (-not $base) { $base = Join-Path $profileDir '.local\share' }
    $dataDir = Join-Path $base 'whale-girl'
  } elseif (-not $configDir) {
    $base = Resolve-WhaleHome $env:XDG_CONFIG_HOME
    if (-not $base) { $base = Join-Path $profileDir '.config' }
    $configDir = Join-Path $base 'whale-girl'
  }
} catch { exit 1 }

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
  # 父目录可能来自 8.3 格式的 TEMP，后续目录则保留长名。PowerShell 会把
  # 脚本路径展开。只接受能还原到本安装目录的写法，重复登记仍由下方拒绝。
  if ($shortRoot -and $shortRoot -ine $rootFull) {
    $parts = $shortRoot.Split('\')
    $longParts = $rootFull.Split('\')
    if ($parts.Length -eq $longParts.Length) {
      for ($i = $parts.Length - 1; $i -gt 0; $i--) {
        if ($parts[$i] -ieq $longParts[$i]) { continue }
        $parts[$i] = $longParts[$i]
        $mixed = $parts -join '\'
        if ($rootMatches -notcontains $mixed -and [IO.Path]::GetFullPath($mixed) -ieq $rootFull) {
          $rootMatches += $mixed
        }
      }
    }
  }
} catch { }

function Say($msg, $color = 'Gray') {
  if (-not $Quiet) { Write-Host $msg -ForegroundColor $color }
}

Say ''
Say '  ==========================================' 'Cyan'
Say '    正在终止鲸鲸的所有进程' 'Cyan'
Say '  ==========================================' 'Cyan'
Say ''

$patterns = @(
  @{ Match = 'bridge\__main__.py'; Label = '微信桥接'; Names = @('python.exe', 'pythonw.exe') },
  @{ Match = 'server.js';            Label = '鲸鲸服务'; Names = @('node.exe') }
)

# Node 的 os.hostname() 可能返回长于 Windows 短机器名的完整 DNS 主机名。
function Test-LocalLockHost($Name) {
  if ($Name -isnot [string] -or [string]::IsNullOrWhiteSpace($Name)) { return $false }
  if ([string]::Equals($Name, [Environment]::MachineName, [StringComparison]::OrdinalIgnoreCase)) { return $true }
  try {
    return [string]::Equals($Name, [System.Net.Dns]::GetHostName(), [StringComparison]::OrdinalIgnoreCase)
  } catch { return $false }
}

function Test-RelativeBridgeOwner($Process) {
  # CIM 不提供其他进程的工作目录。只信任本目录解释器，或本次桥接启动写入的就绪记录。
  try {
    if ($Process.ExecutablePath) {
      $bundled = Join-Path $root ('runtime\python\' + $Process.Name)
      if ([IO.Path]::GetFullPath($Process.ExecutablePath) -ieq [IO.Path]::GetFullPath($bundled)) { return $true }
    }
    # 可共享的外置就绪记录无法证明相对入口来自本安装目录。
    if ($useXdg -or -not $Process.CreationDate) { return $false }
    $ready = Get-Content -LiteralPath (Join-Path $dataDir 'bridge-ready.json') -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ([int]$ready.pid -ne [int]$Process.ProcessId -or -not $ready.readyAt) { return $false }
    # 就绪文件只存到整秒，早于进程的旧 PID 不能用作凭据。
    $started = [datetime]$Process.CreationDate
    $at = [datetime]$ready.readyAt
    return $at.AddSeconds(1) -gt $started -and $at -le [datetime]::Now
  } catch { return $false }
}

function Find-Targets {
  $found = @()
  $procs = Get-CimInstance Win32_Process -ErrorAction Stop
  foreach ($p in $patterns) {
    foreach ($proc in $procs) {
      if (-not $proc.CommandLine) { continue }
      if ($proc.ProcessId -eq $PID) { continue }
      if ($proc.Name -notin $p.Names) { continue }
      if ($proc.CommandLine.Replace('/', '\') -notlike ('*' + $p.Match + '*')) { continue }
      # 命令行可能只有父目录是 8.3 短名。按完整入口文件核对，不能靠目录子串猜测。
      $entryRoot = $null
      $suffix = '\' + $p.Match
      $entry = [IO.Path]::GetFullPath((Join-Path $root $p.Match))
      $isBridge = $p.Match -eq 'bridge\__main__.py'
      $argIndex = 0
      foreach ($part in [regex]::Matches($proc.CommandLine, '(?:^|\s)(?:"([^"]+)"|([^\s"]+))(?=\s|$)')) {
        $arg = ($part.Groups[1].Value + $part.Groups[2].Value).Replace('/', '\')
        if ($isBridge) {
          # 只认 Python 入口参数，不能把其他脚本的参数当成桥接。
          $argIndex++
          if ($argIndex -eq 1 -or $arg -cmatch '^-[uBEIsSOq]+$') { continue }
          if ($arg -in @('bridge\__main__.py', '.\bridge\__main__.py')) {
            if (Test-RelativeBridgeOwner $proc) { $entryRoot = $rootFull }
            break
          }
          if ($arg -notmatch '^[a-z]:\\' -or -not $arg.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { break }
          try {
            if ([IO.Path]::GetFullPath($arg) -ieq $entry) { $entryRoot = $arg.Substring(0, $arg.Length - $suffix.Length) }
          } catch { }
          break
        }
        # 其他脚本的参数即使包含本目录 server.js，也不能算作本目录入口。
        $argIndex++
        if ($argIndex -eq 1 -or $arg -match '^--(?:no-warnings|enable-source-maps|trace-warnings|max-old-space-size=\d+)$') { continue }
        if ($arg -notin @('server.js', '.\server.js') -and -not $arg.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { break }
        # deploy.ps1 从安装目录的 runtime\node.exe 启动相对路径，仍须通过后面的数据锁和健康检查。
        if ($arg -in @('server.js', '.\server.js') -and $p.Match -eq 'server.js' -and $proc.ExecutablePath -and
            [IO.Path]::GetFullPath($proc.ExecutablePath) -ieq [IO.Path]::GetFullPath((Join-Path $root 'runtime\node.exe'))) {
          $entryRoot = $rootFull
          break
        }
        if ($arg -notmatch '^[a-z]:\\') { break }
        try {
          if ([IO.Path]::GetFullPath($arg) -ieq $entry) {
            $entryRoot = $arg.Substring(0, $arg.Length - $suffix.Length)
            break
          }
        } catch { }
        break
      }
      if (-not $entryRoot) { continue }
      $found += [pscustomobject]@{
        Pid = $proc.ProcessId
        EntryRoot = $entryRoot
        Label = $p.Label
        Desktop = $proc.CommandLine -match '(?:^|\s)"?--desktop-pipe"?(?:\s|$)'
      }
    }
  }
  return $found
}

# 复用 PhoneControl 的本机鉴权和安装目录标识，不将凭据传给子进程或写进日志。
function Request-DesktopStop([int]$KernelPid) {
  # 启动器按实际启动目录注册；长路径与 8.3 路径可能指向同一目录，但标识不同。
  $files = @()
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    foreach ($candidate in $rootMatches) {
      $bytes = [Text.Encoding]::UTF8.GetBytes($candidate.ToUpperInvariant())
      $id = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
      $path = Join-Path $env:LOCALAPPDATA "WhaleGirlRemoteConsole\launcher-$id.json"
      if (Test-Path -LiteralPath $path -PathType Leaf) { $files += @{ Path = $path; Id = $id } }
    }
  } finally { $sha.Dispose() }
  if ($files.Count -ne 1) { return $false }
  $target = Get-Content -LiteralPath $files[0].Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
  $fields = @($target.PSObject.Properties.Name)
  if ($fields.Count -ne 2 -or $target.key -isnot [string] -or $target.key -cnotmatch '^[A-F0-9]{64}\z') { return $false }
  $client = $null
  try {
    if ($fields -contains 'pipe') {
      # 地址只允许本机和本安装目录。管道不存在或超时也不能改用旧端口重放停机。
      $pattern = '^whale-launcher-' + $files[0].Id + '-[A-F0-9]{32}\z'
      if ($target.pipe -isnot [string] -or $target.pipe -cnotmatch $pattern) { return $false }
      $client = [IO.Pipes.NamedPipeClientStream]::new('.', $target.pipe, [IO.Pipes.PipeDirection]::InOut,
        [IO.Pipes.PipeOptions]::Asynchronous, [Security.Principal.TokenImpersonationLevel]::Identification)
      $client.Connect(2500)
      $stream = $client
    } else {
      if (($target.port -isnot [int] -and $target.port -isnot [long]) -or
          $target.port -lt 1 -or $target.port -gt 65535) { return $false }
      $client = New-Object Net.Sockets.TcpClient
      $connection = $client.ConnectAsync('127.0.0.1', [int]$target.port)
      if (-not $connection.Wait(2500)) { return $false }
      $stream = $client.GetStream()
    }
    $request = @{ action = 'stop-owned-kernel'; payload = @{ pid = $KernelPid } } | ConvertTo-Json -Compress
    $message = [Text.Encoding]::UTF8.GetBytes($target.key + ' ' + $request + [char]10)
    if (-not $stream.WriteAsync($message, 0, $message.Length).Wait(2500)) { return $false }
    $buffer = New-Object byte[] 4096
    $length = 0
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
      if ($length -eq $buffer.Length -or $watch.ElapsedMilliseconds -ge 25000) { return $false }
      $pending = $stream.ReadAsync($buffer, $length, $buffer.Length - $length)
      if (-not $pending.Wait([Math]::Max(1, [int](25000 - $watch.ElapsedMilliseconds)))) { return $false }
      $read = $pending.Result
      $length += $read
    } while ($read -gt 0)
    $result = [Text.Encoding]::UTF8.GetString($buffer, 0, $length) | ConvertFrom-Json -ErrorAction Stop
    return ($result.ok -is [bool] -and $result.ok -and
      ($result.pid -is [int] -or $result.pid -is [long]) -and $result.pid -eq $KernelPid)
  } finally { if ($client) { $client.Dispose() } }
}

function Read-WhaleServerLock([int]$KernelPid) {
  $owner = Get-Content -LiteralPath (Join-Path $dataDir '.data.lock') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
  if ($owner -is [array] -or $owner.version -ne 1 -or -not (Test-LocalLockHost $owner.host) -or
      ($owner.pid -isnot [int] -and $owner.pid -isnot [long]) -or $owner.pid -ne $KernelPid -or
      ($owner.PSObject.Properties['purpose'] -and $owner.purpose -cne 'server')) {
    throw '无法确认本目录的数据锁身份'
  }
  return $owner
}

# 停止前先保存当前记忆；失败时保留服务，避免强杀丢掉尚未写盘的数据。
$services = @(Find-Targets | Where-Object { $_.Label -eq '鲸鲸服务' })
$serviceIds = @($services | ForEach-Object { [int]$_.Pid })
$desktopStopped = $false
if ($useXdg -and $services.Count -eq 0) {
  Say '  自定义目录没有可核对入口和数据锁的内核，未执行暂停或终止。' 'Yellow'
  exit 1
}
if ($services.Count -eq 0 -and (Test-Path -LiteralPath (Join-Path $dataDir '.data.lock'))) {
  # 即使命令行不可见，也不能把持有数据锁的内核误判成已经停止。
  try {
    $owner = Get-Content -LiteralPath (Join-Path $dataDir '.data.lock') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($owner.version -ne 1 -or -not (Test-LocalLockHost $owner.host) -or [int]$owner.pid -le 0 -or
        (Get-Process -Id ([int]$owner.pid) -ErrorAction SilentlyContinue)) { throw 'busy' }
  } catch {
    Say '  数据目录仍忙或无法核对进程，请从启动器停止内核。' 'Yellow'
    exit 1
  }
}
if ($services.Count -gt 1) {
  Say '  发现多个内核，无法确认归属，请从启动器停止内核。' 'Yellow'
  exit 1
} elseif ($services.Count -eq 1 -and $services[0].Desktop) {
  try {
    $owner = Read-WhaleServerLock $serviceIds[0]
    if ($owner.transport -eq 'http') { throw 'lock' }
    if ($rootMatches -notcontains $services[0].EntryRoot) { $rootMatches += $services[0].EntryRoot }
    if (-not (Request-DesktopStop $serviceIds[0])) { throw 'stop' }
    if (@(Find-Targets).Count -ne 0) { throw 'running' }
    $desktopStopped = $true
  } catch {
    Say '  未确认桌面内核已安全停止，请从启动器停止内核。没有执行强制终止。' 'Yellow'
    exit 1
  }
} elseif ($serviceIds.Count -gt 0) {
  try {
    $owner = Read-WhaleServerLock $serviceIds[0]
    $port = 0
    try {
      $value = [int](Get-Content -LiteralPath (Join-Path $dataDir 'server-port.txt') -Raw -ErrorAction Stop)
      if ($value -gt 0 -and $value -lt 65536) { $port = $value }
    } catch { }
    if (-not $port) { throw '未发现 HTTP 监听记录。若使用桌面本地连接，请从启动器停止内核后再运行此脚本。' }
    $headers = @{}
    # 旧版锁没有实例字段。新版锁缺失或损坏时不能降级成只认 PID。
    if ($owner.PSObject.Properties['transport'] -or $owner.PSObject.Properties['instanceId']) {
      if ($owner.transport -cne 'http' -or $owner.instanceId -isnot [string] -or $owner.instanceId -cnotmatch '^[a-f0-9]{32}\z') {
        throw '无法确认本目录的数据锁身份'
      }
      $headers['X-Whale-Expected-Instance'] = $owner.instanceId
    }
    $probe = Invoke-WebRequest -UseBasicParsing -Headers $headers -Uri "http://127.0.0.1:$port/healthz" -MaximumRedirection 0 -TimeoutSec 3 -ErrorAction Stop
    $health = $probe.Content | ConvertFrom-Json -ErrorAction Stop
    if ($health.ok -isnot [bool] -or -not $health.ok -or $health.up -isnot [bool] -or -not $health.up -or
        $health.service -cne 'whale-girl' -or ($health.pid -isnot [int] -and $health.pid -isnot [long]) -or
        $health.pid -ne $owner.pid -or ($owner.instanceId -and $probe.Headers['X-Whale-Instance'] -cne $owner.instanceId)) {
      throw '无法确认本目录的内核身份'
    }
    # 与 loadConfig 一样，只有当前文件不存在才允许回退到同一安装根的旧配置。
    try {
      $configPath = Join-Path $configDir 'config.json'
      $legacyPath = Join-Path $root 'config.json'
      if (-not (Test-Path -LiteralPath $configPath -ErrorAction Stop) -and
          (Test-Path -LiteralPath $legacyPath -PathType Leaf -ErrorAction Stop)) {
        $configPath = $legacyPath
      }
      $rawConfig = Get-Content -LiteralPath $configPath -Encoding UTF8 -Raw -ErrorAction Stop
      if ($rawConfig -notmatch '^\s*\{') { throw 'config' }
      $settings = $rawConfig | ConvertFrom-Json -ErrorAction Stop
      $token = $settings.gateway.wechat.inboundToken
      if ($null -eq $token) { $token = 'change-me-wechat' }
      if ($token -isnot [string] -or $token -match '[\r\n]') { throw 'token' }
    } catch { throw '无法安全读取内核配置' }
    # 探测期间内核可能已重启。再次确认数据锁，不能把令牌发给接替者。
    $current = Read-WhaleServerLock $serviceIds[0]
    if ($current.instanceId -cne $owner.instanceId -or $current.transport -cne $owner.transport -or
        $current.token -cne $owner.token -or $current.startedAt -ne $owner.startedAt) {
      throw '内核数据锁已变更'
    }
    if ($token) { $headers['x-bot-token'] = $token }
    $response = Invoke-WebRequest -UseBasicParsing -MaximumRedirection 0 -Headers $headers -Uri "http://127.0.0.1:$port/api/runtime/prepare-stop" -Method Post -ContentType 'application/json' -Body '{}' -TimeoutSec 10 -ErrorAction Stop
    $saved = $response.Content | ConvertFrom-Json -ErrorAction Stop
    if ($saved.ok -isnot [bool] -or -not $saved.ok -or
        ($owner.instanceId -and $response.Headers['X-Whale-Instance'] -cne $owner.instanceId)) { throw '记忆保存失败' }
    Say '  · 最新记忆已保存并备份'
  } catch {
    Say ('  保存未完成，已取消终止，服务保留运行：' + $_.Exception.Message) 'Yellow'
    exit 1
  }
}

# 1) 确认目标并完成保存后才允许暂停。失败时不遗留新标记，也不清掉原有暂停。
try {
  New-Item -ItemType Directory -Path $dataDir -Force -ErrorAction Stop | Out-Null
  Set-Content -LiteralPath (Join-Path $dataDir 'PAUSED') -Value ([string](Get-Date -Format 'o')) -Encoding UTF8 -ErrorAction Stop
  Say '  · 已写入数据目录的 PAUSED（防止自动重启）'
} catch {
  Say ('  ! 无法写入暂停标记，不执行强制终止：' + $_.Exception.Message) 'Yellow'
  exit 1
}

if ($desktopStopped) {
  Say '  启动器已确认保存并停止，手动启动或重启桥接即可恢复。' 'Green'
  exit 0
}

# 2) 多轮清扫：杀父进程的时候可能正好有子进程在启动，多扫两遍才干净
$killed = New-Object System.Collections.ArrayList
for ($pass = 1; $pass -le 3; $pass++) {
  $targets = @(Find-Targets | Sort-Object Pid -Unique)
  if ($targets.Count -eq 0) { break }
  foreach ($t in $targets) {
    if ($t.Pid -eq $PID) { continue }
    if ($t.Desktop -or ($t.Label -eq '鲸鲸服务' -and $serviceIds -notcontains [int]$t.Pid)) { continue }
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
  exit 1
}
Say ''
Say '  恢复方法：在启动器点「启动」或「重启桥接」，桥接启动成功后会清掉数据目录的 PAUSED。'
Say ''
