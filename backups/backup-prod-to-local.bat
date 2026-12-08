@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

title StudyMedTest backup

if not exist "%~dp0backup.local.env" (
  echo.
  echo [ERROR] backups\backup.local.env missing
  echo Copy backups\backup.local.env.example to backups\backup.local.env
  echo Set VPS_ROOT_PASSWORD. BACKUP_DEST empty = this folder.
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
