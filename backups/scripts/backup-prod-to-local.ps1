# Full prod backup to this PC (VPS snapshot + download + SHA256)
param(
  [switch] $PullOnly,
  [string] $Dest,
  [switch] $NoPause
)

$ErrorActionPreference = "Stop"
$BackupsRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$RepoRoot = (Resolve-Path (Join-Path $BackupsRoot "..")).Path
$ConfigPath = Join-Path $BackupsRoot "backup.local.env"
. (Join-Path $PSScriptRoot "backup-progress.ps1")

try {
  if (-not (Test-Path $ConfigPath)) { throw "Missing $ConfigPath (copy backup.local.env.example)" }

  $cfg = Read-DotEnv $ConfigPath
  if (-not $cfg.VPS_HOST) { $cfg.VPS_HOST = "151.248.126.120" }
  if (-not $cfg.VPS_SSH_HOSTKEY) { $cfg.VPS_SSH_HOSTKEY = "SHA256:ofdYum/oSUQw1nXDuWLofiWHdIwdUz2spLeOM3qysmw" }
  if (-not $cfg.BACKUP_DEST) { $cfg.BACKUP_DEST = $BackupsRoot }
  if (-not $cfg.VPS_ROOT_USER) { $cfg.VPS_ROOT_USER = "root" }
  if (-not $cfg.REMOTE_KEEP) { $cfg.REMOTE_KEEP = "7" }
  if ($cfg.REMOTE_KEEP -notmatch '^[1-9][0-9]*$') { throw "REMOTE_KEEP must be positive integer" }

  $plinkCfg = Get-CfgHashtable $cfg
  $doPullOnly = $PullOnly -or ($cfg.PULL_ONLY -eq "1")
  $destRoot = if ($Dest) { $Dest } else { $cfg.BACKUP_DEST }
  $withOverlay = $cfg.INCLUDE_LOCAL_OVERLAY -ne "0"
  # Setup, locate, download, SHA256, finalize, done (+ overlay, + full backup VPS step)
  $totalPhases = 6 + $(if (-not $doPullOnly) { 1 } else { 0 }) + $(if ($withOverlay) { 1 } else { 0 })
  $phase = 0

  $phase++
  Write-Phase $phase $totalPhases "Setup" "VPS $($cfg.VPS_HOST) -> $destRoot"

  $password = $cfg.VPS_ROOT_PASSWORD
  if (-not $password) {
    $secure = Read-Host "VPS root password ($($cfg.VPS_HOST))" -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
  }

  $remoteDirName = $null
  if (-not $doPullOnly) {
    $phase++
    Write-Phase $phase $totalPhases "VPS snapshot" "backup_prod.sh --keep $($cfg.REMOTE_KEEP)"
    Publish-BackupProdScriptToVps -RepoRoot $RepoRoot -Cfg $plinkCfg -Password $password
    $remoteOut = Invoke-PlinkCmd "sudo -u medtest -H bash -lc 'cd ~/StudyMedTest/deployment && bash scripts/backup_prod.sh --keep $($cfg.REMOTE_KEEP)'" $plinkCfg $password -ShowProgress
    if ($remoteOut -match '(prod-\d{4}-\d{2}-\d{2}_\d{4})') { $remoteDirName = $Matches[1] }
    if ($remoteDirName) { $totalPhases-- }
  }

  if (-not $remoteDirName) {
    $phase++
    Write-Phase $phase $totalPhases "Resolve latest" $cfg.VPS_HOST
    $link = Invoke-PlinkCmd "readlink -f /home/medtest/backups/cold-staging/latest" $plinkCfg $password
    $remoteDirName = Split-Path $link.Trim() -Leaf
  }

  if ($remoteDirName -notmatch '^prod-') { throw "Bad remote snapshot: $remoteDirName" }

  $localDir = Join-Path $destRoot $remoteDirName
  New-Item -ItemType Directory -Path $localDir -Force | Out-Null
  $remoteBase = "/home/medtest/backups/cold-staging/$remoteDirName"
  $auth = "$($cfg.VPS_ROOT_USER)@$($cfg.VPS_HOST)"

  $artifactsRequired = @("medtest_db.dump", "postgres_globals.sql", "minio_data.tar.gz", "redis_data.tar.gz", "mox-data.tar.gz", "nginx_certs.tar.gz", "nginx_templates.tar.gz", "MANIFEST.txt", "SHA256SUMS.txt", ".env")
  $artifactsOptional = @("system_configs.json", "deploy-config.tar.gz")
  $artifacts = $artifactsRequired + $artifactsOptional
  $extras = @(
    @{ R = "/home/medtest/StudyMedTest/deployment/docker-compose.yml"; L = "deploy-docker-compose.yml" },
    @{ R = "/home/medtest/StudyMedTest/deployment/env.example"; L = "deploy-env.example" },
    @{ R = "/home/medtest/StudyMedTest/deployment/nginx/nginx.conf"; L = "deploy-nginx.conf" }
  )
  $downloadTotal = $artifacts.Count + $extras.Count

  $phase++
  $dlBase = [int](100 * ($phase - 1) / $totalPhases)
  $dlSpan = [int](100 / $totalPhases) + 8

  $pathByKey = @{}
  foreach ($name in $artifacts) { $pathByKey[$name] = "$remoteBase/$name" }
  foreach ($ex in $extras) { $pathByKey[$ex.L] = $ex.R }
  $remoteSizes = Get-RemotePathSizes $plinkCfg $password $pathByKey
  $script:DownloadMeter = @{ BytesDone = [long]0; BytesTotal = [long]0; Started = [datetime]::UtcNow }
  foreach ($k in $pathByKey.Keys) {
    if ($remoteSizes.ContainsKey($k)) { $script:DownloadMeter.BytesTotal += $remoteSizes[$k] }
  }
  Write-DownloadSizeSummary $remoteSizes $pathByKey.Count
  $dlNote = if ($script:DownloadMeter.BytesTotal -gt 0) {
    "$(Format-DataSize $script:DownloadMeter.BytesTotal) -> $remoteDirName"
  } else { $remoteDirName }
  Write-Phase $phase $totalPhases "Download" $dlNote $dlBase

  $idx = 0
  $hardRequired = @("medtest_db.dump", "postgres_globals.sql", "MANIFEST.txt", "SHA256SUMS.txt", ".env")
  $checksumRequired = @()
  foreach ($name in $artifactsRequired) {
    if (-not $remoteSizes.ContainsKey($name)) {
      if ($hardRequired -contains $name) { throw "Missing required remote artifact: $name" }
      Complete-ConsoleLive ("SKIP $name (absent on VPS)") 'Yellow'
      continue
    }
    $idx++
    $exp = $remoteSizes[$name]
    Invoke-PscpOne "${auth}:${remoteBase}/${name}" (Join-Path $localDir $name) $plinkCfg $password $name $idx $downloadTotal $dlBase $dlSpan -ExpectedBytes $exp
    if ($name -ne 'SHA256SUMS.txt') { $checksumRequired += $name }
  }
  foreach ($name in $artifactsOptional) {
    $exp = if ($remoteSizes.ContainsKey($name)) { $remoteSizes[$name] } else { 0 }
    Invoke-PscpOptional "${auth}:${remoteBase}/${name}" (Join-Path $localDir $name) $plinkCfg $password $name ([ref]$idx) $downloadTotal $dlBase $dlSpan -ExpectedBytes $exp -RemoteSizes $remoteSizes
  }
  Repair-BackupSettingsArtifacts -LocalDir $localDir -Cfg $plinkCfg -Password $password -Auth $auth
  foreach ($ex in $extras) {
    if (-not $remoteSizes.ContainsKey($ex.L)) {
      Complete-ConsoleLive ("SKIP $($ex.L) (absent on VPS)") 'Yellow'
      continue
    }
    $idx++
    try {
      Invoke-PscpOne "${auth}:$($ex.R)" (Join-Path $localDir $ex.L) $plinkCfg $password $ex.L $idx $downloadTotal $dlBase $dlSpan -ExpectedBytes $remoteSizes[$ex.L]
    }
    catch { Write-Warning $_.Exception.Message }
  }
  $elapsed = ([datetime]::UtcNow - $script:DownloadMeter.Started).TotalSeconds
  $avgAll = if ($elapsed -gt 0) { $script:DownloadMeter.BytesDone / $elapsed } else { 0 }
  Write-Host ('  Downloaded {0} in {1:0.0}s  avg {2}/s' -f (Format-DataSize $script:DownloadMeter.BytesDone), $elapsed, (Format-DataSize $avgAll)) -ForegroundColor Cyan
  Complete-ProgressBar $script:Ui.OperationId

  $phase++
  Write-Phase $phase $totalPhases "SHA256 verify" $localDir
  Test-BackupSha256 -Dir $localDir -RequiredFiles $checksumRequired
  Show-BackupSettingsSummary $localDir

  if ($withOverlay) {
    $phase++
    Write-Phase $phase $totalPhases "Local overlay" $RepoRoot
    New-LocalOverlay $localDir $RepoRoot
  }

  $phase++
  Write-Phase $phase $totalPhases "Finalize" "latest junction" 95
  @(
    "downloaded_local=$(Get-Date -Format o)",
    "remote_dir=$remoteDirName",
    "dest=$localDir",
    "pull_only=$doPullOnly",
    "note=system_configs.json is explicit export; full DB+settings in medtest_db.dump; stack in deploy-config.tar.gz"
  ) | Set-Content -Path (Join-Path $localDir "LOCAL_MANIFEST.txt") -Encoding UTF8

  $latest = Join-Path $destRoot "latest"
  if (Test-Path $latest) { cmd /c "rmdir `"$latest`"" 2>$null | Out-Null }
  cmd /c "mklink /J `"$latest`" `"$localDir`"" 2>$null | Out-Null

  $sizeMb = [math]::Round((Get-ChildItem $localDir -File | Measure-Object Length -Sum).Sum / 1MB, 1)
  $phase++
  Write-Phase $phase $totalPhases "Done" ("{0} ({1} MiB)" -f $localDir, $sizeMb) 100
  Write-Host "Snapshot: $remoteDirName" -ForegroundColor Green
  Write-Host "Path:     $localDir" -ForegroundColor Green
  if (-not $NoPause) {
    Write-Host ""
    Read-Host "Press Enter to exit"
  }
}
catch {
  Write-Host ""
  Write-Host ("ERROR: " + $_.Exception.Message) -ForegroundColor Red
  if (-not $NoPause) {
    Write-Host ""
    Read-Host "Press Enter to exit"
  }
  exit 1
}
finally {
  $password = $null
  Complete-BackupUi
}
