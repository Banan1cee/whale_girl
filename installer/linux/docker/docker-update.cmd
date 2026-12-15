@echo off
powershell.exe -NoProfile -File "%~dp0docker-update.ps1" %*
exit /b %errorlevel%
