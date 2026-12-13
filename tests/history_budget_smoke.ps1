$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'quota_data_contract.ps1')
. (Join-Path $root 'quota_history.ps1')
function Assert-History([bool]$Value,[string]$Message) { if (-not $Value) { throw $Message } }
$temp = Join-Path ([IO.Path]::GetTempPath()) ('QuotaDock-history-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $historyPath=Join-Path $temp 'history.json'
    $settingsPath=Join-Path $temp 'alerts.json'
    $noticePath=Join-Path $temp 'notice.json'
    $history=Read-QuotaLocalState $historyPath 'samples'
    $settings=Read-QuotaLocalState $settingsPath 'rules'
    $notice=Read-QuotaLocalState $noticePath 'states'
    $now=[datetimeoffset]::UtcNow
    $snapshot=[pscustomobject]@{ lastSuccessAt=$now.ToString('o'); syncStatus='success'; token='FAKE_SECRET_VALUE_FOR_TEST'; windows=@([pscustomobject]@{label='周额度';usedPercent=25;resetAt=$now.AddDays(2).ToString('o')},[pscustomobject]@{label='钱包';metricKind='balance';balance=12.5;unit='USD'}) }
    $points=@(Get-QuotaHistoryPoints $snapshot 'codex' $now)
    Assert-History ($points.Count -eq 2 -and $points[0].value -eq 75 -and $points[1].value -eq 12.5) 'quota usage and balance must remain distinct'
    Assert-History (Add-QuotaHistoryPoints $history $points $now) 'first snapshot should record'
    Assert-History (-not (Add-QuotaHistoryPoints $history $points $now)) 'unchanged timestamp must deduplicate'
    Assert-History (@(Get-QuotaBudgetNotifications $points $settings $notice).Count -eq 0) 'notifications must default off'
    Save-QuotaLocalState $historyPath $history
    $raw=Get-Content -LiteralPath $historyPath -Raw
    Assert-History (-not $raw.Contains('FAKE_SECRET_VALUE_FOR_TEST') -and -not $raw.Contains('token')) 'history must contain only projected metrics'
    $history=Read-QuotaLocalState $historyPath 'samples'
    Assert-History ($history.samples.Count -eq 2) 'restart must preserve history'
    $quota=$points[0]
    $settings.rules=@([pscustomobject]@{metricId=$quota.metricId;enabled=$true;threshold=20})
    [void](Get-QuotaBudgetNotifications $points $settings $notice)
    foreach($step in @(@{value=15;alerts=1},@{value=14;alerts=0},@{value=25;alerts=0},@{value=18;alerts=1})){
        $now=$now.AddSeconds(20)
        $snapshot.lastSuccessAt=$now.ToString('o')
        $snapshot.windows[0].usedPercent=100-$step.value
        $current=@(Get-QuotaHistoryPoints $snapshot 'codex' $now)
        [void](Add-QuotaHistoryPoints $history $current $now)
        Assert-History (@(Get-QuotaBudgetNotifications $current $settings $notice).Count -eq $step.alerts) 'threshold crossing/recovery must notify exactly once'
    }
    $trend=Get-QuotaMetricTrend $history $quota.metricId
    Assert-History ($trend.Points.Count -eq 2 -and $trend.Change -eq 7 -and $trend.Restarted) 'refill/recovery starts a new trend segment'
    $snapshot.syncStatus='error'
    Assert-History (@(Get-QuotaHistoryPoints $snapshot 'codex' $now).Count -eq 0) 'failed snapshot must not create false zero or alert'
    $snapshot.syncStatus='success';$snapshot.lastSuccessAt=$now.AddMinutes(-11).ToString('o')
    Assert-History (@(Get-QuotaHistoryPoints $snapshot 'codex' $now).Count -eq 0) 'stale snapshot must not notify'
    $snapshot.lastSuccessAt=$now.ToString('o');$snapshot.windows[0].resetAt=$now.AddDays(9).ToString('o')
    $next=@(Get-QuotaHistoryPoints $snapshot 'codex' $now)
    Assert-History (@(Get-QuotaBudgetNotifications $next $settings $notice).Count -eq 1) 'new quota period may notify once'
    $snapshot.lastSuccessAt=$now.AddSeconds(1).ToString('o');$next=@(Get-QuotaHistoryPoints $snapshot 'codex' $now.AddSeconds(1));[void](Add-QuotaHistoryPoints $history $next $now.AddSeconds(1))
    Assert-History ((Get-QuotaMetricTrend $history $quota.metricId).Points.Count -eq 1) 'different reset periods must not mix'
    Save-QuotaLocalState $settingsPath $settings;Save-QuotaLocalState $noticePath $notice
    Assert-History ((Read-QuotaLocalState $settingsPath 'rules').rules[0].enabled) 'user rule must persist'
    $restartedNotice=Read-QuotaLocalState $noticePath 'states'
    Assert-History (@(Get-QuotaBudgetNotifications $next $settings $restartedNotice).Count -eq 0) 'restart must not repeat unchanged below-threshold notification'
    '{bad' | Set-Content -LiteralPath $historyPath -Encoding UTF8
    $bad=Read-QuotaLocalState $historyPath 'samples';$hash=(Get-FileHash -LiteralPath $historyPath).Hash
    Assert-History ([bool]$bad.readError) 'corrupted history must be visible'
    try{Save-QuotaLocalState $historyPath $bad;throw 'unexpected overwrite'}catch{Assert-History ($_.Exception.Message -ne 'unexpected overwrite') 'corrupt history must not be overwritten'}
    Assert-History ((Get-FileHash -LiteralPath $historyPath).Hash -eq $hash) 'corrupted original file must remain untouched'
    Write-Output 'QUOTA_HISTORY_BUDGET_SMOKE_PASS distinct metrics, dedup, privacy projection, reset/refill, defaults, crossing/recovery, stale/error suppression, persistence'
}finally{
    $resolved=[IO.Path]::GetFullPath($temp)
    if($resolved.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath()),[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
