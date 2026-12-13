param([string]$OutputDirectory = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$hostPath = Join-Path $root 'quota_fusion_host.ps1'
$source = Get-Content -LiteralPath $hostPath -Raw -Encoding UTF8
$main = [regex]::Match($source, '(?ms)^try \{\r?\n    if \(\$Provider')
$library = $source.Substring(0, $main.Index) -replace '\$baseDir = Split-Path -Parent \$MyInvocation\.MyCommand\.Path', '$baseDir = Split-Path -Parent $hostPath'
$oldLocal = $env:LOCALAPPDATA
$oldTemp = $env:TEMP
$sandbox = Join-Path $oldTemp ('QuotaDock-host-data-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $sandbox | Out-Null
$env:LOCALAPPDATA = $sandbox
$env:TEMP = $sandbox
try {
    . ([scriptblock]::Create($library))
    $file = Join-Path $sandbox 'claude.json'
    $fixture = @{ title = '示例钱包'; source = 'manual'; lastSuccessAt = [datetimeoffset]::UtcNow.ToString('o'); syncStatus = 'success'; windows = @(@{ metricKind = 'balance'; balance = 12.5; unit = 'USD'; resetAt = [datetimeoffset]::UtcNow.AddDays(1).ToString('o') }) }
    $fixture | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file -Encoding UTF8
    $script:DataDefaults['claude'] = $file
    $script:ExplicitDataSources['claude'] = $true
    $data = Read-QuotaData $file
    $model = Get-WindowsProviderModel 'claude' $data $script:Profiles['claude']
    if ($model.Rows[0].Remaining -ne '12.5USD' -or $null -ne $model.Rows[0].RemainingNumber -or $model.Rows[0].ResetText -ne '余额无固定重置') { throw 'Balance projection failed' }
    '{broken' | Set-Content -LiteralPath $file -Encoding UTF8
    $failed = Get-WindowsProviderModel 'claude' (Read-QuotaData $file) $script:Profiles['claude']
    if (-not $failed.Error -or $failed.Rows[0].Remaining -ne '12.5USD') { throw 'Malformed snapshot must preserve cached quota and show error' }
    $fixture | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file -Encoding UTF8
    $recovered = Get-WindowsProviderModel 'claude' (Read-QuotaData $file) $script:Profiles['claude']
    if ($recovered.Error) { throw 'Repaired snapshot did not recover' }
    $reset = [datetimeoffset]::UtcNow.AddDays(2).ToOffset([timespan]::FromHours(-7))
    $probe = Get-WindowsProviderModel 'claude' ([pscustomobject]@{ windows = @([pscustomobject]@{ remainingPercent = 42; resetAt = $reset.ToString('o'); resetText = '过期静态时间' }) }) $script:Profiles['claude']
    if ($probe.Rows[0].ResetText -ne $reset.LocalDateTime.ToString('M月d日 HH:mm')) { throw 'Structured reset timestamp must override legacy text in local timezone' }
    if ($OutputDirectory) {
        New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
        $card = New-Card 'claude'
        $cards = New-Object System.Collections.ArrayList
        [void]$cards.Add($card)
        $form = New-FloatWindow $cards (New-Object System.Drawing.Point(80, 80))
        $card.Window = $form
        try {
            $form.Show()
            [System.Windows.Forms.Application]::DoEvents()
            $bitmap = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
            try { $form.DrawToBitmap($bitmap, $form.ClientRectangle); $bitmap.Save((Join-Path $OutputDirectory 'quota-balance-floater.png'), [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
        } finally { $form.Dispose() }
    }
    Write-Output 'QUOTA_HOST_DATA_SMOKE_PASS balance, cache retention, file recovery, reset timezone'
} finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:TEMP = $oldTemp
    $resolved = [IO.Path]::GetFullPath($sandbox)
    if ($resolved.StartsWith([IO.Path]::GetFullPath($oldTemp), [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue }
}
