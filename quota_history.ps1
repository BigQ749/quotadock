# Minimal local quota history. Never store snapshot bodies, file paths or credentials.
function Read-QuotaLocalState {
    param([string]$Path, [string]$Collection)
    $state = [pscustomobject]@{ version = 1; readError = '' }
    $state | Add-Member -NotePropertyName $Collection -NotePropertyValue @()
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $state }
    try {
        $loaded = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        $items = Get-QuotaField $loaded $Collection
        if ($null -eq $items -or (Get-QuotaField $loaded 'version') -ne 1) { throw 'Invalid local schema' }
        $state.$Collection = @($items)
    } catch { $state.readError = '本地记录格式错误；请先备份并修复文件。' }
    return $state
}

function Save-QuotaLocalState {
    param([string]$Path, $State)
    if ($State.readError) { throw $State.readError }
    $directory = Split-Path -Parent $Path
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp, ($State | ConvertTo-Json -Depth 9), [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temp -Destination $Path -Force
    } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force } }
}

function Get-QuotaHistoryPoints {
    param($Data, [string]$Provider, [datetimeoffset]$Now = [datetimeoffset]::Now)
    if ($Provider -notmatch '^[a-z0-9_-]{1,32}$' -or $null -eq $Data) { return @() }
    $metadata = Get-QuotaField $Data 'source'
    if ($null -eq $metadata -or $metadata -is [string]) { $metadata = $Data }
    $sync = [string](Get-QuotaField $metadata 'syncStatus')
    if (-not $sync) { $sync = [string](Get-QuotaField $metadata 'sync_status') }
    if ($sync -eq 'error') { return @() }
    foreach ($object in @($Data, $metadata)) {
        foreach ($field in @('lastError','error','err')) {
            if (-not [string]::IsNullOrWhiteSpace([string](Get-QuotaField $object $field))) { return @() }
        }
    }
    $success = $null
    foreach ($field in @('lastSuccessAt','last_success_at','updatedAt','synced_at')) {
        $candidate = Get-QuotaField $metadata $field
        # A legacy HH:mm string has no trustworthy date; do not invent today's observation.
        if ($candidate -is [datetime] -or $candidate -is [datetimeoffset] -or [string]$candidate -match '^\d{4}-\d{2}-\d{2}') {
            $success = Convert-QuotaTimestamp $candidate
            if ($null -ne $success) { break }
        }
    }
    if ($null -eq $success -or ($Now - $success).TotalMinutes -gt 10 -or ($success - $Now).TotalMinutes -gt 1) { return @() }
    $windows = @(Get-QuotaField $Data 'windows') | Where-Object { $null -ne $_ }
    if (-not $windows.Count -and $Provider -eq 'codex') {
        $windows = @(
            [pscustomobject]@{ label='5 小时额度'; remainingPercent=(Get-QuotaField (Get-QuotaField $Data 'shortWindow') 'remainingPercent'); resetAt=(Get-QuotaField (Get-QuotaField $Data 'shortWindow') 'resetAt') },
            [pscustomobject]@{ label='周额度'; remainingPercent=(Get-QuotaField (Get-QuotaField $Data 'weekly') 'remainingPercent'); resetAt=(Get-QuotaField (Get-QuotaField $Data 'weekly') 'resetAt') }
        )
    }
    if (-not $windows.Count -and $Provider -eq 'grok') { $windows = @([pscustomobject]@{ label='周额度'; remainingPercent=(Get-QuotaField $Data 'remaining') }) }
    $points = @()
    foreach ($window in $windows) {
        $metric = Get-QuotaWindowValue $window
        $value = if ($metric.Kind -eq 'balance') { Get-QuotaNumber (Get-QuotaField $window 'balance') } else { $metric.RemainingPercent }
        if ($null -eq $value) { continue }
        $label = [string](Get-QuotaField $window 'label')
        if (-not $label) { $label = [string](Get-QuotaField $window 'title') }
        if (-not $label) { $label = '额度' }
        $label = ($label -replace '[\x00-\x1f|]', '').Substring(0, [Math]::Min(40, ($label -replace '[\x00-\x1f|]', '').Length))
        $unit = if ($metric.Kind -eq 'balance') { [string](Get-QuotaField $window 'unit') } else { '%' }
        if ($metric.Kind -eq 'balance' -and $unit -notmatch '^[\p{L}$¥€]{1,10}$') { $unit = '' }
        $reset = Convert-QuotaTimestamp (Get-QuotaField $window 'resetAt')
        $points += [pscustomobject]@{
            metricId = $Provider + '|' + $label + '|' + $metric.Kind + '|' + $unit
            provider = $Provider; label = $label; kind = $metric.Kind; unit = $unit
            at = $success.UtcDateTime.ToString('o'); value = $value
            period = if ($null -eq $reset) { '' } else { $reset.UtcDateTime.ToString('o') }
        }
    }
    return $points
}

function Add-QuotaHistoryPoints {
    param($History, [object[]]$Points, [datetimeoffset]$Now = [datetimeoffset]::Now)
    if ($History.readError) { return $false }
    $changed = $false
    foreach ($point in $Points) {
        $latest = @($History.samples | Where-Object { $_.metricId -eq $point.metricId } | Select-Object -Last 1)
        if ($latest.Count -and (Convert-QuotaTimestamp $latest[0].at) -ge (Convert-QuotaTimestamp $point.at)) { continue }
        $History.samples = @($History.samples) + $point
        $changed = $true
    }
    if ($changed) {
        $History.samples = @($History.samples | Where-Object { (Convert-QuotaTimestamp $_.at) -ge $Now.AddDays(-7) } | Select-Object -Last 12000)
    }
    return $changed
}

function Test-QuotaPeriodMatch {
    param($Left, $Right)
    if ([string]::IsNullOrWhiteSpace([string]$Left) -and [string]::IsNullOrWhiteSpace([string]$Right)) { return $true }
    $a=Convert-QuotaTimestamp $Left; $b=Convert-QuotaTimestamp $Right
    if ($null -eq $a -or $null -eq $b) { return $false }
    # Browser countdowns can report the same reset instant with small rounding jitter.
    return [Math]::Abs(($a-$b).TotalSeconds) -le 120
}

function Get-QuotaMetricTrend {
    param($History, [string]$MetricId)
    $all = @($History.samples | Where-Object { $_.metricId -eq $MetricId } | Sort-Object { Convert-QuotaTimestamp $_.at })
    if (-not $all.Count) { return $null }
    $latest = $all[-1]
    $points = @($all | Where-Object { Test-QuotaPeriodMatch $_.period $latest.period })
    $restart = 0
    for ($i = 1; $i -lt $points.Count; $i++) {
        if ([double]$points[$i].value -gt [double]$points[$i-1].value + .01) { $restart = $i }
    }
    # Quota refills, resets and wallet top-ups start a fresh trend segment.
    if ($restart -gt 0) { $points = @($points | Select-Object -Skip $restart) }
    $first = $points[0]
    $change = [double]$first.value - [double]$latest.value
    $hours = ((Convert-QuotaTimestamp $latest.at) - (Convert-QuotaTimestamp $first.at)).TotalHours
    $text = if ($points.Count -lt 2) { '正在积累成功快照，暂无趋势' } else {
        $suffix = if ($latest.kind -eq 'balance') { $latest.unit } else { '个百分点' }
        '已观察 ' + ('{0:0.#}' -f $hours) + ' 小时 · 减少 ' + ('{0:0.##}' -f $change) + $suffix
    }
    return [pscustomobject]@{ Latest=$latest; Points=$points; Description=$text; Restarted=($restart -gt 0); Hours=$hours; Change=$change }
}

function Get-QuotaBudgetNotifications {
    param([object[]]$Points, $Settings, $NotificationState)
    if ($Settings.readError -or $NotificationState.readError) { return @() }
    $notifications = @()
    foreach ($point in $Points) {
        $rule = @($Settings.rules | Where-Object { $_.metricId -eq $point.metricId -and $_.enabled } | Select-Object -First 1)
        if (-not $rule.Count) { continue }
        $threshold = Get-QuotaNumber $rule[0].threshold $(if ($point.kind -eq 'quota') { 100 } else { [double]::MaxValue })
        if ($null -eq $threshold) { continue }
        $old = @($NotificationState.states | Where-Object { $_.metricId -eq $point.metricId } | Select-Object -First 1)
        if ($old.Count -and (Convert-QuotaTimestamp $old[0].at) -gt (Convert-QuotaTimestamp $point.at)) { continue }
        $below = [double]$point.value -le $threshold
        $wasBelow = $old.Count -and $old[0].below -and (Test-QuotaPeriodMatch $old[0].period $point.period)
        if ($below -and -not $wasBelow) {
            $notifications += [pscustomobject]@{ metricId=$point.metricId; provider=$point.provider; label=$point.label; kind=$point.kind; value=$point.value; unit=$point.unit; threshold=$threshold }
        }
        $next = [pscustomobject]@{ metricId=$point.metricId; at=$point.at; period=$point.period; below=$below }
        $NotificationState.states = @($NotificationState.states | Where-Object { $_.metricId -ne $point.metricId }) + $next
    }
    return $notifications
}
