@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

title StudyMedTest backup

echo.
echo [backup] scripts\backup-prod-to-local.ps1 via PuTTY plink/pscp
echo [backup] VPS snapshot + download ~200 MiB - often 10-25 min; live line shows waiting mm:ss
echo.
if not exist "%~dp0scripts\backup-prod-to-local.ps1" (
  echo [ERROR] backups\scripts\backup-prod-to-local.ps1 missing
  pause
  exit /b 1
)
if not exist "%~dp0backup.local.env" (
  echo.
  echo [ERROR] backups\backup.local.env missing
  echo Copy backups\backup.local.env.example to backups\backup.local.env
  echo Set VPS_ROOT_PASSWORD. BACKUP_DEST empty = this folder.
  echo.
  pause
  exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\backup-prod-to-local.ps1" %*
set ERR=%ERRORLEVEL%
if %ERR% neq 0 (
  echo.
  echo [ERROR] exit %ERR%
  pause
)
exit /b %ERR%
