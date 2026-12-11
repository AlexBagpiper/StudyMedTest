# Helpers for backup-prod-to-local.ps1 (progress UI, plink/pscp)

$script:Ui = @{ OverallId = 0; OperationId = 1; Phase = ""; Activity = "MedTest Backup" }
$script:DownloadMeter = @{ BytesDone = [long]0; BytesTotal = [long]0; Started = $null }
$script:ConsoleLive = @{ Active = $false; Width = 79 }
$ProgressPreference = 'SilentlyContinue'

function Get-ConsoleLiveWidth {
  try {
    $cw = [Console]::WindowWidth
    if ($cw -gt 10) { return [math]::Max(40, [math]::Min($script:ConsoleLive.Width, $cw - 1)) }
  } catch {}
  return $script:ConsoleLive.Width
}

function Write-ConsoleLive([string] $Text, [string] $Color = '') {
  $w = Get-ConsoleLiveWidth
  $t = if ($null -eq $Text) { '' } else { $Text }
  if ($t.Length -gt $w) { $t = $t.Substring(0, $w) }
  $pad = ' ' * [math]::Max(0, $w - $t.Length)
  $script:ConsoleLive.Active = $true
  $line = "`r  $t$pad"
  try { [Console]::Write($line) } catch { Write-Host $line -NoNewline }
}

function Complete-ConsoleLive([string] $FinalText = '', [string] $Color = 'Green') {
  $w = Get-ConsoleLiveWidth
  if ($FinalText) {
    $t = $FinalText
    if ($t.Length -gt $w) { $t = $t.Substring(0, $w) }
    $pad = ' ' * [math]::Max(0, $w - $t.Length)
    $line = "`r  $t$pad"
    try { [Console]::Write($line); [Console]::WriteLine() } catch { Write-Host $line }
  }
  elseif ($script:ConsoleLive.Active) {
    try { [Console]::WriteLine() } catch { Write-Host "" }
  }
  $script:ConsoleLive.Active = $false
}


function Format-DataSize([double] $Bytes) {
  if ($Bytes -ge 1GB) { return ('{0:N2} GiB' -f ($Bytes / 1GB)) }
  if ($Bytes -ge 1MB) { return ('{0:N2} MiB' -f ($Bytes / 1MB)) }
  if ($Bytes -ge 1KB) { return ('{0:N2} KiB' -f ($Bytes / 1KB)) }
  return ('{0:N0} B' -f $Bytes)
}

function Convert-SizeTokenToBytes([string] $Text) {
  $t = $Text.Trim() -replace ',', '.'
  if ($t -match '^([0-9]+(?:\.[0-9]+)?)\s*([kKmMgG])?B?$') {
    $n = [double]$Matches[1]
    switch (($Matches[2] + '').ToUpper()) {
      'G' { return [long]($n * 1GB) }
      'M' { return [long]($n * 1MB) }
      'K' { return [long]($n * 1KB) }
      default { return [long]$n }
    }
  }
  return 0
}

function Parse-PscpProgressLine([string] $Line) {
  $line = ($Line -replace "`r", '').Trim()
  if (-not $line) { return $null }
  if ($line -notmatch '\|\s*(\d+)\s*%\s*$') { return $null }
  $pct = [int]$Matches[1]
  $done = 0
  $speed = ''
  $eta = ''
  if ($line -match '\|\s*([0-9.,]+\s*[kKmMgG]?B)\s*\|\s*([0-9.,]+\s*[kKmMgG]?B/s)\s*\|\s*ETA:\s*([^|]+)\|\s*\d+\s*%\s*$') {
    $done = Convert-SizeTokenToBytes $Matches[1]
    $speed = $Matches[2].Trim()
    $eta = $Matches[3].Trim()
  }
  return @{ Percent = $pct; DoneBytes = $done; Speed = $speed; Eta = $eta }
}

function Write-ConsoleTransferBar {
  param(
    [string] $Label,
    [int] $Percent,
    [long] $DoneBytes,
    [long] $TotalBytes,
    [string] $Speed = '',
    [string] $Eta = '',
    [int] $FileIndex = 0,
    [int] $FileCount = 0
  )
  $pct = [math]::Max(0, [math]::Min(100, $Percent))
  $w = 16
  $fill = [int][math]::Round($w * $pct / 100)
  $bar = ('#' * $fill) + ('-' * [math]::Max(0, $w - $fill))
  $vol = if ($TotalBytes -gt 0) {
    ('{0}/{1}' -f (Format-DataSize $DoneBytes), (Format-DataSize $TotalBytes))
  } elseif ($DoneBytes -gt 0) {
    Format-DataSize $DoneBytes
  } else { '0 B' }
  $head = if ($FileCount -gt 0) { '{0}/{1} ' -f $FileIndex, $FileCount } else { '' }
  $spd = if ($Speed) { ' ' + $Speed } else { '' }
  $etaTxt = if ($Eta) { ' ETA ' + $Eta } else { '' }
  $line = ('{0}[{1}] {2,3}% {3}{4}{5} {6}' -f $head, $bar, $pct, $vol, $spd, $etaTxt, $Label)
  Write-ConsoleLive $line
}

function Write-DownloadSizeSummary {
  param([hashtable] $Sizes, [int] $ExpectedCount)
  Complete-ConsoleLive
  $n = $Sizes.Count
  $sum = [long](@($Sizes.Values | ForEach-Object { $_ }) | Measure-Object -Sum).Sum
  if ($n -eq 0) {
    Write-Host '  Remote payload: unknown (sizes skipped)' -ForegroundColor Yellow
    return
  }
  $big = @($Sizes.GetEnumerator() | Sort-Object { $_.Value } -Descending | Select-Object -First 2)
  $topNote = ($big | ForEach-Object { '{0} {1}' -f $_.Key, (Format-DataSize $_.Value) }) -join ', '
  Write-Host ('  Remote: {0}  ({1}/{2} files; largest: {3})' -f (Format-DataSize $sum), $n, $ExpectedCount, $topNote) -ForegroundColor Green
}

function Get-RemotePathSizes {
  param(
    [hashtable] $Cfg,
    [string] $Password,
    [hashtable] $PathByKey
  )
  if (-not $PathByKey -or $PathByKey.Count -eq 0) { return @{} }
  Update-OperationProgress -Status 'Reading remote sizes (one SSH)...' -Activity 'Download'
  $parts = @($PathByKey.Values | ForEach-Object { "'" + $_.Replace("'", "'\''") + "'" })
  $cmd = 'for f in ' + ($parts -join ' ') + '; do if [ -f "$f" ]; then stat -c ''%s %n'' "$f"; fi; done; exit 0'
  $out = Invoke-PlinkCmd $cmd $Cfg $Password -Quiet
  Complete-ProgressBar $script:Ui.OperationId
  $map = @{}
  foreach ($line in (($out -split "`r?`n") | Where-Object { $_ -and $_.Trim() })) {
    if ($line -match '^(\d+)\s+(.+)$') {
      $bytes = [long]$Matches[1]
      $remote = $Matches[2].Trim()
      foreach ($kv in $PathByKey.GetEnumerator()) {
        if ($kv.Value -eq $remote) { $map[$kv.Key] = $bytes; break }
      }
    }
  }
  return $map
}

function Format-PscpArguments([hashtable] $Cfg, [string] $Password, [string] $RemoteSpec, [string] $LocalPath) {
  $q = [char]34
  @(
    '-batch',
    '-hostkey', "$q$($Cfg.VPS_SSH_HOSTKEY)$q",
    '-pw', "$q$Password$q",
    "$q$RemoteSpec$q",
    "$q$LocalPath$q"
  ) -join ' '
}

function Update-DownloadProgressUi {
  param(
    [string] $Label,
    [int] $FileIndex,
    [int] $FileCount,
    [int] $OverallBase,
    [int] $OverallSpan,
    [int] $FilePct,
    [long] $DoneBytes,
    [long] $FileTotal,
    [string] $Speed,
    [string] $Eta
  )
  $estDone = if ($FileTotal -gt 0 -and $DoneBytes -le 0) {
    [long][math]::Min($FileTotal, [math]::Round($FileTotal * ($FilePct / 100.0)))
  } elseif ($DoneBytes -gt 0) { $DoneBytes } else { 0L }
  $slice = ($FileIndex - 1 + ($FilePct / 100.0)) / [math]::Max(1, $FileCount)
  $overall = $OverallBase + [int]($OverallSpan * $slice)
  $cumDone = $script:DownloadMeter.BytesDone + $estDone
  $cumTotal = [math]::Max(1, $script:DownloadMeter.BytesTotal)
  Write-ConsoleTransferBar -Label $Label -Percent $FilePct -DoneBytes $estDone -TotalBytes $FileTotal -Speed $Speed -Eta $Eta -FileIndex $FileIndex -FileCount $FileCount
}

function Get-LocalFileLength([string] $Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return 0L }
  try { return [long](Get-Item -LiteralPath $Path).Length } catch { return 0L }
}

function Drain-PscpProgressLines {
  param(
    [System.IO.StreamReader[]] $Readers,
    [ref[]] $Carries,
    [scriptblock] $OnParsedLine
  )
  for ($ri = 0; $ri -lt $Readers.Length; $ri++) {
    $sr = $Readers[$ri]
  $carryRef = $Carries[$ri]
    while ($sr.Peek() -ge 0) {
      $ch = [char]$sr.Read()
      if ($ch -eq [char]13 -or $ch -eq [char]10) {
        if ($carryRef.Value.Trim()) {
          $parsed = Parse-PscpProgressLine $carryRef.Value
          if ($parsed) { & $OnParsedLine $parsed }
        }
        $carryRef.Value = ''
      } else { $carryRef.Value += $ch }
    }
  }
}


function Invoke-PscpOptional {
  param(
    [string] $RemoteSpec, [string] $LocalPath, [hashtable] $Cfg, [string] $Password,
    [string] $Label, [ref] $Index, [int] $FileCount, [int] $OverallBase, [int] $OverallSpan,
    [long] $ExpectedBytes, [hashtable] $RemoteSizes
  )
  if (-not $RemoteSizes.ContainsKey($Label)) {
    Complete-ConsoleLive ("SKIP $Label (not in snapshot)") 'Yellow'
    return
  }
  $Index.Value++
  try {
    Invoke-PscpOne $RemoteSpec $LocalPath $Cfg $Password $Label $Index.Value $FileCount $OverallBase $OverallSpan -ExpectedBytes $ExpectedBytes
  }
  catch { Complete-ConsoleLive ("WARN $Label : $($_.Exception.Message)") 'Yellow' }
}

function Publish-BackupProdScriptToVps {
  param([string] $RepoRoot, [hashtable] $Cfg, [string] $Password)
  $local = Join-Path $RepoRoot "deployment\scripts\backup_prod.sh"
  if (-not (Test-Path $local)) { Write-Warning "backup_prod.sh missing locally"; return }
  $pscp = Resolve-PuttyTool "pscp"
  $remote = "$($Cfg.VPS_ROOT_USER)@$($Cfg.VPS_HOST):/home/medtest/StudyMedTest/deployment/scripts/backup_prod.sh"
  Write-ConsoleLive 'VPS: sync backup_prod.sh...' 'DarkGray'
  & $pscp -batch -hostkey $Cfg.VPS_SSH_HOSTKEY -pw $Password $local $remote 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) { Complete-ConsoleLive 'VPS: script sync failed (continuing)' 'Yellow'; return }
  Invoke-PlinkCmd "chown medtest:medtest /home/medtest/StudyMedTest/deployment/scripts/backup_prod.sh && chmod 0755 /home/medtest/StudyMedTest/deployment/scripts/backup_prod.sh" $Cfg $Password -Quiet | Out-Null
  Complete-ConsoleLive 'VPS: backup_prod.sh synced' 'DarkGray'
}

function Repair-BackupSettingsArtifacts {
  param([string] $LocalDir, [hashtable] $Cfg, [string] $Password, [string] $Auth)
  $jsonPath = Join-Path $LocalDir "system_configs.json"
  $deployPath = Join-Path $LocalDir "deploy-config.tar.gz"
  if ((Test-Path $jsonPath) -and (Test-Path $deployPath)) { return }
  Write-ConsoleLive 'Repair: export settings from live VPS...' 'Cyan'
  $b64 = 'Y2Qgfi9TdHVkeU1lZFRlc3QvZGVwbG95bWVudCB8fCBleGl0IDEKc2V0IC1hOyBzb3VyY2UgLmVudjsgc2V0ICthClBJRD0kJApPVVQ9L3RtcC9zbXQtcmVwYWlyLSRQSUQKbWtkaXIgLXAgIiRPVVQiCmRvY2tlciBjb21wb3NlIGV4ZWMgLVQgZGIgcHNxbCAtVSAiJFBPU1RHUkVTX1VTRVIiIC1kICIkUE9TVEdSRVNfREIiIC10IC1BIC1jICJTRUxFQ1QgQ09BTEVTQ0UoanNvbl9hZ2cocm93X3RvX2pzb24oc2MpIE9SREVSIEJZIGtleSksICdbXSc6Ompzb24pIEZST00gKFNFTEVDVCBrZXksIHZhbHVlLCBkZXNjcmlwdGlvbiBGUk9NIHN5c3RlbV9jb25maWdzKSBzYyIgfCB0ciAtZCAnXHInID4gIiRPVVQvc3lzdGVtX2NvbmZpZ3MuanNvbiIKdGFyIC1jemYgIiRPVVQvZGVwbG95LWNvbmZpZy50YXIuZ3oiIC1DIC4gZG9ja2VyLWNvbXBvc2UueW1sIG5naW54L25naW54LmNvbmYgZW52LmV4YW1wbGUgZG9ja2VyLWNvbXBvc2UuKi55bWwgMj4vZGV2L251bGwgfHwgdGFyIC1jemYgIiRPVVQvZGVwbG95LWNvbmZpZy50YXIuZ3oiIC1DIC4gZG9ja2VyLWNvbXBvc2UueW1sIG5naW54L25naW54LmNvbmYgZW52LmV4YW1wbGUKZWNobyBSRVBBSVJfRElSPSRPVVQK'
  $out = Invoke-PlinkCmd "sudo -u medtest -H bash -lc `"echo $b64 | base64 -d | bash`"" $Cfg $Password -Quiet
  $remoteOut = $null
  foreach ($line in ($out -split "`n")) {
    if ($line -match '^REPAIR_DIR=(.+)$') { $remoteOut = $Matches[1].Trim() }
  }
  if (-not $remoteOut) { Complete-ConsoleLive 'Repair: remote export failed' 'Yellow'; return }
  if (-not (Test-Path $jsonPath)) {
    try { Invoke-PscpOne "${Auth}:${remoteOut}/system_configs.json" $jsonPath $Cfg $Password "system_configs.json" 0 0 0 0 -ExpectedBytes 0 } catch { Write-Warning $_.Exception.Message }
  }
  if (-not (Test-Path $deployPath)) {
    try { Invoke-PscpOne "${Auth}:${remoteOut}/deploy-config.tar.gz" $deployPath $Cfg $Password "deploy-config.tar.gz" 0 0 0 0 -ExpectedBytes 0 } catch { Write-Warning $_.Exception.Message }
  }
  Invoke-PlinkCmd "rm -rf $remoteOut" $Cfg $Password -Quiet | Out-Null
  Complete-ConsoleLive 'Repair: settings artifacts done' 'Green'
}

function Invoke-PscpOne(
  [string] $RemoteSpec, [string] $LocalPath, [hashtable] $Cfg, [string] $Password,
  [string] $Label, [int] $FileIndex, [int] $FileCount, [int] $OverallBase, [int] $OverallSpan,
  [long] $ExpectedBytes = 0
) {
  # Redirect pipes + CopyToAsync(Stream.Null): no Peek deadlock, no CreateNoWindow AV, no PS event crashes
  $pscp = Resolve-PuttyTool "pscp"
  $destDir = Split-Path -Parent $LocalPath
  if ($destDir -and -not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
  if (Test-Path -LiteralPath $LocalPath) { Remove-Item -LiteralPath $LocalPath -Force -ErrorAction SilentlyContinue }
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $lastUi = [datetime]::UtcNow
  $speedBps = 0.0
  $lastSpeedBytes = 0L
  $lastSpeedAt = $sw.Elapsed
  $proc = $null
  Write-ConsoleTransferBar -Label $Label -Percent 0 -DoneBytes 0 -TotalBytes $ExpectedBytes -Speed 'starting...' -FileIndex $FileIndex -FileCount $FileCount
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $pscp
    $psi.Arguments = Format-PscpArguments $Cfg $Password $RemoteSpec $LocalPath
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $drainOut = $proc.StandardOutput.BaseStream.CopyToAsync([System.IO.Stream]::Null)
    $drainErr = $proc.StandardError.BaseStream.CopyToAsync([System.IO.Stream]::Null)
    $deadline = [datetime]::UtcNow.AddHours(2)
    while (-not $proc.HasExited) {
      $nowBytes = Get-LocalFileLength $LocalPath
      $dt = ($sw.Elapsed - $lastSpeedAt).TotalSeconds
      if ($dt -ge 0.35) {
        if ($nowBytes -gt $lastSpeedBytes -and $dt -gt 0) {
          $speedBps = ($nowBytes - $lastSpeedBytes) / $dt
        }
        $lastSpeedBytes = $nowBytes
        $lastSpeedAt = $sw.Elapsed
      }
      $pct = 0
      if ($ExpectedBytes -gt 0 -and $nowBytes -gt 0) {
        $pct = [int][math]::Min(99, [math]::Round(100.0 * $nowBytes / $ExpectedBytes))
      }
      $speedStr = if ($speedBps -gt 0) {
        (Format-DataSize $speedBps) + '/s'
      } elseif ($nowBytes -gt 0) {
        '...'
      } else {
        ('ssh {0:mm\:ss}' -f $sw.Elapsed)
      }
      $etaStr = ''
      if ($ExpectedBytes -gt 0 -and $speedBps -gt 0 -and $nowBytes -lt $ExpectedBytes) {
        $etaSec = ($ExpectedBytes - $nowBytes) / $speedBps
        if ($etaSec -ge 0 -and $etaSec -lt 86400) {
          $etaStr = ('{0:mm\:ss}' -f [timespan]::FromSeconds([int]$etaSec))
        }
      }
      if (([datetime]::UtcNow - $lastUi).TotalMilliseconds -ge 400) {
        Update-DownloadProgressUi -Label $Label -FileIndex $FileIndex -FileCount $FileCount -OverallBase $OverallBase -OverallSpan $OverallSpan `
          -FilePct $pct -DoneBytes $nowBytes -FileTotal $ExpectedBytes -Speed $speedStr -Eta $etaStr
        $lastUi = [datetime]::UtcNow
      }
      if ([datetime]::UtcNow -gt $deadline) { $proc.Kill(); throw "pscp timeout: $RemoteSpec" }
      Start-Sleep -Milliseconds 200
    }
    $proc.WaitForExit() | Out-Null
    try { [void][System.Threading.Tasks.Task]::WaitAll(@($drainOut, $drainErr), 5000) } catch {}
    $code = $proc.ExitCode
    if ($code -ne 0) {
      $hint = ''
      if (($code -eq -1073741819) -or ([uint32]$code -eq 0xC0000005)) { $hint = ' (pscp crash/AV)' }
      throw ("pscp failed ($code)$hint : $RemoteSpec")
    }
    $localSize = Get-LocalFileLength $LocalPath
    if ($localSize -le 0) { throw "pscp produced empty file: $Label" }
    if ($ExpectedBytes -le 0) { $ExpectedBytes = $localSize }
    Update-DownloadProgressUi -Label $Label -FileIndex $FileIndex -FileCount $FileCount -OverallBase $OverallBase -OverallSpan $OverallSpan `
      -FilePct 100 -DoneBytes $localSize -FileTotal $ExpectedBytes -Speed '' -Eta ''
    $script:DownloadMeter.BytesDone += $localSize
    $sw.Stop()
    $avg = if ($sw.Elapsed.TotalSeconds -gt 0) { $localSize / $sw.Elapsed.TotalSeconds } else { 0 }
    Complete-ConsoleLive ('OK [{0}/{1}] {2}  {3}  avg {4}/s' -f $FileIndex, $FileCount, $Label, (Format-DataSize $localSize), (Format-DataSize $avg)) 'Green'
  }
  finally {
    if ($proc -and -not $proc.HasExited) { try { $proc.Kill() } catch {} }
    if ($proc) { try { $proc.Dispose() } catch {} }
    $ErrorActionPreference = $prev
  }
}

function Complete-ProgressBar([int] $Id) { }

function Complete-BackupUi {
  Complete-ConsoleLive
}

function Write-Phase([int] $Step, [int] $Total, [string] $Title, [string] $Detail = "", [int] $Percent = -1) {
  if ($Percent -lt 0) {
    $Percent = if ($Total -gt 0) { [int][math]::Min(99, [math]::Round(100 * ($Step - 1) / $Total)) } else { 0 }
  }
  $script:Ui.Phase = $Title
  Complete-ConsoleLive
  $head = "[{0}/{1}] {2}" -f $Step, $Total, $Title
  if ($Detail) { Write-Host ("{0}  -  {1}" -f $head, $Detail) -ForegroundColor Cyan }
  else { Write-Host $head -ForegroundColor Cyan }
}

function Update-OperationProgress {
  param(
    [Parameter(Mandatory)][string] $Status,
    [int] $Percent = -1,
    [string] $Activity = "",
    [string] $CurrentOperation = ""
  )
  # no Write-Progress (cmd blue bars) - optional live status line only when not transferring
  if ($script:ConsoleLive.Active) { return }
  $label = if ($Activity) { $Activity } elseif ($script:Ui.Phase) { $script:Ui.Phase } else { 'Backup' }
  Write-ConsoleLive ("{0}: {1}" -f $label, $Status) 'DarkGray'
}

function Read-DotEnv([string] $Path) {
  $map = @{}
  if (-not (Test-Path $Path)) { return $map }
  foreach ($line in Get-Content $Path -Encoding UTF8) {
    $line = $line.Trim()
    if (-not $line -or $line.StartsWith("#")) { continue }
    $i = $line.IndexOf("=")
    if ($i -lt 1) { continue }
    $map[$line.Substring(0, $i).Trim()] = $line.Substring($i + 1).Trim()
  }
  $map
}

function Resolve-PuttyTool([string] $Name) {
  foreach ($path in @("C:\Program Files\PuTTY\$Name.exe", "C:\Program Files (x86)\PuTTY\$Name.exe")) {
    if (Test-Path $path) { return $path }
  }
  throw "PuTTY $Name not found"
}

function Get-CfgHashtable([hashtable] $Cfg) {
  @{ VPS_SSH_HOSTKEY = $Cfg.VPS_SSH_HOSTKEY; VPS_ROOT_USER = $Cfg.VPS_ROOT_USER; VPS_HOST = $Cfg.VPS_HOST }
}

function Convert-NativeOutput($Objects) {
  $Objects | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } }
}

function Get-VpsBackupStatusLine([string] $Line) {
  if ($Line -match "^==\s*MedTest backup") { return "VPS: snapshot started" }
  if ($Line -match "^postgres:") { return ("VPS: " + $Line) }
  if ($Line -match "^OK:\s*(.+)") { return ("VPS: " + $Matches[1].Trim()) }
  if ($Line -match "^(minio|redis|mox|nginx)") { return ("VPS: " + ($Line -replace "\.\.\.$", "")) }
  return $null
}

function Invoke-PlinkStream([string] $Plink, [hashtable] $Cfg, [string] $Password, [string] $RemoteCmd, [switch] $ShowProgress) {
  $q = [char]34
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $Plink
  $psi.Arguments = (
    '-ssh -batch -hostkey ' + $q + $Cfg.VPS_SSH_HOSTKEY + $q + ' -pw ' + $q + $Password + $q + ' ' +
    $Cfg.VPS_ROOT_USER + '@' + $Cfg.VPS_HOST + ' ' + $q + $RemoteCmd + $q
  )
  $psi.RedirectStandardError = $true
  $psi.RedirectStandardOutput = $true
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $proc = [System.Diagnostics.Process]::Start($psi)
  $vpsSw = [System.Diagnostics.Stopwatch]::StartNew()
  $collected = New-Object System.Collections.Generic.List[string]
  $readers = @($proc.StandardOutput, $proc.StandardError)
  $carry = @('', '')
  while (-not $proc.HasExited -or ($readers[0].Peek() -ge 0) -or ($readers[1].Peek() -ge 0)) {
    for ($ri = 0; $ri -lt 2; $ri++) {
      while ($readers[$ri].Peek() -ge 0) {
        $ch = [char]$readers[$ri].Read()
        if ($ch -eq [char]13 -or $ch -eq [char]10) {
          $line = $carry[$ri]; $carry[$ri] = ''
          if (-not $line) { continue }
          [void]$collected.Add($line)
          if ($ShowProgress) {
            if ($line -match 'scripts/backup_prod.sh: line 1:') { continue }
            $hint = Get-VpsBackupStatusLine $line
            if ($hint) { Write-ConsoleLive ($hint + '  (' + ([int]$vpsSw.Elapsed.TotalSeconds) + 's)') 'DarkCyan' }
            elseif ($line -match 'socket ignored') { Write-ConsoleLive "(warn) $line" 'Yellow' }
          }
        } else { $carry[$ri] += $ch }
      }
    }
    if (-not $proc.HasExited) { Start-Sleep -Milliseconds 50 }
  }
  $proc.WaitForExit() | Out-Null
  return @{ Lines = @($collected); ExitCode = $proc.ExitCode }
}

function Invoke-PlinkCmd([string] $RemoteCmd, [hashtable] $Cfg, [string] $Password, [switch] $ShowProgress, [switch] $Quiet) {
  $plink = Resolve-PuttyTool "plink"
  $prev = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    if ($ShowProgress) {
      Update-OperationProgress -Status "SSH + backup_prod.sh on VPS..." -Activity "VPS snapshot"
      Write-ConsoleLive 'VPS: connecting...' 'DarkCyan'
      $stream = Invoke-PlinkStream -Plink $plink -Cfg $Cfg -Password $Password -RemoteCmd $RemoteCmd -ShowProgress
      $code = $stream.ExitCode
      $lines = $stream.Lines
      Complete-ConsoleLive
      Complete-ProgressBar $script:Ui.OperationId
      $last = ($lines | ForEach-Object { Get-VpsBackupStatusLine $_ } | Where-Object { $_ } | Select-Object -Last 1)
      if (-not $last) { $last = 'VPS snapshot finished' }
      Update-OperationProgress -Status $last -Percent 100 -Activity 'VPS snapshot'
    }
    else {
      $raw = & $plink -ssh -batch -hostkey $Cfg.VPS_SSH_HOSTKEY -pw $Password "$($Cfg.VPS_ROOT_USER)@$($Cfg.VPS_HOST)" $RemoteCmd 2>&1
      $code = $LASTEXITCODE
      $lines = @(Convert-NativeOutput $raw)
      if (-not $Quiet) {
        foreach ($line in $lines) {
          if (-not $line) { continue }
          if ($line -match 'scripts/backup_prod.sh: line 1:') { continue }
          if ($line -match "socket ignored") { Write-Host "  (warn) $line" -ForegroundColor Yellow }
          else { Write-Host $line }
        }
      }
    }
    if ($code -ne 0) {
      $errLines = @($lines | Where-Object { $_ -match '^(ERROR:|FATAL:|panic:|failed)' })
      if (-not $errLines) { $errLines = @($lines | Where-Object { $_ } | Select-Object -Last 5) }
      $msg = ($errLines -join ' | ')
      if (-not $msg) { $msg = 'no ssh output' }
      throw ("plink failed (" + $code + "): " + $msg)
    }
    return ($lines -join [Environment]::NewLine).Trim()
  }
  finally {
    $ErrorActionPreference = $prev
  }
}



function Show-BackupSettingsSummary([string] $Dir) {
  $json = Join-Path $Dir "system_configs.json"
  $deploy = Join-Path $Dir "deploy-config.tar.gz"
  if (Test-Path $json) {
    try {
      $rows = @(Get-Content $json -Raw -Encoding UTF8 | ConvertFrom-Json)
      $keys = @($rows | ForEach-Object { $_.key })
      Write-Host ("  Settings: system_configs.json ({0} keys)" -f $keys.Count) -ForegroundColor Green
    }
    catch { Write-Warning "system_configs.json parse failed: $($_.Exception.Message)" }
  } else {
    Write-Warning "system_configs.json missing (old snapshot? re-run VPS backup after git pull)"
  }
  if (Test-Path $deploy) {
    $sz = (Get-Item $deploy).Length
    Write-Host ("  Deploy config: deploy-config.tar.gz ({0})" -f (Format-DataSize $sz)) -ForegroundColor Green
  } else {
    Write-Warning "deploy-config.tar.gz missing (old snapshot or VPS script not updated)"
  }
}

function Test-BackupSha256 {
  param(
    [Parameter(Mandatory = $true)][string] $Dir,
    [Parameter(Mandatory = $true)][string[]] $RequiredFiles
  )

  $sumsFile = Join-Path $Dir 'SHA256SUMS.txt'
  if (-not (Test-Path -LiteralPath $sumsFile -PathType Leaf)) {
    throw 'SHA256SUMS.txt missing'
  }

  $entries = @{}
  $lineNumber = 0
  foreach ($line in (Get-Content -LiteralPath $sumsFile -ErrorAction Stop)) {
    $lineNumber++
    if ($line -notmatch '^([a-f0-9]{64})[ \t]+\*?([a-z0-9_.-]+)$' -or
        $Matches[2].EndsWith('.') -or $Matches[2] -ieq 'SHA256SUMS.txt') {
      throw "Malformed SHA256SUMS.txt entry at line $lineNumber"
    }
    $expected = $Matches[1]
    $file = $Matches[2]
    if ($entries.ContainsKey($file)) { throw "Duplicate SHA256 entry: $file" }
    $entries[$file] = $expected
  }
  if ($entries.Count -eq 0) { throw 'SHA256SUMS.txt is empty' }

  foreach ($file in $RequiredFiles) {
    if (-not $entries.ContainsKey($file)) { throw "Required artifact has no SHA256 entry: $file" }
  }

  $files = foreach ($file in ($entries.Keys | Sort-Object)) {
    $path = Join-Path $Dir $file
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
      throw "SHA256 listed but missing locally: $file"
    }
    $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    [pscustomobject]@{ Name = $file; Path = $path; Length = $item.Length }
  }

  $bytesTotal = [long](($files | Measure-Object -Property Length -Sum).Sum)
  $bytesDone = [long]0
  $i = 0
  foreach ($file in $files) {
    $i++
    Write-ConsoleLive ('SHA256 {0}/{1}  {2}' -f $i, $entries.Count, $file.Name) 'DarkGray'
    Update-OperationProgress -Status ('SHA256 {0} / {1}' -f (Format-DataSize $bytesDone), (Format-DataSize $bytesTotal)) -Percent ([int](100 * $i / $entries.Count)) -CurrentOperation $file.Name
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.Path -ErrorAction Stop).Hash
    if ($actual -ine $entries[$file.Name]) { throw "SHA256 mismatch: $($file.Name)" }
    $bytesDone += $file.Length
  }

  Complete-ProgressBar $script:Ui.OperationId
  Complete-ConsoleLive ('SHA256 OK ({0})' -f (Format-DataSize $bytesTotal)) 'Green'
}

function New-LocalOverlay([string] $Dir, [string] $Repo) {
  if (-not (Get-Command tar -ErrorAction SilentlyContinue)) { Write-Warning "tar not found, skip local-overlay"; return }
  Update-OperationProgress -Status "local-overlay: collect" -Percent 25
  $overlay = Join-Path $Dir "local-overlay.tar.gz"
  $staging = Join-Path $env:TEMP ("smt_overlay_" + [guid]::NewGuid().ToString("n"))
  New-Item -ItemType Directory -Path $staging -Force | Out-Null
  try {
    $gitHead = "unknown"
    Push-Location $Repo
    try { $gitHead = (git rev-parse HEAD 2>$null).Trim() } catch {}
    Pop-Location
    Set-Content -Path (Join-Path $staging "local-git-rev.txt") -Value $gitHead -Encoding UTF8
    foreach ($rel in @(".cursor\rules", "RSA\README.txt", "yandexapi.txt", "certificate.key", "backups\backup.local.env.example")) {
      $src = Join-Path $Repo $rel
      if (-not (Test-Path $src)) { continue }
      $tgt = Join-Path $staging $rel
      $parent = Split-Path $tgt -Parent
      if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
      if ((Get-Item $src).PSIsContainer) { Copy-Item $src $tgt -Recurse -Force } else { Copy-Item $src $tgt -Force }
    }
    Update-OperationProgress -Status "local-overlay: tar" -Percent 80
    Push-Location $staging
    & tar -czf $overlay .
    Pop-Location
    $ovSize = (Get-Item $overlay).Length
    Complete-ProgressBar $script:Ui.OperationId
    Write-Host ('local-overlay: {0} ({1})' -f $overlay, (Format-DataSize $ovSize)) -ForegroundColor Green
  }
  finally {
    Remove-Item $staging -Recurse -Force -ErrorAction SilentlyContinue
  }
}