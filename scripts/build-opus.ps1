# 在 VS 2022 x64 开发者终端执行。只生成候选 DLL，不直接替换仓库运行库。
param(
  [Parameter(Mandatory)][string]$Archive,
  [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath $Archive).Path
if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne '6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1') {
  throw '需要官方 opus-1.6.1.tar.gz'
}
if (Test-Path -LiteralPath $Output) { throw '请指定一个未使用的输出目录' }
$work = New-Item -Path $Output -ItemType Directory
Push-Location -LiteralPath $work.FullName
try {
  tar.exe -xzf $source
  if ($LASTEXITCODE) { throw '解压失败' }
  # 保留上游断言及行号，避免 MSVC 将构建者的绝对路径嵌入每一处诊断。
  $arch = (Resolve-Path -LiteralPath 'opus-1.6.1/celt/arch.h').Path
  $code = [IO.File]::ReadAllText($arch)
  [IO.File]::WriteAllText($arch, $code.Replace('celt_fatal(str, __FILE__,', 'celt_fatal(str, "libopus",'))
  cmake -G Ninja -S opus-1.6.1 -B build -DCMAKE_BUILD_TYPE=MinSizeRel `
    -DOPUS_DISABLE_INTRINSICS=ON -DOPUS_BUILD_SHARED_LIBRARY=OFF -DOPUS_HARDENING=ON `
    '-DCMAKE_C_FLAGS_MINSIZEREL=/O1 /DNDEBUG /Gy /Gw /Brepro /guard:cf'
  if ($LASTEXITCODE) { throw 'CMake 配置失败' }
  cmake --build build --target opus --parallel 4
  if ($LASTEXITCODE) { throw '编译失败' }
  # 只保留四个入口引用的代码，避免将编码器和工具一起分发。
  link.exe /dll /machine:x64 /out:whale_opus.dll /nologo /opt:ref /opt:icf /brepro /guard:cf /dynamicbase /nxcompat `
    /export:opus_decoder_create /export:opus_decode /export:opus_decoder_destroy /export:opus_get_version_string build/opus.lib
  if ($LASTEXITCODE) { throw '链接失败' }
  $bytes = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath 'whale_opus.dll').Path)
  if ([Text.Encoding]::ASCII.GetString($bytes) -match '[A-Za-z]:[\\/]') { throw '解码库含构建机路径' }
  Copy-Item -LiteralPath opus-1.6.1/COPYING -Destination .
  Get-FileHash -LiteralPath whale_opus.dll -Algorithm SHA256
} finally {
  Pop-Location
}
