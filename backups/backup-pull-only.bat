@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"
title StudyMedTest backup (pull only)
if not exist "%~dp0scripts\backup-prod-to-local.ps1" (
  echo [ERROR] backups\scripts\backup-prod-to-local.ps1 missing
  pause
  exit /b 1
)
if not exist "%~dp0backup.local.env" (
  echo [ERROR] backups\backup.local.env missing
  pause
  exit /b 1
)
echo.
echo Pull latest snapshot from VPS only (no remote backup_prod.sh)
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\backup-prod-to-local.ps1" -PullOnly %*
set ERR=%ERRORLEVEL%
if %ERR% neq 0 (
  echo [ERROR] exit %ERR%
  pause
)
exit /b %ERR%
