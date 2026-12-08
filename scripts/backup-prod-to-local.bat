@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0.."

title StudyMedTest backup

if not exist "%~dp0backup.local.env" (
  echo.
  echo [ERROR] scripts\backup.local.env missing
  echo Copy scripts\backup.local.env.example to scripts\backup.local.env
  echo Set VPS_ROOT_PASSWORD and BACKUP_DEST.
  echo.
  pause
  exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0backup-prod-to-local.ps1" %*
set ERR=%ERRORLEVEL%
if %ERR% neq 0 (
  echo.
  echo [ERROR] exit %ERR%
  pause
)
exit /b %ERR%
