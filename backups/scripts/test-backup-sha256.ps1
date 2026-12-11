$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'backup-progress.ps1')

# Record the success message so failures cannot silently claim verification.
function Write-ConsoleLive($Text, $Color) {}
function Update-OperationProgress($Status, $Percent, $CurrentOperation) {}
function Complete-ConsoleLive($FinalText, $Color) { $script:verificationMessage = $FinalText }

$dir = Join-Path ([System.IO.Path]::GetTempPath()) ('medtest-sha256-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
try {
  $required = @('medtest_db.dump', 'postgres_globals.sql', 'MANIFEST.txt', '.env', 'minio_data.tar.gz')
  $manifest = Join-Path $dir 'SHA256SUMS.txt'
  $entries = @{}
  foreach ($name in $required) {
    $path = Join-Path $dir $name
    Set-Content -LiteralPath $path -Value "Synthetic fixture for $name" -Encoding ASCII
    $entries[$name] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() + "  $name"
  }
  $validRows = @($required | ForEach-Object { $entries[$_] })
  function Assert-Rejected([string] $Pattern) {
    $script:verificationMessage = $null
    $actualError = $null
    try { Test-BackupSha256 -Dir $dir -RequiredFiles $required }
    catch { $actualError = $_.Exception.Message }
    if ($actualError -notlike $Pattern -or $script:verificationMessage -like 'SHA256 OK*') {
      throw "Expected $Pattern without success, got error '$actualError', message '$script:verificationMessage'"
    }
    Write-Host "PASS rejects $Pattern"
  }

  Assert-Rejected 'SHA256SUMS.txt missing'
  New-Item -ItemType File -Path $manifest | Out-Null
  Assert-Rejected 'SHA256SUMS.txt is empty'

  Set-Content -LiteralPath $manifest -Value ($validRows + 'not a checksum row') -Encoding ASCII
  Assert-Rejected 'Malformed SHA256SUMS.txt entry*'
  Set-Content -LiteralPath $manifest -Value ($validRows + ($entries['.env'] -replace '\.env$', '../.env')) -Encoding ASCII
  Assert-Rejected 'Malformed SHA256SUMS.txt entry*'

  Set-Content -LiteralPath $manifest -Value ($validRows + $entries['.env'].ToUpperInvariant()) -Encoding ASCII
  Assert-Rejected 'Duplicate SHA256 entry*'
  Set-Content -LiteralPath $manifest -Value $validRows[0..3] -Encoding ASCII
  Assert-Rejected 'Required artifact has no SHA256 entry*minio_data.tar.gz'

  Set-Content -LiteralPath $manifest -Value ($validRows + ($entries['.env'] -replace '\.env$', 'absent.tar.gz')) -Encoding ASCII
  Assert-Rejected 'SHA256 listed but missing locally*absent.tar.gz'

  Set-Content -LiteralPath $manifest -Value $validRows -Encoding ASCII
  Test-BackupSha256 -Dir $dir -RequiredFiles $required
  if ($script:verificationMessage -notlike 'SHA256 OK*') { throw 'Expected SHA256 OK for the intact snapshot' }
  Write-Host 'PASS verifies intact snapshot'

  Set-Content -LiteralPath (Join-Path $dir 'medtest_db.dump') -Value 'Changed fixture' -Encoding ASCII
  Assert-Rejected 'SHA256 mismatch*medtest_db.dump'
  Write-Host 'ALL SHA256 TESTS PASSED'
}
finally {
  Remove-Item -LiteralPath $dir -Recurse -Force
}
