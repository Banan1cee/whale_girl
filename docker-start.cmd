@echo off
setlocal
chcp 65001 >nul
cd /d "%~dp0" || exit /b 1
docker compose version >nul 2>&1 || goto :missing
docker info --format "{{.OSType}}" | findstr /b linux >nul || goto :missing
if exist docker-update.cmd (
  call docker-update.cmd -Init || goto :failed
) else if exist compose.override.yaml (
  findstr /x /c:"# whale-managed-image" compose.override.yaml >nul && (
    docker compose up -d --no-build --wait --wait-timeout 240 || goto :failed
  ) || (
    docker compose up -d --build --wait --wait-timeout 240 || goto :failed
  )
) else (
  docker compose up -d --build --wait --wait-timeout 240 || goto :failed
)
set "WHALE_ADDRESS="
for /f "delims=" %%A in ('docker compose port whale-girl 8788') do set "WHALE_ADDRESS=%%A"
if not defined WHALE_ADDRESS goto :failed
echo 控制台已就绪，请打开 http://%WHALE_ADDRESS%/
echo 获取新配对密钥：docker compose exec whale-girl whale-linux pairing
echo 获取新密钥后，复制 pairingKey 的值。旧密钥将失效，请勿分享。
choice /c YN /n /m "现在生成配对密钥吗？[Y/N] "
if not errorlevel 1 exit /b 0
if errorlevel 2 exit /b 0
docker compose exec -T whale-girl whale-linux pairing || goto :failed
pause
exit /b 0
:missing
echo 请安装并启动 Docker Desktop，切换到 Linux 容器。
pause
exit /b 1
:failed
echo 启动或配对失败。请检查上方报错、端口和网络，运行 docker compose logs --tail 60 查看日志。
pause
exit /b 1
