$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here "backup-progress.ps1")
$cfgPath = Join-Path (Split-Path $here -Parent) "backup.local.env"
if (-not (Test-Path $cfgPath)) { Write-Host "SKIP integration (no backup.local.env)"; exit 0 }
$cfg = Read-DotEnv $cfgPath
if (-not $cfg.VPS_ROOT_PASSWORD) { Write-Host "SKIP integration (no password)"; exit 0 }
$plinkCfg = Get-CfgHashtable $cfg
$pw = $cfg.VPS_ROOT_PASSWORD
Write-Host "integration: plink echo" -ForegroundColor Cyan
$r = Invoke-PlinkCmd "echo INTEGRATION_OK" $plinkCfg $pw -Quiet
if ($r -notmatch "INTEGRATION_OK") { throw "echo failed: $r" }
Write-Host "integration: Get-RemotePathSizes" -ForegroundColor Cyan
$link = (Invoke-PlinkCmd "readlink -f /home/medtest/backups/cold-staging/latest" $plinkCfg $pw -Quiet).Trim()
$base = "$link/minio_data.tar.gz"
$sizes = Get-RemotePathSizes $plinkCfg $pw @{ "minio_data.tar.gz" = $base }
if (-not $sizes.ContainsKey("minio_data.tar.gz")) { throw "size map empty" }
Write-Host ("integration: minio " + (Format-DataSize $sizes["minio_data.tar.gz"])) -ForegroundColor Green
Write-Host "INTEGRATION OK" -ForegroundColor Green
