# Полный бэкап прода на локальный диск: снимок на VPS + скачивание + проверка SHA256.
param(
  [switch] $PullOnly,
  [string] $Dest,
  [switch] $NoPause
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$ConfigPath = Join-Path $PSScriptRoot "backup.local.env"

function Read-DotEnv([string] $Path) {
  $map = @{}
  if (-not (Test-Path $Path)) { return $map }
  foreach ($line in Get-Content $Path -Encoding UTF8) {
    $line = $line.Trim()
    if (-not $line -or $line.StartsWith("#")) { continue }
    $i = $line.IndexOf("=")
    if ($i -lt 1) { continue }
    $k = $line.Substring(0, $i).Trim()
    $v = $line.Substring($i + 1).Trim()
    $map[$k] = $v
  }
  $map
}

function Resolve-PuttyTool([string] $Name) {
  foreach ($p in @(
      "C:\Program Files\PuTTY\$Name.exe",
      "C:\Program Files (x86)\PuTTY\$Name.exe"
    )) {
    if (Test-Path $p) { return $p }
  }
  throw "PuTTY $Name not found"
}

function Get-CfgHashtable([hashtable] $Cfg) {
  @{
    VPS_SSH_HOSTKEY = $Cfg.VPS_SSH_HOSTKEY
    VPS_ROOT_USER   = $Cfg.VPS_ROOT_USER
    VPS_HOST        = $Cfg.VPS_HOST
  }
}

function Invoke-PlinkCmd([string] $RemoteCmd, [hashtable] $Cfg, [string] $Password) {
  $plink = Resolve-PuttyTool "plink"
  $out = & $plink -ssh -batch -hostkey $Cfg.VPS_SSH_HOSTKEY -pw $Password `
    "$($Cfg.VPS_ROOT_USER)@$($Cfg.VPS_HOST)" $RemoteCmd 2>&1
  if ($LASTEXITCODE -ne 0) { throw "plink failed: $out" }
  ($out | Out-String).Trim()
}

function Invoke-PscpOne([string] $RemoteSpec, [string] $LocalPath, [hashtable] $Cfg, [string] $Password) {
  $pscp = Resolve-PuttyTool "pscp"
  $destDir = Split-Path -Parent $LocalPath
  if ($destDir -and -not (Test-Path $destDir)) {
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
  }
  & $pscp -batch -hostkey $Cfg.VPS_SSH_HOSTKEY -pw $Password $RemoteSpec $LocalPath 2>&1 | ForEach-Object { Write-Host $_ }
  if ($LASTEXITCODE -ne 0) { throw "pscp failed: $RemoteSpec" }
}

function Test-BackupSha256([string] $Dir) {
  $sumsFile = Join-Path $Dir "SHA256SUMS.txt"
  if (-not (Test-Path $sumsFile)) {
    Write-Warning "SHA256SUMS.txt missing"
    return
  }
  Push-Location $Dir
  try {
    $fail = $false
    foreach ($line in Get-Content $sumsFile) {
      if ($line -notmatch '^([a-f0-9]{64})\s+(.+)$') { continue }
      $expected = $Matches[1]
      $file = $Matches[2]
      if (-not (Test-Path $file)) { continue }
      $actual = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLower()
      if ($actual -ne $expected) {
        Write-Warning "SHA256 mismatch: $file"
        $fail = $true
      }
    }
    if ($fail) { throw "SHA256 verification failed" }
    Write-Host "SHA256 OK"
  }
  finally { Pop-Location }
}

function New-LocalOverlay([string] $Dir, [string] $Repo) {
  if (-not (Get-Command tar -ErrorAction SilentlyContinue)) {
    Write-Warning "tar not found, skip local-overlay"
    return
  }
  $overlay = Join-Path $Dir "local-overlay.tar.gz"
  $staging = Join-Path $env:TEMP ("smt_overlay_" + [guid]::NewGuid().ToString("n"))
  New-Item -ItemType Directory -Path $staging -Force | Out-Null
  try {
    $gitHead = "unknown"
    Push-Location $Repo
    try { $gitHead = (git rev-parse HEAD 2>$null).Trim() } catch {}
    Pop-Location
    Set-Content -Path (Join-Path $staging "local-git-rev.txt") -Value $gitHead -Encoding UTF8

    foreach ($rel in @(".cursor\rules", "RSA\README.txt", "yandexapi.txt", "certificate.key", "scripts\backup.local.env.example")) {
      $src = Join-Path $Repo $rel
      if (-not (Test-Path $src)) { continue }
      $tgt = Join-Path $staging $rel
      $parent = Split-Path $tgt -Parent
      if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
      if ((Get-Item $src).PSIsContainer) { Copy-Item $src $tgt -Recurse -Force }
      else { Copy-Item $src $tgt -Force }
    }

    Push-Location $staging
    & tar -czf $overlay .
    Pop-Location
    Write-Host "local-overlay: $overlay"
  }
  finally { Remove-Item $staging -Recurse -Force -ErrorAction SilentlyContinue }
}

$cfg = Read-DotEnv $ConfigPath
if (-not $cfg.VPS_HOST) { $cfg.VPS_HOST = "151.248.126.120" }
if (-not $cfg.VPS_SSH_HOSTKEY) { $cfg.VPS_SSH_HOSTKEY = "SHA256:ofdYum/oSUQw1nXDuWLofiWHdIwdUz2spLeOM3qysmw" }
if (-not $cfg.BACKUP_DEST) { $cfg.BACKUP_DEST = Join-Path $RepoRoot "backups" }
if (-not $cfg.VPS_ROOT_USER) { $cfg.VPS_ROOT_USER = "root" }
if (-not $cfg.REMOTE_KEEP) { $cfg.REMOTE_KEEP = "7" }

$plinkCfg = Get-CfgHashtable $cfg
$doPullOnly = $PullOnly -or ($cfg.PULL_ONLY -eq "1")
$destRoot = if ($Dest) { $Dest } else { $cfg.BACKUP_DEST }

if (-not (Test-Path $ConfigPath)) {
  throw "Missing $ConfigPath — copy backup.local.env.example"
}

$password = $cfg.VPS_ROOT_PASSWORD
if (-not $password) {
  $secure = Read-Host "VPS root password ($($cfg.VPS_HOST))" -AsSecureString
  $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

$remoteDirName = $null
if (-not $doPullOnly) {
  Write-Host "== VPS backup (backup_prod.sh) =="
  $remoteOut = Invoke-PlinkCmd "sudo -u medtest -H bash -lc 'cd ~/StudyMedTest/deployment && bash scripts/backup_prod.sh --keep $($cfg.REMOTE_KEEP)'" $plinkCfg $password
  Write-Host $remoteOut
  if ($remoteOut -match '(prod-\d{4}-\d{2}-\d{2}_\d{4})') { $remoteDirName = $Matches[1] }
}

if (-not $remoteDirName) {
  Write-Host "== VPS latest =="
  $link = Invoke-PlinkCmd "readlink -f /home/medtest/backups/cold-staging/latest" $plinkCfg $password
  $remoteDirName = Split-Path $link.Trim() -Leaf
}

if ($remoteDirName -notmatch '^prod-') { throw "Bad remote snapshot name: $remoteDirName" }

$localDir = Join-Path $destRoot $remoteDirName
New-Item -ItemType Directory -Path $localDir -Force | Out-Null
$remoteBase = "/home/medtest/backups/cold-staging/$remoteDirName"
$auth = "$($cfg.VPS_ROOT_USER)@$($cfg.VPS_HOST)"

Write-Host "== Download $remoteBase -> $localDir =="
foreach ($name in @(
    "medtest_db.dump", "postgres_globals.sql", "minio_data.tar.gz", "redis_data.tar.gz",
    "mox-data.tar.gz", "nginx_certs.tar.gz", "nginx_templates.tar.gz",
    "MANIFEST.txt", "SHA256SUMS.txt", ".env"
  )) {
  Write-Host "  $name"
  Invoke-PscpOne "${auth}:${remoteBase}/${name}" (Join-Path $localDir $name) $plinkCfg $password
}

foreach ($ex in @(
    @{ R = "/home/medtest/StudyMedTest/deployment/docker-compose.yml"; L = "deploy-docker-compose.yml" },
    @{ R = "/home/medtest/StudyMedTest/deployment/.env.example"; L = "deploy-env.example" },
    @{ R = "/home/medtest/StudyMedTest/deployment/nginx/nginx.conf"; L = "deploy-nginx.conf" }
  )) {
  try {
    Write-Host "  extra $($ex.L)"
    Invoke-PscpOne "${auth}:$($ex.R)" (Join-Path $localDir $ex.L) $plinkCfg $password
  }
  catch { Write-Warning $_.Exception.Message }
}

Test-BackupSha256 $localDir
if ($cfg.INCLUDE_LOCAL_OVERLAY -ne "0") { New-LocalOverlay $localDir $RepoRoot }

@(
  "downloaded_local=$(Get-Date -Format o)",
  "remote_dir=$remoteDirName",
  "dest=$localDir",
  "pull_only=$doPullOnly",
  "note=system_configs in medtest_db.dump"
) | Set-Content -Path (Join-Path $localDir "LOCAL_MANIFEST.txt") -Encoding UTF8

$latest = Join-Path $destRoot "latest"
if (Test-Path $latest) { cmd /c "rmdir `"$latest`"" 2>$null | Out-Null }
cmd /c "mklink /J `"$latest`" `"$localDir`"" 2>$null | Out-Null

Write-Host ""
Write-Host "Done: $localDir"
