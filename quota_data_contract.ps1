# Read-only projection of quota snapshots. No authentication or provider calls.
function Get-QuotaField {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { return $Object[$Name] }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $null
}

function Convert-QuotaTimestamp {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetimeoffset]) { return $Value }
    if ($Value -is [datetime]) { return [datetimeoffset]::new($Value) }
    $parsed = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$Value, [ref]$parsed)) { return $parsed }
    return $null
}

function Get-QuotaNumber {
    param($Value, [double]$Maximum = [double]::MaxValue)
    if ($null -eq $Value -or $Value -is [bool] -or [string]::IsNullOrWhiteSpace([string]$Value)) { return $null }
    $number = 0.0
    if (-not [double]::TryParse([string]$Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { return $null }
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number) -or $number -lt 0 -or $number -gt $Maximum) { return $null }
    return $number
}

function Get-QuotaWindowValue {
    param($Window)
    $kind = [string](Get-QuotaField $Window 'metricKind')
    if ($kind -eq 'balance') {
        $balance = Get-QuotaNumber (Get-QuotaField $Window 'balance')
        $unit = [string](Get-QuotaField $Window 'unit')
        if ($unit -notmatch '^[\p{L}$¥€]{1,10}$') { $unit = '' }
        $text = if ($null -eq $balance) { '--' } else { $balance.ToString('0.##', [System.Globalization.CultureInfo]::InvariantCulture) + $unit }
        return [pscustomobject]@{ Text = $text; RemainingPercent = $null; Kind = 'balance' }
    }
    $balanceText = [string](Get-QuotaField $Window 'balanceText')
    if ([string]::IsNullOrWhiteSpace($balanceText)) { $balanceText = [string](Get-QuotaField $Window 'remainingText') }
    if ([string]::IsNullOrWhiteSpace($balanceText)) { $balanceText = [string](Get-QuotaField $Window 'displayText') }
    if (-not [string]::IsNullOrWhiteSpace($balanceText)) {
        return [pscustomobject]@{ Text = $balanceText.Trim(); RemainingPercent = $null; Kind = 'balance' }
    }
    $remaining = Get-QuotaNumber (Get-QuotaField $Window 'remainingPercent') 100
    if ($null -eq $remaining) {
        $used = Get-QuotaNumber (Get-QuotaField $Window 'usedPercent') 100
        if ($null -ne $used) { $remaining = 100 - $used }
    }
    # Legacy percent remains remaining quota, never inferred money or usage.
    if ($null -eq $remaining -and [string]::IsNullOrWhiteSpace($kind)) {
        $remaining = Get-QuotaNumber (Get-QuotaField $Window 'percent') 100
    }
    $text = if ($null -eq $remaining) { '--' } else { '{0:0}%' -f $remaining }
    return [pscustomobject]@{ Text = $text; RemainingPercent = $remaining; Kind = 'quota' }
}

function Get-QuotaSnapshotSummary {
    param($Data, [string]$Provider, [datetimeoffset]$Now = [datetimeoffset]::Now)
    $metadata = Get-QuotaField $Data 'source'
    if ($null -eq $metadata -or $metadata -is [string]) { $metadata = $Data }
    $success = Convert-QuotaTimestamp (Get-QuotaField $metadata 'lastSuccessAt')
    if ($null -eq $success) { $success = Convert-QuotaTimestamp (Get-QuotaField $metadata 'updatedAt') }
    if ($null -eq $success) { $success = Convert-QuotaTimestamp (Get-QuotaField $Data 'synced_at') }
    $attempt = Convert-QuotaTimestamp (Get-QuotaField $metadata 'lastAttemptAt')
    $state = [string](Get-QuotaField $metadata 'syncStatus')
    if ([string]::IsNullOrWhiteSpace($state)) { $state = [string](Get-QuotaField $metadata 'sync_status') }
    $errorValue = Get-QuotaField $metadata 'lastError'
    if ($null -eq $errorValue) { $errorValue = Get-QuotaField $Data 'error' }
    $failed = ($state -eq 'error' -or -not [string]::IsNullOrWhiteSpace([string]$errorValue))
    $source = [string](Get-QuotaField $Data 'source')
    $sourceLabel = switch ($source) {
        'official_console_browser' { '浏览器页面' }
        'official_console_background' { '后台同步' }
        'antigravity-local-hub' { '本地同步' }
        'manual' { '手动 JSON' }
        'example' { '示例数据' }
        default { '本地 JSON' }
    }
    if ($Provider -eq 'claude') { $sourceLabel = '手动 JSON · 非自动同步' }
    $timeText = if ($null -eq $success) { '尚无成功记录' } else { '上次成功 ' + $success.ToLocalTime().ToString('M/d HH:mm:ss') }
    $stale = ($null -ne $success -and ($Now - $success).TotalMinutes -gt 10)
    $status = if ($failed) { '同步失败 · 保留历史值' } elseif ($null -eq $success) { '等待首次同步' } elseif ($stale) { '缓存 · 超过 10 分钟' } else { '同步正常' }
    if ($Provider -eq 'claude' -and -not $failed) { $status = if ($null -eq $success) { '等待手动写入' } else { '手动数据' } }
    return [pscustomobject]@{
        Source = $sourceLabel; Status = $status; SuccessText = $timeText
        AttemptText = if ($null -eq $attempt) { '' } else { '最近尝试 ' + $attempt.ToLocalTime().ToString('M/d HH:mm:ss') }
        Failed = $failed; Stale = $stale; HasSuccess = ($null -ne $success)
    }
}

function Get-QuotaDockCenterSourcePath {
    param([string]$Provider, [string]$AppRoot, [string]$StateRoot)
    $configured = [Environment]::GetEnvironmentVariable('QUOTADOCK_' + $Provider.ToUpperInvariant() + '_DATA')
    if ([string]::IsNullOrWhiteSpace($configured)) {
        $configPath = Join-Path $StateRoot 'quota_sources.json'
        if (Test-Path -LiteralPath $configPath -PathType Leaf) {
            try { $config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json; $configured = [string](Get-QuotaField $config ($Provider + 'Path')) } catch {}
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($configured)) { return [Environment]::ExpandEnvironmentVariables($configured.Trim()) }
    if (@('codex', 'grok', 'opencode') -contains $Provider) {
        $filename = if ($Provider -eq 'opencode') { 'opencode_go.json' } else { $Provider + '.json' }
        $local = Join-Path (Join-Path $StateRoot 'data') $filename
        if (Test-Path -LiteralPath $local -PathType Leaf) { return $local }
        $relative = switch ($Provider) { 'codex' { 'codex-quota-desktop\codex_quota_live.json' } 'grok' { 'grok-weekly-quota-widget\data.json' } 'opencode' { 'opencode_go_live.json' } }
        $found = Resolve-QuotaDockIntegrationPath -AppRoot $AppRoot -RelativePath $relative
        if (-not [string]::IsNullOrWhiteSpace($found)) { return $found }
        return $local
    }
    $customPath = Join-Path $StateRoot 'custom_providers.json'
    if (Test-Path -LiteralPath $customPath -PathType Leaf) {
        try {
            $custom = Get-Content -LiteralPath $customPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($entry in @(Get-QuotaField $custom 'providers')) {
                if ((Get-QuotaField $entry 'id') -eq $Provider) { return [Environment]::ExpandEnvironmentVariables([string](Get-QuotaField $entry 'dataPath')) }
            }
        } catch {}
    }
    return Join-Path (Join-Path $StateRoot 'custom-data') ($Provider + '.json')
}

function Get-QuotaDockFileSummary {
    param([string]$Path, [string]$Provider)
    $data = $null
    $fileState = ''
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { $fileState = '尚未创建数据文件' }
    else {
        try { $data = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop }
        catch { $fileState = '数据文件格式错误 · 修复 JSON 后自动恢复' }
    }
    $summary = Get-QuotaSnapshotSummary $data $Provider
    if ($fileState) { $summary.Status = $fileState; $summary.Failed = ($fileState -match '错误') }
    return $summary
}
