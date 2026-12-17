param([Parameter(Mandatory = $true)][string]$OutputDirectory, [switch]$IncludeInsights)
$ErrorActionPreference = 'Stop'
$appRoot = Split-Path -Parent $PSScriptRoot
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ('QuotaDock-ui-' + [guid]::NewGuid().ToString('N'))
$oldLocal = $env:LOCALAPPDATA
$oldTemp = $env:TEMP
New-Item -ItemType Directory -Path $sandbox, $OutputDirectory -Force | Out-Null
try {
    $env:LOCALAPPDATA = Join-Path $sandbox 'local'
    $env:TEMP = Join-Path $sandbox 'temp'
    $state = Join-Path $env:LOCALAPPDATA 'QuotaDock'
    New-Item -ItemType Directory -Path $state, $env:TEMP -Force | Out-Null
    foreach ($name in @('quota_dock_paths.ps1', 'quota_data_contract.ps1', 'quota_history.ps1', 'launch_quota_small_widget.ps1', 'VERSION')) { Copy-Item -LiteralPath (Join-Path $appRoot $name) -Destination $sandbox }
    Copy-Item -LiteralPath (Join-Path $appRoot 'assets') -Destination $sandbox -Recurse
    '{"selected":[]}' | Set-Content -LiteralPath (Join-Path $state 'quota_center_state.json') -Encoding UTF8
    $sourceConfig = @{}
    foreach ($id in @('codex', 'opencode', 'grok', 'grokbot', 'muse', 'claude')) {
        $path = Join-Path $sandbox ($id + '.json')
        $sourceConfig[$id + 'Path'] = $path
        @{ source = 'official_console_background'; lastSuccessAt = [datetimeoffset]::UtcNow.AddMinutes(-2).ToString('o'); syncStatus = if ($id -eq 'grok') { 'error' } else { 'success' }; windows = @(@{ label = '周额度'; remainingPercent = 73 }) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding UTF8
    }
    if ($IncludeInsights) {
        $at=[datetimeoffset]::UtcNow.AddMinutes(-2)
        $samples=@()
        foreach($offset in @(60,30,0)){
            $samples += @{metricId='codex|周额度|quota|%';provider='codex';label='周额度';kind='quota';unit='%';at=$at.AddMinutes(-$offset).ToString('o');value=$(if($offset -eq 60){83}elseif($offset -eq 30){78}else{73});period=''}
            $samples += @{metricId='muse|钱包|balance|USD';provider='muse';label='钱包';kind='balance';unit='USD';at=$at.AddMinutes(-$offset).ToString('o');value=$(if($offset -eq 60){17}elseif($offset -eq 30){14}else{12.5});period=''}
        }
        @{version=1;samples=$samples} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $state 'quota_history.json') -Encoding UTF8
        @{lastSuccessAt=$at.ToString('o');syncStatus='success';windows=@(@{label='钱包';metricKind='balance';balance=12.5;unit='USD'})} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $sandbox 'muse.json') -Encoding UTF8
    }
    $sourceConfig | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'quota_sources.json') -Encoding UTF8
    $source = Get-Content -LiteralPath (Join-Path $appRoot 'quota_center.ps1') -Raw -Encoding UTF8
    $isolation = @'
function Ensure-HostProcess {}
function Start-Provider {}
function Write-HostRequest {}
function Start-QuotaDockUpdateCheck {}
function Sync-UpdateCheckState {}
function Sync-HostRuntimeState {}
function Start-ProviderSyncOnce {}
function Open-QuotaDockDoc { param($Path) $script:SmokeDoc = $Path }
function Show-QuotaBudgetNotification { param($Notification) $script:SmokeBudgetNotifications=@($script:SmokeBudgetNotifications)+$Notification }
'@
    $source = $source.Replace('$selected = Load-State', $isolation + "`n" + '$selected = Load-State')
    $source = $source.Replace('QuotaDockCenterMutex', 'QuotaDockUiSmokeMutex').Replace('QuotaDockShowCenter', 'QuotaDockUiSmokeShow')
    $verification = @'
    function Save-SmokeImage([string]$Name) {
        [System.Windows.Forms.Application]::DoEvents()
        $bitmap = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        try { $form.DrawToBitmap($bitmap, $form.ClientRectangle); $bitmap.Save((Join-Path $env:QUOTADOCK_SMOKE_OUTPUT $Name), [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bitmap.Dispose() }
    }
    function Find-SmokeControl($Parent, [string]$Text) {
        foreach ($control in $Parent.Controls) { if ($control.Text -eq $Text) { return $control }; $found = Find-SmokeControl $control $Text; if ($null -ne $found) { return $found } }
        return $null
    }
    Save-SmokeImage 'quota-onboarding.png'
    $start = Find-SmokeControl $form '开始使用'
    if ($null -eq $start) { throw 'Onboarding button missing' }
    $start.PerformClick()
    if (-not (Test-OnboardingSeen)) { throw 'Onboarding acknowledgement was not persisted' }
    $openTimer.Stop()
    Save-SmokeImage 'quota-center-status.png'
    if ($script:ProviderDataLabels['grok'].Text -notmatch '同步失败') { throw 'Failure state missing' }
    if ($script:ProviderDataLabels['claude'].Text -notmatch '非自动同步') { throw 'Claude manual marker missing' }
    Set-ProviderEnabled 'claude' $true
    if (@(Load-State) -notcontains 'claude') { throw 'Provider enable was not persisted' }
    Set-ProviderEnabled 'claude' $false
    if (@(Load-State).Count -ne 0) { throw 'Empty provider selection was not preserved' }
    $scrollHost.ScrollControlIntoView($script:ProviderDataLabels['claude'])
    Save-SmokeImage 'quota-center-claude.png'
    $cta = Find-SmokeControl $form '首次配置与恢复 →'
    $onLink = [System.Windows.Forms.LinkLabel].GetMethod('OnLinkClicked', [Reflection.BindingFlags]'Instance,NonPublic')
    $onLink.Invoke($cta, @([System.Windows.Forms.LinkLabelLinkClickedEventArgs]::new($cta.Links[0]))) | Out-Null
    if ($script:SmokeDoc -ne 'docs\deployment-guide.md') { throw 'Recovery link did not reach guide' }
    Write-Output 'QUOTA_CENTER_UI_SMOKE_PASS onboarding, scroll, setup link, manual status, failure, selection persistence'
'@
    if ($IncludeInsights) {
        $verification += "`n"
        $verification += @'
    $script:SmokeBudgetNotifications=@()
    $script:InsightFailure=''
    foreach($provider in @('codex','muse')){
        $script:InsightProvider=$provider
        $insightDriver=New-Object System.Windows.Forms.Timer
        $insightDriver.Interval=250
        $insightDriver.Add_Tick({
            $dialog=@([System.Windows.Forms.Application]::OpenForms | Where-Object {$_.Text -like '*本地趋势与预算提醒'}) | Select-Object -First 1
            if($null -eq $dialog){return}
            $insightDriver.Stop()
            try{
                $check=Find-SmokeControl $dialog '启用此窗口预算提醒'
                if($check.Checked){throw 'budget notifications must initially be disabled'}
                $numeric=@($dialog.Controls | Where-Object {$_ -is [System.Windows.Forms.NumericUpDown]})[0]
                if($script:InsightProvider -eq 'codex'){
                    if($null -eq (Find-SmokeControl $dialog '剩余 73% · 已用 27%')){throw 'quota remaining/used semantics missing'}
                    $numeric.Value=80
                }else{
                    if($null -eq (Find-SmokeControl $dialog '余额 12.5USD')){throw 'balance semantics missing'}
                    $numeric.Value=13
                }
                $check.Checked=$true
                (Find-SmokeControl $dialog '保存提醒设置').PerformClick()
                if(-not (Test-Path -LiteralPath $script:QuotaBudgetPath)){throw 'budget setting not persisted'}
                $bitmap=New-Object System.Drawing.Bitmap($dialog.Width,$dialog.Height)
                try{$dialog.DrawToBitmap($bitmap,$dialog.ClientRectangle);$bitmap.Save((Join-Path $env:QUOTADOCK_SMOKE_OUTPUT ('quota-insights-'+$script:InsightProvider+'.png')),[System.Drawing.Imaging.ImageFormat]::Png)}finally{$bitmap.Dispose()}
            }catch{$script:InsightFailure=$_.Exception.Message}
            finally{$dialog.Close()}
        })
        $insightDriver.Start()
        Open-QuotaInsights $provider
        $insightDriver.Dispose()
        if($script:InsightFailure){throw $script:InsightFailure}
    }
    Update-ProviderDataSummary
    if($script:SmokeBudgetNotifications.Count -ne 2){throw 'two explicitly enabled independent metric rules should notify'}
    Update-ProviderDataSummary
    if($script:SmokeBudgetNotifications.Count -ne 2){throw 'unchanged low snapshot should not notify again'}
    $wallet=@($script:SmokeBudgetNotifications | Where-Object {$_.kind -eq 'balance'})[0]
    if($wallet.unit -ne 'USD' -or $wallet.value -ne 12.5){throw 'wallet alert must not become percent'}
    $settings=Read-QuotaLocalState $script:QuotaBudgetPath 'rules'
    $settings.rules | ForEach-Object {$_.enabled=$false}
    $script:QuotaBudget=$settings
    Save-QuotaLocalState $script:QuotaBudgetPath $settings
    Update-ProviderDataSummary
    if($script:SmokeBudgetNotifications.Count -ne 2){throw 'disabled rules should stay quiet'}
    Write-Output 'QUOTA_INSIGHTS_UI_SMOKE_PASS quota/balance charts, default-off, save, two scoped notification callbacks, dedup, disable'
'@
    }
    $env:QUOTADOCK_SMOKE_OUTPUT = [IO.Path]::GetFullPath($OutputDirectory)
    $source = $source.Replace('[System.Windows.Forms.Application]::Run($form)', $verification)
    $copy = Join-Path $sandbox 'quota_center.ps1'
    [IO.File]::WriteAllText($copy, $source, [Text.UTF8Encoding]::new($false))
    & (Get-Process -Id $PID).Path -NoProfile -File $copy
    if ($LASTEXITCODE -ne 0) { throw ('Isolated center exited with code ' + $LASTEXITCODE) }
} catch {
    Write-Output ('QUOTA_CENTER_UI_SMOKE_FAIL: ' + $_.Exception.Message)
    throw
} finally {
    $env:LOCALAPPDATA = $oldLocal
    $env:TEMP = $oldTemp
    Remove-Item Env:QUOTADOCK_SMOKE_OUTPUT -ErrorAction SilentlyContinue
    $resolved = [IO.Path]::GetFullPath($sandbox)
    if ($resolved.StartsWith([IO.Path]::GetFullPath($oldTemp), [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue }
}
