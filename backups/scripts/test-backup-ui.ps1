$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'backup-progress.ps1')

function Assert-True($Cond, [string] $Name) { if (-not $Cond) { throw "FAIL $Name" } }
function Assert-Near($A, $B, [string] $Name) { if ([math]::Abs($A-$B) -gt 0.01) { throw "FAIL $Name $A vs $B" } }

Write-Host 'test Format-DataSize' -ForegroundColor Cyan
Assert-True ((Format-DataSize 1024) -match 'KiB') 'KiB'
Assert-True ((Format-DataSize 1MB) -match 'MiB') 'MiB'

Write-Host 'test Convert-SizeTokenToBytes' -ForegroundColor Cyan
Assert-Near 1024000 (Convert-SizeTokenToBytes '1000 kB') 'kB'

Write-Host 'test Parse-PscpProgressLine' -ForegroundColor Cyan
$p = Parse-PscpProgressLine 'minio | 12345 kB | 890.5 kB/s | ETA: 00:02:10 |  67%'
Assert-True ($null -ne $p) 'parsed'
Assert-True ($p.Percent -eq 67) 'percent'

Write-Host 'test Write-ConsoleTransferBar' -ForegroundColor Cyan
Write-ConsoleTransferBar -Label 'minio_data.tar.gz' -Percent 42 -DoneBytes 80000000 -TotalBytes 190000000 -Speed '1.2 MB/s' -Eta '00:01:00' -FileIndex 3 -FileCount 13
Write-Host ''

Write-Host 'test String bar length' -ForegroundColor Cyan
$w=28; $fill=10
$bar = [string]::new([char]0x2588, $fill) + [string]::new([char]0x2591, [math]::Max(0, $w - $fill))
Assert-True ($bar.Length -eq $w) 'bar len'

Write-Host 'test Write-DownloadSizeSummary' -ForegroundColor Cyan
Write-DownloadSizeSummary @{ 'a.tar' = 100MB; 'b.sql' = 4096 } 3

Write-Host 'test syntax backup-prod-to-local' -ForegroundColor Cyan
$errs=$null
$null = [Management.Automation.Language.Parser]::ParseFile((Join-Path $here 'backup-prod-to-local.ps1'), [ref]$null, [ref]$errs)
Assert-True ($errs.Count -eq 0) 'main parse'

Write-Host 'ALL OK' -ForegroundColor Green
