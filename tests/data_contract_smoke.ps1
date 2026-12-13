$ErrorActionPreference = 'Stop'
$appRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $appRoot 'quota_dock_paths.ps1')
. (Join-Path $appRoot 'quota_data_contract.ps1')
function Assert-Quota([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
$used = Get-QuotaWindowValue ([pscustomobject]@{ usedPercent = 23 })
Assert-Quota ($used.Text -eq '77%' -and $used.RemainingPercent -eq 77) 'usedPercent must become remaining quota'
$balance = Get-QuotaWindowValue ([pscustomobject]@{ metricKind = 'balance'; balance = 12.5; unit = 'USD' })
Assert-Quota ($balance.Text -eq '12.5USD' -and $null -eq $balance.RemainingPercent) 'balance must never create quota progress'
foreach ($invalid in @('NaN', 'Infinity', -1, 150, $true, '')) {
    Assert-Quota ((Get-QuotaWindowValue ([pscustomobject]@{ remainingPercent = $invalid })).Text -eq '--') 'invalid percent must not become fake zero'
}
$success = [datetimeoffset]::Parse('2026-10-13T01:00:00Z')
$now = $success.AddMinutes(2)
$fixture = [pscustomobject]@{ source = 'official_console_background'; lastSuccessAt = $success.ToString('o'); updatedAt = $now.ToString('o'); lastAttemptAt = $now.ToString('o'); syncStatus = 'error'; windows = @(@{ remainingPercent = 73 }) }
$failure = Get-QuotaSnapshotSummary $fixture 'muse' $now
Assert-Quota ($failure.Failed -and $failure.SuccessText -eq ('上次成功 ' + $success.ToLocalTime().ToString('M/d HH:mm:ss'))) 'failed attempt must not replace last success or its timezone'
Assert-Quota ($failure.Source -eq '后台同步') 'source provenance should remain visible'
$fixture.syncStatus = 'success'
$recovered = Get-QuotaSnapshotSummary $fixture 'muse' $now
Assert-Quota (-not $recovered.Failed -and $recovered.Status -eq '同步正常') 'successful retry should recover'
Assert-Quota ((Get-QuotaSnapshotSummary $fixture 'claude' $now).Source -match '非自动同步') 'Claude manual data must be explicit after success'
Assert-Quota ((Get-QuotaSnapshotSummary $fixture 'muse' $success.AddMinutes(11)).Stale) 'old success should be cached'
$typedUtc = [datetime]::SpecifyKind([datetime]'2026-10-13T01:00:00', [DateTimeKind]::Utc)
Assert-Quota ((Convert-QuotaTimestamp $typedUtc).UtcDateTime -eq $success.UtcDateTime) 'typed UTC JSON date must retain instant'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('QuotaDock-contract-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot | Out-Null
try {
    $file = Join-Path $tempRoot 'snapshot.json'
    '{invalid' | Set-Content -LiteralPath $file -Encoding UTF8
    Assert-Quota ((Get-QuotaDockFileSummary $file 'muse').Failed) 'malformed JSON must be visible'
    $fixture | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file -Encoding UTF8
    $before = (Get-FileHash -LiteralPath $file).Hash
    $summary = Get-QuotaDockFileSummary $file 'muse'
    Assert-Quota (-not $summary.Failed -and $summary.HasSuccess) 'repaired file should recover'
    Assert-Quota ((Get-FileHash -LiteralPath $file).Hash -eq $before) 'projection must not rewrite persisted quota data'
    Assert-Quota ((Get-QuotaDockFileSummary (Join-Path $tempRoot 'absent.json') 'muse').Status -match '尚未创建') 'missing snapshot must guide first setup'
    $fixture | ConvertTo-Json -Depth 6 | ConvertFrom-Json | ForEach-Object { Assert-Quota ((Get-QuotaSnapshotSummary $_ 'muse').HasSuccess) 'restart/read must preserve successful timestamp' }
    Write-Output 'QUOTA_DATA_CONTRACT_SMOKE_PASS'
} finally {
    # Only remove the explicit temporary directory created by this test.
    $resolved = [IO.Path]::GetFullPath($tempRoot)
    if ($resolved.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()), [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
