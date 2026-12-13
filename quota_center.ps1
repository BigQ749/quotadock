param(
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

# Enable native per-monitor DPI rendering before WinForms creates any controls.
# Without this, Windows can bitmap-scale the whole borderless window, which
# makes both text and rounded edges look soft on high-DPI displays.
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class QuotaCenterDpiNative {
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("shcore.dll")]
    private static extern int SetProcessDpiAwareness(int value);
    public static void Enable() {
        try {
            if (SetProcessDpiAwarenessContext(new IntPtr(-4))) {
                return;
            }
        }
        catch {
        }
        try {
            SetProcessDpiAwareness(2);
        }
        catch {
        }
    }
}
'@

[QuotaCenterDpiNative]::Enable()

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $root 'quota_dock_paths.ps1')
. (Join-Path $root 'quota_data_contract.ps1')
. (Join-Path $root 'quota_history.ps1')
$requestFile = Join-Path $env:TEMP 'quotadock-host-requests.txt'
$stateRoot = Join-Path $env:LOCALAPPDATA 'QuotaDock'
$hostStateFile = Join-Path $stateRoot 'host_state.json'
$stateFile = Join-Path $stateRoot 'quota_center_state.json'
$customConfigPath = Join-Path $stateRoot 'custom_providers.json'
$customDataRoot = Join-Path $stateRoot 'custom-data'
$hiddenProviderPath = Join-Path $stateRoot 'quota_center_hidden.json'
$centerErrorLog = Join-Path $env:TEMP 'quota-center-error.log'
$onboardingSeenPath = Join-Path $stateRoot 'onboarding_seen.json'
$quotaDockDocsRoot = 'https://github.com/BigQ749/quotadock'

function Resolve-QuotaDockPowerShell {
    $candidates = New-Object System.Collections.ArrayList
    $command = Get-Command pwsh.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $command -and -not [string]::IsNullOrWhiteSpace($command.Source)) {
        [void]$candidates.Add($command.Source)
    }
    $programFiles = [Environment]::GetEnvironmentVariable('ProgramFiles')
    $programFilesX86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if (-not [string]::IsNullOrWhiteSpace($programFiles)) {
        [void]$candidates.Add((Join-Path $programFiles 'PowerShell\7\pwsh.exe'))
    }
    if (-not [string]::IsNullOrWhiteSpace($programFilesX86)) {
        [void]$candidates.Add((Join-Path $programFilesX86 'PowerShell\7\pwsh.exe'))
    }
    $legacy = Get-Command powershell.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $legacy -and -not [string]::IsNullOrWhiteSpace($legacy.Source)) {
        [void]$candidates.Add($legacy.Source)
    }
    $windir = [Environment]::GetEnvironmentVariable('SystemRoot')
    if (-not [string]::IsNullOrWhiteSpace($windir)) {
        [void]$candidates.Add((Join-Path $windir 'System32\WindowsPowerShell\v1.0\powershell.exe'))
        [void]$candidates.Add((Join-Path $windir 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'))
    }
    $resolved = @($candidates | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)
    if ($resolved.Count -eq 0) {
        throw 'QuotaDock 需要 PowerShell（优先 pwsh.exe / PowerShell 7+，否则 Windows PowerShell 5.1），但本机未找到。可从 https://aka.ms/powershell-release?tag=stable 安装 PowerShell 7，或确认系统自带的 powershell.exe 可用。'
    }
    return [string]$resolved[0]
}
$powershell = Resolve-QuotaDockPowerShell
$appIconPath = Join-Path $root 'assets\app\QuotaDock.ico'

$providers = [ordered]@{
    codex = [pscustomobject]@{
        Title = 'Codex'
        Description = '5 小时 / 周 · 独立浮窗'
    }
    opencode = [pscustomobject]@{
        Title = 'OpenCode Go'
        Description = '5 小时 / 周 / 月 · 独立浮窗'
    }
    grok = [pscustomobject]@{
        Title = 'Grok'
        Description = '周额度 · 独立浮窗'
    }
    grokbot = [pscustomobject]@{
        Title = 'Grok Bot'
        Description = '周额度 · 可选同步器'
    }
    muse = [pscustomobject]@{
        Title = 'Muse'
        Description = '周额度 · 可选同步器'
    }
    claude = [pscustomobject]@{
        Title = 'Claude'
        Description = '周额度 · 手动 JSON / 预览'
    }
    antigravity = [pscustomobject]@{
        Title = 'Antigravity'
        Description = 'Gemini Models & Other Models · 5h / 周'
    }
}

$builtInProviderIds = @('codex', 'opencode', 'grok', 'grokbot', 'muse', 'claude', 'antigravity')

function Import-CustomProviders {
    if (-not (Test-Path -LiteralPath $customConfigPath)) {
        return
    }
    try {
        $config = Get-Content -LiteralPath $customConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($entry in @($config.providers)) {
            $id = ([string]$entry.id).Trim().ToLowerInvariant()
            $title = ([string]$entry.title).Trim()
            if ([string]::IsNullOrWhiteSpace($id) -or
                $id -notmatch '^[a-z0-9][a-z0-9_-]{1,31}$' -or
                [string]::IsNullOrWhiteSpace($title) -or
                $providers.Keys -contains $id) {
                continue
            }
            $description = ([string]$entry.description).Trim()
            if ([string]::IsNullOrWhiteSpace($description)) {
                $description = '自定义额度 · 本地 JSON'
            }
            $providers[$id] = [pscustomobject]@{
                Title       = $title
                Description = $description
                BrandPath   = [Environment]::ExpandEnvironmentVariables(([string]$entry.brandPath).Trim())
            }
        }
    }
    catch {
        # A malformed custom file must not prevent the three built-in cards from opening.
    }
}

function Get-JsonValue {
    param($Object, [string]$Name)
    if ($null -eq $Object) {
        return $null
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

Import-CustomProviders

if ($SelfTest) {
    $launcher = Join-Path $root 'launch_quota_small_widget.ps1'
    if (-not (Test-Path -LiteralPath $launcher)) {
        throw ('缺少额度浮窗启动器: ' + $launcher)
    }
    if (-not (Test-Path -LiteralPath $root)) {
        throw ('项目目录不存在: ' + $root)
    }
    Write-Output 'QUOTA_CENTER_SELFTEST_PASS'
    Write-Output ('ROOT=' + $root)
    Write-Output ('REQUEST_FILE=' + $requestFile)
    Write-Output ('PROVIDERS=' + (($providers.Keys -join ',')))
    exit 0
}

$mutex = New-Object System.Threading.Mutex($false, 'Local\QuotaDockCenterMutex')
$hasMutex = $false
try {
    $hasMutex = $mutex.WaitOne(0)
}
catch {
    $hasMutex = $true
}
if (-not $hasMutex) {
    # Another center instance is already running (usually in the tray). Ask it
    # to show its window, then exit: the shortcut stays a fast "show" action
    # instead of silently doing nothing.
    try {
        $showEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\QuotaDockShowCenter')
        $showEvent.Set() | Out-Null
        $showEvent.Dispose()
    }
    catch {
    }
    $mutex.Dispose()
    exit 0
}

$script:ShowCenterEvent = $null
try {
    $script:ShowCenterEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\QuotaDockShowCenter')
}
catch {
    $script:ShowCenterEvent = $null
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$quotaDockMenuRefs = @(
    [System.Drawing.Color].Assembly.Location,
    [System.Windows.Forms.ToolStripProfessionalRenderer].Assembly.Location
)
Add-Type -ReferencedAssemblies $quotaDockMenuRefs @'
using System.Drawing;
using System.Windows.Forms;

public sealed class QuotaDockMenuColorTable : ProfessionalColorTable {
    public override Color ToolStripDropDownBackground { get { return Color.FromArgb(27, 33, 43); } }
    public override Color MenuBorder { get { return Color.FromArgb(70, 82, 100); } }
    public override Color MenuItemBorder { get { return Color.FromArgb(74, 116, 151); } }
    public override Color MenuItemSelected { get { return Color.FromArgb(46, 69, 91); } }
    public override Color MenuItemSelectedGradientBegin { get { return Color.FromArgb(46, 69, 91); } }
    public override Color MenuItemSelectedGradientEnd { get { return Color.FromArgb(40, 59, 79); } }
    public override Color MenuItemPressedGradientBegin { get { return Color.FromArgb(37, 57, 75); } }
    public override Color MenuItemPressedGradientMiddle { get { return Color.FromArgb(37, 57, 75); } }
    public override Color MenuItemPressedGradientEnd { get { return Color.FromArgb(31, 47, 63); } }
    public override Color ImageMarginGradientBegin { get { return Color.FromArgb(27, 33, 43); } }
    public override Color ImageMarginGradientMiddle { get { return Color.FromArgb(27, 33, 43); } }
    public override Color ImageMarginGradientEnd { get { return Color.FromArgb(27, 33, 43); } }
    public override Color SeparatorDark { get { return Color.FromArgb(66, 78, 95); } }
    public override Color SeparatorLight { get { return Color.FromArgb(35, 43, 55); } }
}

public sealed class QuotaDockMenuRenderer : ToolStripProfessionalRenderer {
    public QuotaDockMenuRenderer() : base(new QuotaDockMenuColorTable()) {
        RoundedEdges = true;
    }
}
'@
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class QuotaCenterNativeWindow {
    private static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    private const UInt32 SWP_NOSIZE = 0x0001;
    private const UInt32 SWP_NOMOVE = 0x0002;
    private const UInt32 SWP_SHOWWINDOW = 0x0040;
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(
        IntPtr hWnd,
        IntPtr hWndInsertAfter,
        int x,
        int y,
        int cx,
        int cy,
        UInt32 flags);
    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();
    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hWnd, UInt32 msg, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hWnd, int attr, ref int attrValue, int attrSize);
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
    private static extern int SetWindowTheme(IntPtr hWnd, string pszSubAppName, string pszSubIdList);
    public static void EnableDarkTitleBar(IntPtr hWnd) {
        try {
            int val = 1;
            DwmSetWindowAttribute(hWnd, 20, ref val, sizeof(int));
        } catch { }
    }
    public static void EnableDarkScrollBar(IntPtr hWnd) {
        try {
            SetWindowTheme(hWnd, "DarkMode_Explorer", null);
        } catch { }
    }
    public static void BringToTop(IntPtr hWnd) {
        SetWindowPos(hWnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
        SetForegroundWindow(hWnd);
    }
    public static void BeginDrag(IntPtr hWnd) {
        ReleaseCapture();
        SendMessage(hWnd, 0xA1, new IntPtr(2), IntPtr.Zero);
    }
}
'@

$script:CenterReady = $false
$script:CenterExiting = $false
$script:SelectedProviders = @()
$script:ProviderChecks = @{}
$script:TrayItems = @{}
$script:StatusLabel = $null
$script:OpenTimer = $null
$script:CenterHidden = $false
$script:BrandImages = @{}
$script:CardToggles = @{}
$script:ProviderStatusLabels = @{}
$script:ProviderDataLabels = @{}
$script:ProviderLiveMetrics = @{}
$script:ProviderBrandImages = @{}
$script:ProviderHoverState = @{}
$script:ProviderAccents = @{
    codex       = @(120, 188, 255)
    opencode    = @(170, 145, 255)
    grok        = @(255, 173, 115)
    grokbot     = @(90, 200, 175)
    muse        = @(120, 170, 255)
    claude      = @(217, 119, 87)
    antigravity = @(125, 168, 255)
}
$script:QuotaHistoryPath = Join-Path $stateRoot 'quota_history.json'
$script:QuotaBudgetPath = Join-Path $stateRoot 'quota_alerts.json'
$script:QuotaNotificationPath = Join-Path $stateRoot 'quota_alert_state.json'
$script:QuotaHistory = Read-QuotaLocalState $script:QuotaHistoryPath 'samples'
$script:QuotaBudget = Read-QuotaLocalState $script:QuotaBudgetPath 'rules'
$script:QuotaNotificationState = Read-QuotaLocalState $script:QuotaNotificationPath 'states'
$script:ProviderToggles = @{}
$script:RestartCenter = $false
$script:ActualProviderState = @{}
$script:HostStateAvailable = $false
$script:HostStateUpdatedAt = $null
$script:StateTimer = $null
$script:ProviderSyncTimer = $null
$script:PendingProviderActions = @{}
$script:PendingProviderSince = @{}
$script:UpdateCheckStarted = $false
$script:UpdateCheckProcess = $null
$script:UpdateCheckInProgress = $false
$script:UpdateResultConsumed = $false
$script:UpdateResultPath = Join-Path $env:TEMP ('quotadock-update-result-' + $PID + '.json')
$script:StartupProvidersLaunched = $false
$script:ShowTimer = $null

function Save-State {
    try {
        if (-not (Test-Path -LiteralPath $stateRoot)) {
            New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        }
        $payload = [pscustomobject]@{
            selected  = @($script:SelectedProviders)
            updatedAt = (Get-Date).ToString('o')
        }
        $json = $payload | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText(
            $stateFile,
            $json,
            (New-Object System.Text.UTF8Encoding($false))
        )
    }
    catch {
        if ($null -ne $script:StatusLabel) {
            $script:StatusLabel.Text = '设置保存失败：' + $_.Exception.Message
        }
    }
}

function Load-State {
    $default = @('codex', 'opencode', 'grok')
    if (-not (Test-Path -LiteralPath $stateFile)) {
        return $default
    }
    try {
        $data = Get-Content -LiteralPath $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $items = @($data.selected | ForEach-Object { [string]$_ })
        $valid = @($items | Where-Object { $providers.Keys -contains $_ })
        if ($null -ne $data.PSObject.Properties['selected']) {
            return $valid
        }
    }
    catch {
    }
    return $default
}

function Write-HostRequest {
    param(
        [ValidateSet('add', 'close', 'remove', 'refresh', 'shutdown')]
        [string]$Action,
        [string]$Provider
    )
    $line = $Action + '|' + $Provider + [Environment]::NewLine
    $encoding = New-Object System.Text.UTF8Encoding($false)
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            [System.IO.File]::AppendAllText($requestFile, $line, $encoding)
            return
        }
        catch {
            if ($attempt -eq 2) {
                throw
            }
            Start-Sleep -Milliseconds 40
        }
    }
}

function Start-Provider {
    param(
        [string]$Provider,
        [switch]$SkipHostCheck
    )
    $launcher = Join-Path $root 'launch_quota_small_widget.ps1'
    if (-not (Test-Path -LiteralPath $launcher)) {
        throw ('找不到启动器: ' + $launcher)
    }
    if (-not $SkipHostCheck) {
        Ensure-HostProcess
    }
    $arguments = @(
        '-NoProfile'
        '-ExecutionPolicy'
        'Bypass'
        '-File'
        $launcher
        '-Provider'
        $Provider
        '-SkipHost'
        '-Once'
    )
    Start-Process `
        -FilePath $powershell `
        -WindowStyle Hidden `
        -WorkingDirectory $root `
        -ArgumentList $arguments | Out-Null
    Write-HostRequest 'add' $Provider
}

function Start-ProviderSyncOnce {
    param([string]$Provider)
    if ([string]::IsNullOrWhiteSpace($Provider) -or -not ($script:SelectedProviders -contains $Provider)) {
        return
    }
    $launcher = Join-Path $root 'launch_quota_small_widget.ps1'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        return
    }
    try {
        Start-Process `
            -FilePath $powershell `
            -WindowStyle Hidden `
            -WorkingDirectory $root `
            -ArgumentList @(
                '-NoProfile'
                '-ExecutionPolicy'
                'Bypass'
                '-File'
                $launcher
                '-Provider'
                $Provider
                '-SkipHost'
                '-Once'
            ) | Out-Null
    }
    catch {
        Write-CenterError ('sync-once-' + $Provider) $_
    }
}

function Set-Status {
    param([string]$Message)
    if ($null -ne $script:StatusLabel) {
        $script:StatusLabel.Text = $Message
    }
}

function Test-ProviderRegistered {
    param([string]$Provider)
    return $providers.Keys -contains $Provider
}

function Ensure-HostProcess {
    # The host records its PID in host_state.json; the file + process check is
    # milliseconds and skips the launch when the host is already live.
    $known = Read-HostRuntimeState
    if ($null -ne $known) {
        return
    }
    $hostPath = Join-Path $root 'quota_fusion_host.ps1'
    if (-not (Test-Path -LiteralPath $hostPath)) {
        throw ('找不到宿主脚本: ' + $hostPath)
    }
    # Start-Process is asynchronous and the host self-converges via a named
    # mutex, so a stale host_state.json cannot cause duplicate hosts here.
    Start-Process -FilePath $powershell -WindowStyle Hidden -WorkingDirectory $root -ArgumentList @(
        '-NoProfile'
        '-ExecutionPolicy'
        'Bypass'
        '-File'
        $hostPath
    ) | Out-Null
}

function Get-QuotaDockOwnedProcesses {
    param([string[]]$Patterns)
    return @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $process = $_
        $_.ProcessId -ne $PID -and
        $_.Name -in @('pwsh.exe', 'powershell.exe', 'python.exe', 'pythonw.exe') -and
        $null -ne $_.CommandLine -and
        (@($Patterns | Where-Object { [string]$process.CommandLine -like [string]$_ }).Count -gt 0)
    })
}

function Stop-QuotaDockSyncProcesses {
    $patterns = @(
        '*codex_quota_fetch_loop.ps1*',
        '*codex_quota_sync.ps1*',
        '*grok-weekly-quota-widget*monitor.py*--sync-only*',
        '*grok-weekly-quota-widget*monitor.py*--sync-once*',
        '*opencode_go_background_sync.ps1*',
        '*opencode_go_browser_bridge.ps1*'
    )
    foreach ($process in @(Get-QuotaDockOwnedProcesses $patterns)) {
        Stop-Process -Id ([int]$process.ProcessId) -Force -ErrorAction SilentlyContinue
    }
}

function Stop-QuotaDockHost {
    # Ask the single host to close all cards first, then use its exact PID as a
    # bounded fallback if an older host is stuck in a modal/native call.
    try {
        Write-HostRequest 'shutdown' '*'
    }
    catch {
        Write-CenterError 'shutdown-host-request' $_
    }
    $patterns = @('*quota_fusion_host.ps1*')
    $deadline = [datetime]::UtcNow.AddMilliseconds(1200)
    do {
        $running = @(Get-QuotaDockOwnedProcesses $patterns)
        if ($running.Count -eq 0) {
            break
        }
        Start-Sleep -Milliseconds 100
    } while ([datetime]::UtcNow -lt $deadline)
    foreach ($process in @(Get-QuotaDockOwnedProcesses $patterns)) {
        Stop-Process -Id ([int]$process.ProcessId) -Force -ErrorAction SilentlyContinue
    }

    # Clean up any legacy standalone windows from earlier versions as well;
    # these are QuotaDock-owned scripts, not provider applications.
    $legacyPatterns = @('*quota_small_widget.ps1*', '*quota_fusion_desktop.ps1*')
    foreach ($process in @(Get-QuotaDockOwnedProcesses $legacyPatterns)) {
        Stop-Process -Id ([int]$process.ProcessId) -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $requestFile -Force -ErrorAction SilentlyContinue
}

function Start-QuotaDockUpdateCheck {
    if ($script:UpdateCheckStarted) {
        return
    }
    $script:UpdateCheckStarted = $true
    $updateScript = Join-Path $root 'check_for_updates.ps1'
    if (-not (Test-Path -LiteralPath $updateScript)) {
        return
    }
    try {
        Start-Process -FilePath $powershell -WindowStyle Hidden -WorkingDirectory $root -ArgumentList @(
            '-NoProfile'
            '-ExecutionPolicy'
            'Bypass'
            '-File'
            $updateScript
            '-ShowDialog'
            '-InstallRoot'
            $root
            '-CenterPid'
            ([string]$PID)
        ) | Out-Null
    }
    catch {
        Write-CenterError 'update-check' $_
    }
}

function Start-QuotaDockLocalUpdate {
    param(
        [string]$DownloadUrl,
        [string]$ExpectedSha256,
        [string]$TargetVersion
    )
    if ([string]::IsNullOrWhiteSpace($DownloadUrl) -or
        [string]::IsNullOrWhiteSpace($ExpectedSha256) -or
        $ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') {
        [System.Windows.Forms.MessageBox]::Show(
            $form,
            '该版本没有可验证的更新包，QuotaDock 已停止本次更新。请稍后重试。',
            '无法安全更新',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        Set-Status '更新包缺少 SHA-256 校验值'
        return $false
    }
    $updater = Join-Path $root 'install_quota_update.ps1'
    if (-not (Test-Path -LiteralPath $updater)) {
        [System.Windows.Forms.MessageBox]::Show(
            $form,
            '本机缺少本地更新组件，无法替换当前版本。',
            '无法安全更新',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        Set-Status '本地更新组件不存在'
        return $false
    }
    try {
        Start-Process -FilePath $powershell -WindowStyle Hidden -WorkingDirectory $root -ArgumentList @(
            '-NoProfile'
            '-ExecutionPolicy'
            'Bypass'
            '-File'
            $updater
            '-PackageUrl'
            $DownloadUrl
            '-ExpectedSha256'
            $ExpectedSha256
            '-TargetVersion'
            $TargetVersion
            '-InstallRoot'
            $root
            '-ParentPid'
            ([string]$PID)
            '-RestartCenter'
        ) | Out-Null
        Set-Status ('正在下载 QuotaDock ' + $TargetVersion + '，完成后会自动重启…')
        Exit-Center
        return $true
    }
    catch {
        Write-CenterError 'start-local-update' $_
        [System.Windows.Forms.MessageBox]::Show(
            $form,
            ('启动本地更新失败：' + $_.Exception.Message),
            '无法更新 QuotaDock',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        Set-Status '更新启动失败'
        return $false
    }
}

function Invoke-QuotaDockUpdateCheck {
    $updateScript = Join-Path $root 'check_for_updates.ps1'
    if (-not (Test-Path -LiteralPath $updateScript)) {
        Set-Status '更新模块不存在'
        return
    }
    if ($script:UpdateCheckInProgress) {
        Set-Status '更新检查仍在进行…'
        return
    }
    try {
        if (Test-Path -LiteralPath $script:UpdateResultPath) {
            Remove-Item -LiteralPath $script:UpdateResultPath -Force -ErrorAction SilentlyContinue
        }
        $script:UpdateResultConsumed = $false
        $script:UpdateCheckProcess = Start-Process -FilePath $powershell -WindowStyle Hidden -WorkingDirectory $root -PassThru -ArgumentList @(
            '-NoProfile'
            '-ExecutionPolicy'
            'Bypass'
            '-File'
            $updateScript
            '-Force'
            '-Interactive'
            '-ResultPath'
            $script:UpdateResultPath
            '-ResultOnly'
        )
        $script:UpdateCheckInProgress = $true
        Set-Status '正在检查 QuotaDock 更新…'
    }
    catch {
        Write-CenterError 'manual-update-check' $_
        Set-Status ('更新检查失败：' + $_.Exception.Message)
    }
}

function Write-CenterError {
    param([string]$Context, $ErrorRecord)
    try {
        Add-Content -LiteralPath $centerErrorLog -Value ((Get-Date).ToString('o') + ' ' + $Context + "`r`n" + ($ErrorRecord | Out-String)) -Encoding UTF8
    }
    catch {
    }
}

function Read-HostRuntimeState {
    if (-not (Test-Path -LiteralPath $hostStateFile)) {
        return $null
    }
    try {
        $state = Get-Content -LiteralPath $hostStateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $hostPid = [int](Get-JsonValue $state 'hostPid')
        if ($hostPid -le 0) {
            return $null
        }
        # This runs on the WinForms UI timer. WMI command-line inspection here
        # made dragging the center and its menus visibly stutter. The state
        # file is written by the host and already carries its PID; a cheap
        # process existence/type check is sufficient for this local handshake.
        $process = Get-Process -Id $hostPid -ErrorAction SilentlyContinue
        if ($null -eq $process -or $process.ProcessName -notin @('pwsh', 'powershell')) {
            return $null
        }
        $updatedAt = [string](Get-JsonValue $state 'updatedAt')
        if ([string]::IsNullOrWhiteSpace($updatedAt)) {
            return $null
        }
        $age = [datetimeoffset]::Now - [datetimeoffset]::Parse($updatedAt)
        if ($age.TotalSeconds -gt 20) {
            return $null
        }
        return $state
    }
    catch {
        return $null
    }
}

function Test-ProviderActuallyOpen {
    param([string]$Provider)
    if (-not $script:ActualProviderState.ContainsKey($Provider)) {
        return $false
    }
    $state = $script:ActualProviderState[$Provider]
    $open = [bool](Get-JsonValue $state 'open')
    $visibleProperty = Get-JsonValue $state 'visible'
    return $open -and ($null -eq $visibleProperty -or [bool]$visibleProperty)
}

function Get-ProviderRuntimeCaption {
    param([string]$Provider)
    if ($script:PendingProviderActions.ContainsKey($Provider)) {
        switch ([string]$script:PendingProviderActions[$Provider]) {
            'opening' { return '启动中…' }
            'closing' { return '关闭中…' }
        }
    }
    if (Test-ProviderActuallyOpen $Provider) {
        $state = $script:ActualProviderState[$Provider]
        if ([bool](Get-JsonValue $state 'minimized')) {
            return '已打开 · 已最小化'
        }
        return '已打开'
    }
    if (-not $script:HostStateAvailable) {
        return '宿主未连接'
    }
    return '未打开'
}

function Sync-HostRuntimeState {
    $state = Read-HostRuntimeState
    $script:ActualProviderState = @{}
    $script:HostStateAvailable = $null -ne $state
    $script:HostStateUpdatedAt = if ($null -ne $state) { [string](Get-JsonValue $state 'updatedAt') } else { $null }
    if ($null -ne $state) {
        foreach ($entry in @(Get-JsonValue $state 'providers')) {
            $id = ([string](Get-JsonValue $entry 'id')).Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($id)) {
                $script:ActualProviderState[$id] = $entry
            }
        }
    }
    $now = [datetime]::UtcNow
    foreach ($provider in $providers.Keys) {
        $isOpen = Test-ProviderActuallyOpen $provider
        $pending = if ($script:PendingProviderActions.ContainsKey($provider)) { [string]$script:PendingProviderActions[$provider] } else { '' }
        $pendingSince = if ($script:PendingProviderSince.ContainsKey($provider)) { $script:PendingProviderSince[$provider] } else { $null }
        $pendingAge = if ($pendingSince -is [datetime]) { ($now - $pendingSince.ToUniversalTime()).TotalSeconds } else { 0 }
        $completionMessage = $null
        if ($isOpen -and $pending -eq 'opening') {
            $script:PendingProviderActions.Remove($provider)
            $script:PendingProviderSince.Remove($provider)
            $pending = ''
            $completionMessage = $providers[$provider].Title + ' 已打开'
        }
        elseif (-not $isOpen -and $pending -eq 'closing') {
            $script:PendingProviderActions.Remove($provider)
            $script:PendingProviderSince.Remove($provider)
            $pending = ''
            $completionMessage = $providers[$provider].Title + ' 已关闭'
        }
        elseif ($pending -ne '' -and $pendingAge -ge 8) {
            $script:PendingProviderActions.Remove($provider)
            $script:PendingProviderSince.Remove($provider)
            $pending = ''
            $completionMessage = $providers[$provider].Title + ' 操作已结束，当前为' + (Get-ProviderRuntimeCaption $provider)
        }
        $displayOpen = if ($pending -eq 'opening') { $true } elseif ($pending -eq 'closing') { $false } else { $isOpen }
        if ($script:ProviderChecks.ContainsKey($provider)) {
            $check = $script:ProviderChecks[$provider]
            if ($check.Checked -ne $displayOpen) {
                $check.Checked = $displayOpen
            }
        }
        if ($script:ProviderToggles.ContainsKey($provider)) {
            $visualToggle = $script:ProviderToggles[$provider]
            if ($visualToggle.Checked -ne $displayOpen) {
                $visualToggle.Checked = $displayOpen
                $visualToggle.Invalidate()
            }
        }
        Update-ProviderVisual $provider
        if (-not [string]::IsNullOrWhiteSpace($completionMessage)) {
            Set-Status $completionMessage
        }
    }
    Sync-TrayItems
}

function Open-QuotaDockUrl {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return }
    try {
        Start-Process $Url | Out-Null
    }
    catch {
        Write-CenterError 'open-url' $_
        Set-Status ('无法打开链接：' + $_.Exception.Message)
    }
}

function Open-QuotaDockDoc {
    param([string]$RelativePath)
    $normalized = ($RelativePath -replace '/', '\').TrimStart('\')
    $local = Join-Path $root $normalized
    if (Test-Path -LiteralPath $local -PathType Leaf) {
        Open-QuotaDockUrl $local
        return
    }
    $web = $quotaDockDocsRoot + '/blob/main/' + ($normalized -replace '\\', '/')
    Open-QuotaDockUrl $web
}

function Get-QuotaDockAppVersion {
    $versionPath = Join-Path $root 'VERSION'
    if (Test-Path -LiteralPath $versionPath) {
        return (Get-Content -LiteralPath $versionPath -Raw -Encoding UTF8).Trim()
    }
    return '未知'
}

function Test-OnboardingSeen {
    if (-not (Test-Path -LiteralPath $onboardingSeenPath)) {
        return $false
    }
    try {
        $data = Get-Content -LiteralPath $onboardingSeenPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return [bool](Get-JsonValue $data 'seen')
    }
    catch {
        return $false
    }
}

function Save-OnboardingSeen {
    if (-not (Test-Path -LiteralPath $stateRoot)) {
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
    }
    $payload = [ordered]@{
        seen      = $true
        seenAt    = [datetimeoffset]::Now.ToString('o')
        version   = Get-QuotaDockAppVersion
    }
    $json = ($payload | ConvertTo-Json -Depth 4) -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($onboardingSeenPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Show-UpdateResult {
    if (-not (Test-Path -LiteralPath $script:UpdateResultPath)) {
        return $false
    }
    try {
        $raw = Get-Content -LiteralPath $script:UpdateResultPath -Raw -Encoding UTF8
        $result = $raw | ConvertFrom-Json
        # Consume the result before showing a modal dialog. If the dialog or
        # cleanup throws, the state timer must not show the same failure again.
        Remove-Item -LiteralPath $script:UpdateResultPath -Force -ErrorAction Stop
        $current = [string](Get-JsonValue $result 'currentVersion')
        $latest = [string](Get-JsonValue $result 'latestVersion')
        $hasUpdate = [bool](Get-JsonValue $result 'hasUpdate')
        $releaseUrl = [string](Get-JsonValue $result 'releaseUrl')
        $downloadUrl = [string](Get-JsonValue $result 'downloadUrl')
        $expectedSha256 = [string](Get-JsonValue $result 'sha256')
        $checkError = [string](Get-JsonValue $result 'checkError')
        if ([string]::IsNullOrWhiteSpace($current)) { $current = '未知' }
        $canInstall = $hasUpdate -and
            -not [string]::IsNullOrWhiteSpace($downloadUrl) -and
            $expectedSha256 -match '^[A-Fa-f0-9]{64}$'
        $canOpenNotes = -not [string]::IsNullOrWhiteSpace($releaseUrl)

        if (-not [string]::IsNullOrWhiteSpace($checkError)) {
            if ($checkError -match '403|rate.?limit|限流|API.*quota') {
                $title = '暂时无法检查 QuotaDock 更新'
                $body = '当前版本：' + $current + [Environment]::NewLine + [Environment]::NewLine + 'GitHub 更新接口暂时限流，QuotaDock 仍可正常使用。稍后可再次点击“检查更新”。'
                $icon = [System.Windows.Forms.MessageBoxIcon]::Information
            }
            else {
                $title = 'QuotaDock 更新检查失败'
                $body = '当前版本：' + $current + [Environment]::NewLine + [Environment]::NewLine + '原因：' + $checkError
                $icon = [System.Windows.Forms.MessageBoxIcon]::Warning
            }
            if ($canOpenNotes) {
                $body += [Environment]::NewLine + [Environment]::NewLine + '点击“是”可打开发布页查看说明。'
                $choice = [System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::YesNo, $icon)
                if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
                    Open-QuotaDockUrl $releaseUrl
                }
            }
            else {
                [void][System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
            }
            Set-Status '更新检查已完成'
            return $true
        }

        if ($hasUpdate) {
            $title = '发现 QuotaDock 新版本'
            if ($canInstall) {
                $body = '当前版本：' + $current + [Environment]::NewLine + '最新版本：' + $latest + [Environment]::NewLine + [Environment]::NewLine + '“是”=下载并校验更新包（关闭窗口、替换文件并自动重启，不上传本地额度）。' + [Environment]::NewLine + '“否”=打开发布说明（release notes）。' + [Environment]::NewLine + '“取消”=稍后再说。'
                $choice = [System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::YesNoCancel, [System.Windows.Forms.MessageBoxIcon]::Information)
                if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
                    return (Start-QuotaDockLocalUpdate $downloadUrl $expectedSha256 $latest)
                }
                if ($choice -eq [System.Windows.Forms.DialogResult]::No -and $canOpenNotes) {
                    Open-QuotaDockUrl $releaseUrl
                    Set-Status '已打开更新说明'
                    return $true
                }
            }
            else {
                $body = '当前版本：' + $current + [Environment]::NewLine + '检测到版本：' + $latest + [Environment]::NewLine + [Environment]::NewLine + '远端没有可验证的更新包。为保护本地程序，本次不会安装。'
                if ($canOpenNotes) {
                    $body += [Environment]::NewLine + [Environment]::NewLine + '点击“是”打开发布说明。'
                    $choice = [System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Information)
                    if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
                        Open-QuotaDockUrl $releaseUrl
                    }
                }
                else {
                    [void][System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
                }
            }
            Set-Status '更新检查已完成'
            return $true
        }

        $title = 'QuotaDock 已是最新版'
        $body = '当前版本：' + $current + [Environment]::NewLine + '已检查版本：' + $latest + [Environment]::NewLine + [Environment]::NewLine + '目前不需要更新。'
        if ($canOpenNotes) {
            $body += [Environment]::NewLine + [Environment]::NewLine + '点击“是”可打开当前版本发布说明。'
            $choice = [System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Information)
            if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
                Open-QuotaDockUrl $releaseUrl
            }
        }
        else {
            [void][System.Windows.Forms.MessageBox]::Show($form, $body, $title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
        }
        Set-Status '更新检查已完成'
        return $true
    }
    catch {
        Write-CenterError 'read-update-result' $_
        Set-Status ('更新结果读取失败：' + $_.Exception.Message)
        return $false
    }
}

function Sync-UpdateCheckState {
    if (-not $script:UpdateCheckInProgress) { return }
    if ($script:UpdateResultConsumed) { return }
    if (Test-Path -LiteralPath $script:UpdateResultPath) {
        # Mark this result as consumed before entering the modal UI. This is a
        # one-shot handoff even if parsing, deletion, or MessageBox.Show fails.
        $script:UpdateResultConsumed = $true
        $script:UpdateCheckInProgress = $false
        $finishedProcess = $script:UpdateCheckProcess
        $script:UpdateCheckProcess = $null
        if ($null -ne $finishedProcess) {
            try { $finishedProcess.Dispose() } catch {}
        }
        [void](Show-UpdateResult)
        return
    }
    if ($null -ne $script:UpdateCheckProcess) {
        try {
            if ($script:UpdateCheckProcess.HasExited) {
                $script:UpdateCheckInProgress = $false
                $script:UpdateCheckProcess = $null
                Set-Status '更新检查未返回结果'
            }
        }
        catch {
            $script:UpdateCheckInProgress = $false
            $script:UpdateCheckProcess = $null
            Set-Status ('更新检查状态异常：' + $_.Exception.Message)
        }
    }
}

function Sync-TrayItems {
    foreach ($provider in $script:TrayItems.Keys) {
        if ($script:ProviderChecks.ContainsKey($provider)) {
            $item = $script:TrayItems[$provider]
            $item.Checked = Test-ProviderActuallyOpen $provider
            $item.Text = $providers[$provider].Title + '  ·  ' + (Get-ProviderRuntimeCaption $provider)
        }
    }
}

function Apply-ProviderSelection {
    param(
        [string]$Provider,
        [bool]$Enabled
    )
    if (-not $script:CenterReady) {
        return
    }
    try {
        if ($Enabled) {
            if (-not ($script:SelectedProviders -contains $Provider)) {
                $script:SelectedProviders = @($script:SelectedProviders + $Provider)
            }
            $script:PendingProviderActions[$Provider] = 'opening'
            $script:PendingProviderSince[$Provider] = [datetime]::UtcNow
            Start-Provider $Provider
            Set-Status (($providers[$Provider].Title) + ' 正在打开浮窗')
        }
        else {
            $script:SelectedProviders = @($script:SelectedProviders | Where-Object { $_ -ne $Provider })
            $script:PendingProviderActions[$Provider] = 'closing'
            $script:PendingProviderSince[$Provider] = [datetime]::UtcNow
            Write-HostRequest 'close' $Provider
            Set-Status (($providers[$Provider].Title) + ' 正在关闭浮窗')
        }
        Update-ProviderVisual $Provider
        Save-State
        Sync-TrayItems
    }
    catch {
        Set-Status (($providers[$Provider].Title) + ' 操作失败：' + $_.Exception.Message)
    }
}

function Show-Center {
    $script:CenterHidden = $false
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) {
        $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
    }
    $form.Show()
    $form.TopMost = $true
    $form.BringToFront()
    $form.Activate()
    [QuotaCenterNativeWindow]::BringToTop($form.Handle)
}

function Hide-Center {
    if ($null -ne $form -and -not $form.IsDisposed) {
        $script:CenterHidden = $true
        if ($null -ne $script:OpenTimer) {
            $script:OpenTimer.Stop()
        }
        $form.Hide()
    }
}

function Exit-Center {
    $script:CenterExiting = $true
    $script:CenterHidden = $true
    if ($null -ne $script:OpenTimer) {
        $script:OpenTimer.Stop()
    }
    if ($null -ne $script:ProviderSyncTimer) {
        $script:ProviderSyncTimer.Stop()
    }
    if ($null -ne $notify) {
        $notify.Visible = $false
    }
    Stop-QuotaDockHost
    Stop-QuotaDockSyncProcesses
    if ($null -ne $form -and -not $form.IsDisposed) {
        $form.Close()
    }
}

function Open-SelectedProviders {
    if ($script:StartupProvidersLaunched) {
        return
    }
    $script:StartupProvidersLaunched = $true
    # The host is already started early by the startup path; this only fans out
    # the provider launchers. Start-Process is asynchronous, so the three run
    # concurrently instead of one-by-one with sleeps.
    foreach ($provider in $script:SelectedProviders) {
        try {
            Start-Provider $provider -SkipHostCheck
        }
        catch {
            Set-Status (($providers[$provider].Title) + ' 启动失败：' + $_.Exception.Message)
        }
    }
}

function Protect-CenterWindow {
    if ($null -eq $form -or $form.IsDisposed -or -not $form.IsHandleCreated) {
        return
    }
    if (-not $form.Visible) {
        return
    }
    $form.TopMost = $true
    [QuotaCenterNativeWindow]::BringToTop($form.Handle)
}

function New-RoundedPath {
    param(
        [int]$Width,
        [int]$Height,
        [int]$Radius
    )
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $diameter = [Math]::Min($Radius * 2, [Math]::Min($Width, $Height))
    [void]$path.AddArc(0, 0, $diameter, $diameter, 180, 90)
    [void]$path.AddArc($Width - $diameter, 0, $diameter, $diameter, 270, 90)
    [void]$path.AddArc($Width - $diameter, $Height - $diameter, $diameter, $diameter, 0, 90)
    [void]$path.AddArc(0, $Height - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

function Set-RoundedRegion {
    param(
        [System.Windows.Forms.Control]$Control,
        [int]$Radius = 18
    )
    $path = New-RoundedPath $Control.Width $Control.Height $Radius
    try {
        $oldRegion = $Control.Region
        $Control.Region = New-Object System.Drawing.Region($path)
        if ($null -ne $oldRegion) {
            $oldRegion.Dispose()
        }
    }
    finally {
        $path.Dispose()
    }
}

function Set-ToolStripRoundedRegion {
    param(
        $Menu,
        [int]$Radius = 14
    )
    if ($null -eq $Menu -or $Menu.IsDisposed -or $Menu.Width -le 0 -or $Menu.Height -le 0) {
        return
    }
    $path = New-RoundedPath $Menu.Width $Menu.Height $Radius
    try {
        $oldRegion = $Menu.Region
        $Menu.Region = New-Object System.Drawing.Region($path)
        if ($null -ne $oldRegion) {
            $oldRegion.Dispose()
        }
    }
    finally {
        $path.Dispose()
    }
}

function Add-DragHandler {
    param([System.Windows.Forms.Control]$Control)
    $Control.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            [QuotaCenterNativeWindow]::BeginDrag($form.Handle)
        }
    })
}

function Load-BrandImage {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return $null
    }
    if ($script:BrandImages.ContainsKey($Name)) {
        return $script:BrandImages[$Name]
    }
    $path = if ([System.IO.Path]::IsPathRooted($Name)) { $Name } else { Join-Path $root ('assets\brand\' + $Name + '.png') }
    if (-not (Test-Path -LiteralPath $path)) {
        return $null
    }
    $image = [System.Drawing.Image]::FromFile($path)
    $script:BrandImages[$Name] = $image
    return $image
}

function Save-CustomProviderConfig {
    param([object[]]$Entries)
    if (-not (Test-Path -LiteralPath $stateRoot)) {
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
    }
    $payload = [pscustomobject]@{
        version   = 1
        providers = @($Entries)
    }
    $json = $payload | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($customConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-CustomProviderEntries {
    if (-not (Test-Path -LiteralPath $customConfigPath)) {
        return @()
    }
    try {
        $data = Get-Content -LiteralPath $customConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return @($data.providers)
    }
    catch {
        return @()
    }
}

function Write-CustomProviderTemplate {
    param([string]$Path, [string]$Title)
    $directory = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($directory) -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    if (Test-Path -LiteralPath $Path) {
        return
    }
    $template = [ordered]@{
        title     = $Title
        badge     = '自定义'
        status    = '等待同步'
        updatedAt = $null
        windows   = @(
            [ordered]@{
                label            = '周额度'
                remainingPercent = $null
                resetText        = '重置时间未知'
            }
        )
    }
    $json = $template | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Open-AddProviderDialog {
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = '添加其他平台'
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $dialog.ClientSize = New-Object System.Drawing.Size(820, 650)
    $dialog.MinimumSize = New-Object System.Drawing.Size(820, 650)
    $dialog.MinimizeBox = $false
    $dialog.MaximizeBox = $false
    $dialog.ShowInTaskbar = $false
    # The center is intentionally TopMost. Keep this modal child above it;
    # otherwise the dialog flashes behind the disabled owner and the center
    # looks frozen because ShowDialog is still blocking its UI thread.
    $dialog.TopMost = $true
    $dialog.Add_Shown({
        $dialog.TopMost = $true
        $dialog.BringToFront()
        $dialog.Activate()
        [QuotaCenterNativeWindow]::BringToTop($dialog.Handle)
    }.GetNewClosure())
    $dialog.BackColor = $background
    $dialog.ForeColor = $foreground
    $dialog.Font = New-UiFont 'Microsoft YaHei UI' 16

    $heading = Add-TextLabel '添加自定义额度平台' (New-Object System.Drawing.Point(42, 30)) (New-Object System.Drawing.Size(700, 42)) (New-UiFont 'Microsoft YaHei UI' 28 ([System.Drawing.FontStyle]::Bold)) $foreground $dialog
    $hint = Add-TextLabel '先注册显示卡片，再由同步脚本或你自己的程序更新 JSON。' (New-Object System.Drawing.Point(44, 80)) (New-Object System.Drawing.Size(720, 32)) (New-UiFont 'Microsoft YaHei UI' 16) $muted $dialog

    $nameLabel = Add-TextLabel '平台名称' (New-Object System.Drawing.Point(44, 142)) (New-Object System.Drawing.Size(180, 32)) (New-UiFont 'Microsoft YaHei UI' 17) $subtle $dialog
    $nameBox = New-Object System.Windows.Forms.TextBox
    $nameBox.Location = New-Object System.Drawing.Point(236, 136)
    $nameBox.Size = New-Object System.Drawing.Size(520, 40)
    $nameBox.Font = New-UiFont 'Microsoft YaHei UI' 16
    $nameBox.Text = 'Claude Code'
    $dialog.Controls.Add($nameBox)

    $idLabel = Add-TextLabel '英文标识' (New-Object System.Drawing.Point(44, 195)) (New-Object System.Drawing.Size(180, 32)) (New-UiFont 'Microsoft YaHei UI' 17) $subtle $dialog
    $idBox = New-Object System.Windows.Forms.TextBox
    $idBox.Location = New-Object System.Drawing.Point(236, 189)
    $idBox.Size = New-Object System.Drawing.Size(520, 40)
    $idBox.Font = New-UiFont 'Microsoft YaHei UI' 16
    $idBox.Text = 'claude'
    $dialog.Controls.Add($idBox)

    $descriptionLabel = Add-TextLabel '卡片说明' (New-Object System.Drawing.Point(44, 248)) (New-Object System.Drawing.Size(180, 32)) (New-UiFont 'Microsoft YaHei UI' 17) $subtle $dialog
    $descriptionBox = New-Object System.Windows.Forms.TextBox
    $descriptionBox.Location = New-Object System.Drawing.Point(236, 242)
    $descriptionBox.Size = New-Object System.Drawing.Size(520, 40)
    $descriptionBox.Font = New-UiFont 'Microsoft YaHei UI' 16
    $descriptionBox.Text = '周额度 · 自定义同步'
    $dialog.Controls.Add($descriptionBox)

    $dataLabel = Add-TextLabel '额度 JSON' (New-Object System.Drawing.Point(44, 301)) (New-Object System.Drawing.Size(180, 32)) (New-UiFont 'Microsoft YaHei UI' 17) $subtle $dialog
    $dataBox = New-Object System.Windows.Forms.TextBox
    $dataBox.Location = New-Object System.Drawing.Point(236, 295)
    $dataBox.Size = New-Object System.Drawing.Size(410, 40)
    $dataBox.Font = New-UiFont 'Microsoft YaHei UI' 16
    $dataBox.Text = (Join-Path $customDataRoot 'claude.json')
    $dialog.Controls.Add($dataBox)
    $browseData = New-Object System.Windows.Forms.Button
    $browseData.Text = '选择…'
    $browseData.Location = New-Object System.Drawing.Point(664, 294)
    $browseData.Size = New-Object System.Drawing.Size(92, 42)
    $browseData.Font = New-UiFont 'Microsoft YaHei UI' 15
    $browseData.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $browseData.ForeColor = $foreground
    $browseData.BackColor = $surfaceRaised
    $browseData.Add_Click({
        $save = New-Object System.Windows.Forms.SaveFileDialog
        $save.Filter = 'JSON 文件 (*.json)|*.json|所有文件 (*.*)|*.*'
        $save.FileName = [System.IO.Path]::GetFileName($dataBox.Text)
        if ($save.ShowDialog($dialog) -eq [System.Windows.Forms.DialogResult]::OK) {
            $dataBox.Text = $save.FileName
        }
        $save.Dispose()
    }.GetNewClosure())
    $dialog.Controls.Add($browseData)

    $brandLabel = Add-TextLabel '品牌图标（可选）' (New-Object System.Drawing.Point(44, 354)) (New-Object System.Drawing.Size(180, 32)) (New-UiFont 'Microsoft YaHei UI' 17) $subtle $dialog
    $brandBox = New-Object System.Windows.Forms.TextBox
    $brandBox.Location = New-Object System.Drawing.Point(236, 348)
    $brandBox.Size = New-Object System.Drawing.Size(410, 40)
    $brandBox.Font = New-UiFont 'Microsoft YaHei UI' 16
    $dialog.Controls.Add($brandBox)
    $browseBrand = New-Object System.Windows.Forms.Button
    $browseBrand.Text = '选择…'
    $browseBrand.Location = New-Object System.Drawing.Point(664, 347)
    $browseBrand.Size = New-Object System.Drawing.Size(92, 42)
    $browseBrand.Font = New-UiFont 'Microsoft YaHei UI' 15
    $browseBrand.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $browseBrand.ForeColor = $foreground
    $browseBrand.BackColor = $surfaceRaised
    $browseBrand.Add_Click({
        $open = New-Object System.Windows.Forms.OpenFileDialog
        $open.Filter = 'PNG 图标 (*.png)|*.png|图像文件 (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg|所有文件 (*.*)|*.*'
        if ($open.ShowDialog($dialog) -eq [System.Windows.Forms.DialogResult]::OK) {
            $brandBox.Text = $open.FileName
        }
        $open.Dispose()
    }.GetNewClosure())
    $dialog.Controls.Add($browseBrand)

    $schema = Add-TextLabel "JSON 格式：{ windows: [{ label: '周额度', remainingPercent: 75, resetText: '示例：周六 12:00' }], updatedAt: '2026-01-01T00:00:00Z' }`r`n保存后会自动生成模板；QuotaDock 只读取本地文件，不会代替第三方平台完成登录或抓取。" (New-Object System.Drawing.Point(44, 414)) (New-Object System.Drawing.Size(720, 92)) (New-UiFont 'Microsoft YaHei UI' 14) $muted $dialog

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = '取消'
    $cancel.Location = New-Object System.Drawing.Point(564, 566)
    $cancel.Size = New-Object System.Drawing.Size(126, 48)
    $cancel.Font = New-UiFont 'Microsoft YaHei UI' 16
    $cancel.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cancel.ForeColor = $muted
    $cancel.BackColor = $surfaceRaised
    $cancel.Add_Click({ $dialog.DialogResult = [System.Windows.Forms.DialogResult]::Cancel; $dialog.Close() }.GetNewClosure())
    $dialog.Controls.Add($cancel)

    $create = New-Object System.Windows.Forms.Button
    $create.Text = '创建并显示'
    $create.Location = New-Object System.Drawing.Point(704, 566)
    $create.Size = New-Object System.Drawing.Size(126, 48)
    $create.Font = New-UiFont 'Microsoft YaHei UI' 16
    $create.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $create.ForeColor = $foreground
    $create.BackColor = $accentSoft
    $create.Add_Click({
        $id = $idBox.Text.Trim().ToLowerInvariant()
        $title = $nameBox.Text.Trim()
        $dataPath = [Environment]::ExpandEnvironmentVariables($dataBox.Text.Trim())
        if ([string]::IsNullOrWhiteSpace($title)) {
            [System.Windows.Forms.MessageBox]::Show($dialog, '请填写平台名称。', '无法创建', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        if ($id -notmatch '^[a-z0-9][a-z0-9_-]{1,31}$') {
            [System.Windows.Forms.MessageBox]::Show($dialog, '英文标识只能使用小写字母、数字、下划线或短横线，长度 2–32。', '无法创建', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        if ($providers.Keys -contains $id) {
            [System.Windows.Forms.MessageBox]::Show($dialog, '这个英文标识已经存在，请换一个。', '无法创建', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        if ([string]::IsNullOrWhiteSpace($dataPath)) {
            $dataPath = Join-Path $customDataRoot ($id + '.json')
        }
        elseif ([string]::Equals($dataPath, (Join-Path $customDataRoot 'claude.json'), [System.StringComparison]::OrdinalIgnoreCase)) {
            # The dialog starts with a Claude example; use the new ID for other platforms.
            $dataPath = Join-Path $customDataRoot ($id + '.json')
        }
        if (-not [System.IO.Path]::IsPathRooted($dataPath)) {
            $dataPath = [System.IO.Path]::GetFullPath((Join-Path $root $dataPath))
        }
        if ([System.IO.Path]::GetExtension($dataPath) -ne '.json') {
            $dataPath += '.json'
        }
        try {
            $entries = @(Get-CustomProviderEntries)
            $entries += [pscustomobject]@{
                id          = $id
                title       = $title
                description = $descriptionBox.Text.Trim()
                dataPath    = $dataPath
                brandPath   = [Environment]::ExpandEnvironmentVariables($brandBox.Text.Trim())
            }
            Save-CustomProviderConfig $entries
            Write-CustomProviderTemplate $dataPath $title
            $dialog.Tag = $id
            $dialog.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dialog.Close()
        }
        catch {
            Write-CenterError 'add-provider-submit' $_
            [System.Windows.Forms.MessageBox]::Show($dialog, ('保存失败：' + $_.Exception.Message), '无法创建', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
        }
    }.GetNewClosure())
    $dialog.Controls.Add($create)
    $dialog.AcceptButton = $create
    $dialog.CancelButton = $cancel
    $dialogResult = $dialog.ShowDialog($form)
    $createdId = [string]$dialog.Tag
    $dialog.Dispose()
    if ($dialogResult -eq [System.Windows.Forms.DialogResult]::OK -and -not [string]::IsNullOrWhiteSpace($createdId)) {
        $script:SelectedProviders = @($script:SelectedProviders + $createdId | Select-Object -Unique)
        Save-State
        $script:RestartCenter = $true
        Exit-Center
    }
}

function New-UiFont {
    param(
        [string]$Family,
        [single]$Pixels,
        [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular
    )
    return New-Object System.Drawing.Font(
        $Family,
        $Pixels,
        $Style,
        [System.Drawing.GraphicsUnit]::Pixel
    )
}

function Add-TextLabel {
    param(
        [string]$Text,
        [System.Drawing.Point]$Location,
        [System.Drawing.Size]$Size,
        [System.Drawing.Font]$Font,
        $Color,
        [System.Windows.Forms.Control]$Parent,
        [bool]$AutoSize = $false
    )
    # Keep a missing or string-valued palette entry from aborting the whole
    # dialog during PowerShell parameter binding.  The normal path passes a
    # System.Drawing.Color; the fallback is only defensive.
    if ($null -eq $Color) {
        $Color = [System.Drawing.Color]::White
    }
    elseif ($Color -isnot [System.Drawing.Color]) {
        $Color = [System.Drawing.Color]::FromName([string]$Color)
        if ($Color.IsEmpty) {
            $Color = [System.Drawing.Color]::White
        }
    }
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.Location = $Location
    $label.Size = $Size
    $label.Font = $Font
    $label.ForeColor = $Color
    $label.BackColor = [System.Drawing.Color]::Transparent
    $label.AutoSize = $AutoSize
    $label.UseMnemonic = $false
    $label.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($label)
    return $label
}

function Get-CenterProviderAccent {
    param([string]$Provider)
    if ($script:ProviderAccents.ContainsKey($Provider)) {
        $rgb = $script:ProviderAccents[$Provider]
        return [System.Drawing.Color]::FromArgb(255, $rgb[0], $rgb[1], $rgb[2])
    }
    return [System.Drawing.Color]::FromArgb(255, 112, 191, 255)
}

function New-CenterGlassPath {
    param([float]$X, [float]$Y, [float]$W, [float]$H, [float]$R)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $rad = [Math]::Min($R, [Math]::Min($W / 2.0, $H / 2.0))
    if ($rad -le 0.5) {
        [void]$path.AddRectangle((New-Object System.Drawing.RectangleF($X, $Y, $W, $H)))
        return $path
    }
    $d = $rad * 2.0
    [void]$path.AddArc($X, $Y, $d, $d, 180, 90)
    [void]$path.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    [void]$path.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90)
    [void]$path.AddArc($X, $Y + $H - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function Get-CenterRemainingColor {
    param($Percent)
    if ($null -eq $Percent) { return [System.Drawing.Color]::FromArgb(214, 224, 238) }
    $n = [double]$Percent
    if ($n -le 10) { return [System.Drawing.Color]::FromArgb(251, 113, 133) }
    if ($n -le 30) { return [System.Drawing.Color]::FromArgb(251, 191, 36) }
    return [System.Drawing.Color]::FromArgb(52, 211, 153)
}

function Get-ProviderLiveMetricSummary {
    param($Data, [string]$Provider)
    if ($null -eq $Data) { return $null }
    $wins = @(Get-QuotaField $Data 'windows')
    if ($wins.Count -gt 0) {
        $texts = New-Object System.Collections.ArrayList
        $pcts = New-Object System.Collections.ArrayList
        $kind = 'quota'
        foreach ($w in @($wins | Select-Object -First 4)) {
            $v = Get-QuotaWindowValue $w
            if ($v.Kind -eq 'balance') { $kind = 'balance' }
            if ($v.Text -and $v.Text -ne '--') { [void]$texts.Add($v.Text) }
            if ($null -ne $v.RemainingPercent) { [void]$pcts.Add([double]$v.RemainingPercent) }
        }
        if ($texts.Count -gt 0) {
            $display = if ($texts.Count -gt 2) {
                $texts[0] + ' · ' + $texts[2]
            }
            elseif ($texts.Count -eq 2) {
                $texts[0] + ' · ' + $texts[1]
            }
            else {
                $texts[0]
            }
            $barPct = if ($pcts.Count -gt 0) { ($pcts | Measure-Object -Minimum).Minimum } else { $null }
            return [pscustomobject]@{ Text = $display; Percent = $barPct; Kind = $kind }
        }
    }
    if ($Provider -eq 'codex') {
        $sw = Get-QuotaField $Data 'shortWindow'
        $wk = Get-QuotaField $Data 'weekly'
        $p1 = Get-QuotaNumber (Get-QuotaField $sw 'remainingPercent') 100
        $p2 = Get-QuotaNumber (Get-QuotaField $wk 'remainingPercent') 100
        $parts = @()
        $nums = @()
        if ($null -ne $p1) { $parts += ('{0:0}%' -f $p1); $nums += $p1 }
        if ($null -ne $p2) { $parts += ('{0:0}%' -f $p2); $nums += $p2 }
        if ($parts.Count -gt 0) {
            return [pscustomobject]@{ Text = ($parts -join ' · '); Percent = (($nums | Measure-Object -Minimum).Minimum); Kind = 'quota' }
        }
    }
    if ($Provider -eq 'grok') {
        $rem = Get-QuotaNumber (Get-QuotaField $Data 'remaining') 100
        if ($null -ne $rem) {
            return [pscustomobject]@{ Text = ('{0:0}%' -f $rem); Percent = $rem; Kind = 'quota' }
        }
    }
    return $null
}

function Get-ProviderCardColor {
    param(
        [string]$Provider,
        [bool]$Hover = $false
    )
    if (Test-ProviderActuallyOpen $Provider) {
        if ($Hover) { return [System.Drawing.Color]::FromArgb(26, 40, 62) }
        return [System.Drawing.Color]::FromArgb(20, 32, 52)
    }
    if ($script:PendingProviderActions.ContainsKey($Provider)) {
        if ($Hover) { return [System.Drawing.Color]::FromArgb(34, 38, 56) }
        return [System.Drawing.Color]::FromArgb(28, 32, 48)
    }
    if ($Hover) { return $surfaceHover }
    return $surfaceRaised
}

function Update-ProviderVisual {
    param([string]$Provider)
    if ($script:CardToggles.ContainsKey($Provider)) {
        $card = $script:CardToggles[$Provider]
        $card.BackColor = $background
        $card.Invalidate()
    }
    if ($script:ProviderChecks.ContainsKey($Provider)) {
        $script:ProviderChecks[$Provider].Invalidate()
    }
    if ($script:ProviderStatusLabels.ContainsKey($Provider)) {
        $label = $script:ProviderStatusLabels[$Provider]
        $label.Text = Get-ProviderRuntimeCaption $Provider
        if (Test-ProviderActuallyOpen $Provider) {
            $label.ForeColor = [System.Drawing.Color]::FromArgb(52, 211, 153)
        }
        elseif ($script:PendingProviderActions.ContainsKey($Provider)) {
            $label.ForeColor = [System.Drawing.Color]::FromArgb(251, 191, 36)
        }
        else {
            $label.ForeColor = $subtle
        }
    }
}

function Update-ProviderDataSummary {
    $historyChanged = $false
    $points = @()
    foreach ($id in $script:ProviderDataLabels.Keys) {
        $path = Get-QuotaDockCenterSourcePath $id $root $stateRoot
        $summary = Get-QuotaDockFileSummary $path $id
        $label = $script:ProviderDataLabels[$id]
        $label.Text = $summary.Source + ' · ' + $summary.Status + ' · ' + $summary.SuccessText
        $label.ForeColor = if ($summary.Failed) { [System.Drawing.Color]::FromArgb(251, 113, 133) } elseif ($summary.Stale) { [System.Drawing.Color]::FromArgb(251, 191, 36) } else { $muted }
        $script:DataTip.SetToolTip($label, ($summary.Source + "`r`n" + $summary.Status + "`r`n" + $summary.SuccessText + "`r`n" + $summary.AttemptText + "`r`n数据文件：" + $path + "`r`n失败不会替代上次成功时间；修复来源后自动读取恢复。"))
        $live = $null
        try {
            $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $live = Get-ProviderLiveMetricSummary $data $id
            $current = @(Get-QuotaHistoryPoints $data $id)
            $points += $current
            if (Add-QuotaHistoryPoints $script:QuotaHistory $current) { $historyChanged = $true }
        } catch { }
        $script:ProviderLiveMetrics[$id] = [pscustomobject]@{
            Metric     = $live
            Failed     = [bool]$summary.Failed
            Stale      = [bool]$summary.Stale
            HasSuccess = [bool]$summary.HasSuccess
            Manual     = ($id -eq 'claude')
        }
        if ($script:CardToggles.ContainsKey($id)) {
            $script:CardToggles[$id].Invalidate()
        }
    }
    if ($historyChanged) { Save-QuotaLocalState $script:QuotaHistoryPath $script:QuotaHistory }
    $previous = $script:QuotaNotificationState | ConvertTo-Json -Depth 7 -Compress
    $notifications = @(Get-QuotaBudgetNotifications $points $script:QuotaBudget $script:QuotaNotificationState)
    if (($script:QuotaNotificationState | ConvertTo-Json -Depth 7 -Compress) -ne $previous) { Save-QuotaLocalState $script:QuotaNotificationPath $script:QuotaNotificationState }
    foreach ($notification in $notifications) { Show-QuotaBudgetNotification $notification }
}

function Show-QuotaBudgetNotification {
    param($Notification)
    if ($null -eq $notify -or -not $notify.Visible) { return }
    $metricName = if ($Notification.kind -eq 'balance') { '余额' } else { '剩余额度' }
    $title = $providers[$Notification.provider].Title + ' · 预算提醒'
    $body = $Notification.label + ' · ' + $metricName + ' ' + ('{0:0.##}' -f $Notification.value) + $Notification.unit + '，已达到你设置的提醒阈值。'
    $notify.ShowBalloonTip(6000, $title, $body, [System.Windows.Forms.ToolTipIcon]::Info)
    Set-Status $title + '：' + $metricName + '已达到阈值'
}

function Open-QuotaInsights {
    param([string]$Provider)
    $insightsContext = [pscustomobject]@{ History=$script:QuotaHistory; Budget=$script:QuotaBudget; NotificationState=$script:QuotaNotificationState; BudgetPath=$script:QuotaBudgetPath; NotificationPath=$script:QuotaNotificationPath }
    $providerAccent = Get-CenterProviderAccent $Provider
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = $providers[$Provider].Title + ' · 本地趋势与预算提醒'
    $dialog.ClientSize = New-Object System.Drawing.Size(740, 566)
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $dialog.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.MaximizeBox = $false
    $dialog.BackColor = [System.Drawing.Color]::FromArgb(13, 18, 30)
    $dialog.ForeColor = $foreground
    $dialog.Add_Shown({ Set-RoundedRegion $dialog 22 })
    $dialog.Add_Paint({
        param($sender, $eventArgs)
        $g = $eventArgs.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = [float]$sender.Width; $h = [float]$sender.Height
        $rect = New-Object System.Drawing.RectangleF(0, 0, $w, $h)
        $bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $rect,
            [System.Drawing.Color]::FromArgb(255, 19, 27, 43),
            [System.Drawing.Color]::FromArgb(255, 10, 14, 24),
            [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
        )
        $g.FillRectangle($bg, $rect)
        $bg.Dispose()
        $rim = New-CenterGlassPath 0.5 0.5 ($w - 1.5) ($h - 1.5) 21.0
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(62, 255, 255, 255), 1.0)
        $g.DrawPath($pen, $rim)
        $pen.Dispose(); $rim.Dispose()
    })
    $dialog.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            [QuotaCenterNativeWindow]::BeginDrag($dialog.Handle)
        }
    })
    $dlgClose = New-Object System.Windows.Forms.Button
    $dlgClose.Text = '×'
    $dlgClose.Location = New-Object System.Drawing.Point(674, 20)
    $dlgClose.Size = New-Object System.Drawing.Size(36, 36)
    $dlgClose.Font = New-UiFont 'Segoe UI' 22
    $dlgClose.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $dlgClose.FlatAppearance.BorderSize = 0
    $dlgClose.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(38, 48, 70)
    $dlgClose.BackColor = [System.Drawing.Color]::FromArgb(24, 32, 48)
    $dlgClose.ForeColor = $muted
    $dlgClose.Add_Click({ $dialog.Close() })
    $dialog.Controls.Add($dlgClose)
    Set-RoundedRegion $dlgClose 10
    $null = Add-TextLabel ($providers[$Provider].Title + ' · 本地趋势') (New-Object System.Drawing.Point(32, 22)) (New-Object System.Drawing.Size(616, 38)) (New-UiFont 'Microsoft YaHei UI' 24 ([System.Drawing.FontStyle]::Bold)) $foreground $dialog
    $dlgClose.BringToFront()
    $null = Add-TextLabel '只记录本机成功快照；不联网、不估算金额。额度回升或周期重置后重新观察。' (New-Object System.Drawing.Point(32, 64)) (New-Object System.Drawing.Size(676, 30)) (New-UiFont 'Microsoft YaHei UI' 13) $muted $dialog
    $combo = New-Object System.Windows.Forms.ComboBox
    $combo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $combo.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $combo.BackColor = [System.Drawing.Color]::FromArgb(22, 30, 46)
    $combo.ForeColor = $foreground
    $combo.Location = New-Object System.Drawing.Point(32, 106)
    $combo.Size = New-Object System.Drawing.Size(676, 34)
    $combo.Font = New-UiFont 'Microsoft YaHei UI' 14
    $dialog.Controls.Add($combo)
    $metrics = @($script:QuotaHistory.samples | Where-Object { $_.provider -eq $Provider } | Group-Object metricId | ForEach-Object { $_.Group[-1] })
    foreach ($metric in $metrics) { [void]$combo.Items.Add($metric.label + ' · ' + $(if ($metric.kind -eq 'balance') { '余额 ' + $metric.unit } else { '剩余 / 已用百分比' })) }
    $chart = New-Object System.Windows.Forms.Panel
    $chart.Location = New-Object System.Drawing.Point(32, 154)
    $chart.Size = New-Object System.Drawing.Size(676, 160)
    $chart.BackColor = [System.Drawing.Color]::FromArgb(13, 18, 30)
    $chart.AccessibleName = '本地成功快照趋势图'
    $dialog.Controls.Add($chart)
    $latest = Add-TextLabel '' (New-Object System.Drawing.Point(32, 328)) (New-Object System.Drawing.Size(676, 38)) (New-UiFont 'Microsoft YaHei UI' 20 ([System.Drawing.FontStyle]::Bold)) $foreground $dialog
    $description = Add-TextLabel '' (New-Object System.Drawing.Point(32, 368)) (New-Object System.Drawing.Size(676, 30)) (New-UiFont 'Microsoft YaHei UI' 13) $muted $dialog
    $enabled = New-Object System.Windows.Forms.CheckBox
    $enabled.Text = '启用此窗口预算提醒'
    $enabled.Location = New-Object System.Drawing.Point(32, 424)
    $enabled.Size = New-Object System.Drawing.Size(218, 32)
    $enabled.Font = New-UiFont 'Microsoft YaHei UI' 14
    $enabled.ForeColor = $foreground
    $enabled.BackColor = [System.Drawing.Color]::Transparent
    $dialog.Controls.Add($enabled)
    $thresholdLabel = Add-TextLabel '剩余 ≤' (New-Object System.Drawing.Point(258, 428)) (New-Object System.Drawing.Size(86, 26)) (New-UiFont 'Microsoft YaHei UI' 13) $muted $dialog
    $threshold = New-Object System.Windows.Forms.NumericUpDown
    $threshold.Location = New-Object System.Drawing.Point(346, 422)
    $threshold.Size = New-Object System.Drawing.Size(128, 34)
    $threshold.Font = New-UiFont 'Segoe UI Semibold' 15
    $threshold.BackColor = [System.Drawing.Color]::FromArgb(22, 30, 46)
    $threshold.ForeColor = $foreground
    $threshold.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $threshold.DecimalPlaces = 2
    $threshold.Minimum = 0
    $threshold.Maximum = 100
    $threshold.Value = 20
    $dialog.Controls.Add($threshold)
    $save = New-Object System.Windows.Forms.Button
    $save.Text = '保存提醒设置'
    $save.Location = New-Object System.Drawing.Point(512, 416)
    $save.Size = New-Object System.Drawing.Size(196, 44)
    $save.Font = New-UiFont 'Microsoft YaHei UI' 15 ([System.Drawing.FontStyle]::Bold)
    $save.BackColor = [System.Drawing.Color]::FromArgb(30, 64, 112)
    $save.ForeColor = $foreground
    $save.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $save.FlatAppearance.BorderSize = 1
    $save.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(96, 165, 250)
    $save.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(42, 82, 138)
    $save.UseCompatibleTextRendering = $false
    $dialog.Controls.Add($save)
    $notice = Add-TextLabel '提醒默认关闭，仅管理中心运行时检查。失败或过期数据不提醒；系统专注模式可能隐藏托盘通知。' (New-Object System.Drawing.Point(32, 484)) (New-Object System.Drawing.Size(676, 62)) (New-UiFont 'Microsoft YaHei UI' 12) $muted $dialog
    $chart.Add_Paint({
        param($sender, $eventArgs)
        $g = $eventArgs.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $w = [float]$sender.Width
        $h = [float]$sender.Height
        $bgPath = New-CenterGlassPath 0.5 0.5 ($w - 1.5) ($h - 1.5) 14.0
        $bgRect = New-Object System.Drawing.RectangleF(0, 0, $w, $h)
        $bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $bgRect,
            [System.Drawing.Color]::FromArgb(255, 22, 30, 46),
            [System.Drawing.Color]::FromArgb(255, 14, 20, 32),
            [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
        )
        $borderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(46, 255, 255, 255), 1.0)
        $g.FillPath($bgBrush, $bgPath)
        $g.DrawPath($borderPen, $bgPath)
        $bgBrush.Dispose()
        $borderPen.Dispose()
        $bgPath.Dispose()

        $trend = $sender.Tag
        $axisFont = New-UiFont 'Segoe UI' 11
        $axisBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(148, 163, 184))
        $gridPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(26, 255, 255, 255), 1.0)
        $gridPen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
        try {
            $padL = 48.0; $padR = 22.0; $padT = 20.0; $padB = 22.0
            $plotW = $w - $padL - $padR
            $plotH = $h - $padT - $padB
            if ($null -eq $trend -or $trend.Points.Count -lt 2) {
                $fmt = New-Object System.Drawing.StringFormat
                $fmt.Alignment = [System.Drawing.StringAlignment]::Center
                $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
                $g.DrawString('完成两次以上成功同步后将显示本地趋势曲线', $axisFont, $axisBrush, (New-Object System.Drawing.RectangleF(0, 0, $w, $h)), $fmt)
                $fmt.Dispose()
                return
            }
            $points = @($trend.Points)
            $values = @($points | ForEach-Object { [double]$_.value })
            $min = ($values | Measure-Object -Minimum).Minimum
            $max = ($values | Measure-Object -Maximum).Maximum
            if ($max -eq $min) { $max = $min + 1 }

            foreach ($frac in @(0.0, 0.5, 1.0)) {
                $gy = $padT + $plotH * (1.0 - $frac)
                $g.DrawLine($gridPen, $padL, $gy, ($w - $padR), $gy)
                $vLabel = '{0:0.#}' -f ($min + ($max - $min) * $frac)
                $g.DrawString($vLabel, $axisFont, $axisBrush, 10.0, ($gy - 8.0))
            }

            $pts = New-Object System.Collections.Generic.List[System.Drawing.PointF]
            for ($i = 0; $i -lt $points.Count; $i++) {
                $px = [single]($padL + $i * $plotW / ($points.Count - 1))
                $py = [single]($padT + $plotH - (($values[$i] - $min) * $plotH / ($max - $min)))
                [void]$pts.Add((New-Object System.Drawing.PointF($px, $py)))
            }

            # Area gradient fill beneath curve
            $areaPath = New-Object System.Drawing.Drawing2D.GraphicsPath
            [void]$areaPath.AddLines($pts.ToArray())
            [void]$areaPath.AddLine($pts[$pts.Count - 1].X, [single]($padT + $plotH), $pts[0].X, [single]($padT + $plotH))
            $areaPath.CloseFigure()
            $areaRect = New-Object System.Drawing.RectangleF($padL, $padT, $plotW, $plotH)
            $areaBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
                $areaRect,
                [System.Drawing.Color]::FromArgb(88, $providerAccent.R, $providerAccent.G, $providerAccent.B),
                [System.Drawing.Color]::FromArgb(0, $providerAccent.R, $providerAccent.G, $providerAccent.B),
                [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
            )
            $g.FillPath($areaBrush, $areaPath)
            $areaBrush.Dispose()
            $areaPath.Dispose()

            $linePen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(245, $providerAccent.R, $providerAccent.G, $providerAccent.B), 2.5)
            $g.DrawLines($linePen, $pts.ToArray())
            $linePen.Dispose()

            $dotGlow = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(75, $providerAccent.R, $providerAccent.G, $providerAccent.B))
            $dotCore = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(248, 250, 252))
            foreach ($pt in $pts) {
                $g.FillEllipse($dotGlow, ($pt.X - 6), ($pt.Y - 6), 12, 12)
                $g.FillEllipse($dotCore, ($pt.X - 3), ($pt.Y - 3), 6, 6)
            }
            $dotGlow.Dispose()
            $dotCore.Dispose()
        }
        finally {
            $axisFont.Dispose()
            $axisBrush.Dispose()
            $gridPen.Dispose()
        }
    }.GetNewClosure())
    $selection = {
        if ($combo.SelectedIndex -lt 0) { return }
        $metric = $metrics[$combo.SelectedIndex]
        $trend = Get-QuotaMetricTrend $insightsContext.History $metric.metricId
        $chart.Tag = $trend; $chart.Invalidate()
        $value = [double]$trend.Latest.value
        $latest.Text = if ($metric.kind -eq 'balance') { '余额 ' + ('{0:0.##}' -f $value) + $metric.unit } else { '剩余 ' + ('{0:0.##}' -f $value) + '% · 已用 ' + ('{0:0.##}' -f (100-$value)) + '%' }
        $description.Text = $trend.Description + ' · 最新快照 ' + (Convert-QuotaTimestamp $trend.Latest.at).ToLocalTime().ToString('M/d HH:mm:ss')
        $threshold.Maximum = if ($metric.kind -eq 'balance') { 1000000000 } else { 100 }
        $thresholdLabel.Text = if ($metric.kind -eq 'balance') { '余额 ≤' } else { '剩余 % ≤' }
        $rule = @($insightsContext.Budget.rules | Where-Object { $_.metricId -eq $metric.metricId } | Select-Object -First 1)
        $enabled.Checked = $rule.Count -and [bool]$rule[0].enabled
        $threshold.Value = if ($rule.Count) { [Math]::Min($threshold.Maximum, [Math]::Max(0, [decimal]$rule[0].threshold)) } else { $(if ($metric.kind -eq 'balance') { 0 } else { 20 }) }
    }.GetNewClosure()
    $combo.Add_SelectedIndexChanged($selection)
    $save.Add_Click({
        if ($combo.SelectedIndex -lt 0) { return }
        try {
            $metric = $metrics[$combo.SelectedIndex]
            $rule = [pscustomobject]@{ metricId=$metric.metricId; enabled=[bool]$enabled.Checked; threshold=[double]$threshold.Value }
            $insightsContext.Budget.rules = @($insightsContext.Budget.rules | Where-Object { $_.metricId -ne $metric.metricId }) + $rule
            Save-QuotaLocalState $insightsContext.BudgetPath $insightsContext.Budget
            $insightsContext.NotificationState.states = @($insightsContext.NotificationState.states | Where-Object { $_.metricId -ne $metric.metricId })
            Save-QuotaLocalState $insightsContext.NotificationPath $insightsContext.NotificationState
            $notice.Text = if ($enabled.Checked) { '已启用；下次本地刷新检查阈值。仅管理中心运行时通过托盘与底部状态提示。' } else { '已关闭此窗口提醒；本地历史仍会记录。' }
        } catch { $notice.Text = '保存失败：' + $_.Exception.Message }
    }.GetNewClosure())
    if ($metrics.Count) { $combo.SelectedIndex = 0 }
    else { $latest.Text = '暂无可用的成功快照'; $description.Text = if ($script:QuotaHistory.readError) { $script:QuotaHistory.readError } else { '先完成一次成功同步，再打开趋势。' }; $save.Enabled=$false; $enabled.Enabled=$false; $threshold.Enabled=$false }
    try { [void]$dialog.ShowDialog($form) } finally { $dialog.Dispose() }
}

function Toggle-Provider {
    param([string]$Provider)
    if (-not $script:ProviderChecks.ContainsKey($Provider)) {
        return
    }
    $toggle = $script:ProviderChecks[$Provider]
    Set-ProviderEnabled $Provider (-not [bool]$toggle.Checked)
}

function Set-ProviderEnabled {
    param(
        [string]$Provider,
        [bool]$Enabled
    )
    if (-not $script:ProviderChecks.ContainsKey($Provider)) {
        return
    }
    $toggle = $script:ProviderChecks[$Provider]
    $toggle.Checked = $Enabled
    if ($script:ProviderToggles.ContainsKey($Provider)) {
        $visualToggle = $script:ProviderToggles[$Provider]
        $visualToggle.Checked = $Enabled
        $visualToggle.Invalidate()
    }
    Apply-ProviderSelection $Provider $Enabled
    Update-ProviderVisual $Provider
}

function Remove-ProviderCard {
    param([string]$Provider)
    if (-not (Test-ProviderRegistered $Provider)) {
        return
    }
    $isBuiltIn = $builtInProviderIds -contains $Provider
    $title = ([string]$providers[$Provider].Title).Trim()
    $message = if ($isBuiltIn) {
        '确定要从当前 QuotaDock 显示列表移除“' + $title + '”额度框吗？' + [Environment]::NewLine + [Environment]::NewLine + '平台配置会保留，之后仍可从 QuotaDock 重新打开。'
    }
    else {
        '确定要从 QuotaDock 删除“' + $title + '”额度框吗？' + [Environment]::NewLine + [Environment]::NewLine + '只会移除平台卡片和显示配置，保留本地 JSON 数据文件。'
    }
    $choice = [System.Windows.Forms.MessageBox]::Show(
        $form,
        $message,
        $(if ($isBuiltIn) { '确认移除额度框' } else { '确认删除额度框' }),
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning,
        [System.Windows.Forms.MessageBoxDefaultButton]::Button2
    )
    if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) {
        return
    }
    try {
        if ($isBuiltIn) {
            $script:PendingProviderActions[$Provider] = 'closing'
            Write-HostRequest 'close' $Provider
            $script:SelectedProviders = @($script:SelectedProviders | Where-Object { $_ -ne $Provider })
            Save-State
            Set-Status (($title) + ' 已从当前显示列表移除')
            Update-ProviderVisual $Provider
            Sync-TrayItems
            return
        }

        Write-HostRequest 'remove' $Provider
        $remaining = @(Get-CustomProviderEntries | Where-Object { ([string]$_.id).Trim().ToLowerInvariant() -ne $Provider })
        Save-CustomProviderConfig $remaining
        $script:SelectedProviders = @($script:SelectedProviders | Where-Object { $_ -ne $Provider })
        Save-State
        Set-Status (($title) + ' 已删除，正在刷新 QuotaDock')
        $script:RestartCenter = $true
        Exit-Center
    }
    catch {
        Write-CenterError 'remove-provider' $_
        $failurePrefix = if ($isBuiltIn) { '移除失败：' } else { '删除失败：' }
        [System.Windows.Forms.MessageBox]::Show(
            $form,
            ($failurePrefix + $_.Exception.Message),
            $(if ($isBuiltIn) { '无法移除' } else { '无法删除' }),
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

function New-ProviderContextMenu {
    param([string]$Provider)
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.Renderer = New-Object QuotaDockMenuRenderer
    $menu.ShowImageMargin = $false
    $menu.ShowCheckMargin = $false
    $menuSurface = [System.Drawing.Color]::FromArgb(27, 33, 43)
    $menuText = [System.Drawing.Color]::FromArgb(239, 243, 249)
    $menuMuted = [System.Drawing.Color]::FromArgb(166, 180, 198)
    $menu.BackColor = $menuSurface
    $menu.ForeColor = $menuText
    $menu.AutoSize = $true
    $menu.Padding = New-Object System.Windows.Forms.Padding(20, 18, 20, 18)
    $menu.MinimumSize = New-Object System.Drawing.Size(420, 0)
    $menu.Font = New-UiFont 'Microsoft YaHei UI' 18

    $titleItem = New-Object System.Windows.Forms.ToolStripMenuItem($providers[$Provider].Title)
    $titleItem.Enabled = $false
    $titleItem.BackColor = $menuSurface
    $titleItem.ForeColor = $menuMuted
    $titleItem.Font = New-UiFont 'Microsoft YaHei UI' 18 ([System.Drawing.FontStyle]::Bold)
    [void]$menu.Items.Add($titleItem)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $toggleItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $toggleItem.Text = if (Test-ProviderActuallyOpen $Provider) { '关闭额度浮窗' } else { '打开额度浮窗' }
    $toggleItem.Add_Click({
        Set-ProviderEnabled $Provider (-not (Test-ProviderActuallyOpen $Provider))
    }.GetNewClosure())
    [void]$menu.Items.Add($toggleItem)

    $removeText = if ($builtInProviderIds -contains $Provider) { '移除当前额度框' } else { '删除此额度框' }
    $removeItem = New-Object System.Windows.Forms.ToolStripMenuItem($removeText)
    $removeItem.Add_Click({ Remove-ProviderCard $Provider }.GetNewClosure())
    [void]$menu.Items.Add($removeItem)
    foreach ($item in @($menu.Items)) {
        if ($item -is [System.Windows.Forms.ToolStripMenuItem]) {
            $item.Font = $menu.Font
            $item.BackColor = $menuSurface
            if ($item -ne $titleItem) {
                $item.ForeColor = $menuText
            }
            $item.Padding = New-Object System.Windows.Forms.Padding(18, 14, 18, 14)
        }
    }
    $menu.Add_Opened({
        Set-ToolStripRoundedRegion $menu 14
    }.GetNewClosure())
    # Do not dispose this transient menu from Closed. ContextMenuStrip can
    # raise Closed while Show is still completing, which disposes the object
    # before WinForms finishes the Show call and breaks every right-click.
    return ,$menu
}

function Show-ProviderMenu {
    param(
        [string]$Provider,
        [System.Windows.Forms.Control]$Source
    )
    if (-not (Test-ProviderRegistered $Provider) -or $null -eq $Source) {
        return
    }
    if ($Source.IsDisposed) {
        return
    }
    try {
        $menu = New-ProviderContextMenu $Provider
        $menu.Show([System.Windows.Forms.Cursor]::Position)
    }
    catch {
        Write-CenterError 'provider-context-menu' $_
        Set-Status (($providers[$Provider].Title) + ' 菜单打开失败：' + $_.Exception.Message)
    }
}

function Add-ProviderContextHandler {
    param(
        [System.Windows.Forms.Control]$Control,
        [string]$Provider
    )
    if ($null -eq $Control) {
        return
    }
    $Control.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
            Show-ProviderMenu $Provider $sender
        }
    }.GetNewClosure())
}

function New-ProviderToggle {
    param(
        [string]$Provider,
        [System.Windows.Forms.Control]$Parent,
        [System.Drawing.Point]$Location,
        [bool]$Checked
    )
    $toggle = New-Object System.Windows.Forms.Panel
    $toggle.Tag = $Provider
    $toggle.Location = $Location
    $toggle.Size = New-Object System.Drawing.Size(68, 36)
    # Keep the pointer stable across the glass panel. The Windows hand cursor
    # is visibly smaller on this high-DPI desktop and causes an abrupt jump.
    $toggle.Cursor = [System.Windows.Forms.Cursors]::Arrow
    Add-Member -InputObject $toggle -MemberType NoteProperty -Name Checked -Value $Checked -Force
    $toggle.BackColor = [System.Drawing.Color]::Transparent
    $toggle.Add_Paint({
        param($sender, $eventArgs)
        $graphics = $eventArgs.Graphics
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $trackPath = New-CenterGlassPath 0.5 0.5 ($sender.Width - 1.5) ($sender.Height - 1.5) 17.5
        try {
            if ($sender.Checked) {
                $rect = New-Object System.Drawing.RectangleF(0, 0, $sender.Width, $sender.Height)
                $trackBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
                    $rect,
                    [System.Drawing.Color]::FromArgb(255, 56, 189, 248),
                    [System.Drawing.Color]::FromArgb(255, 99, 102, 241),
                    [System.Drawing.Drawing2D.LinearGradientMode]::Horizontal
                )
                $trackPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(90, 255, 255, 255), 1.0)
            }
            else {
                $trackBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 34, 43, 62))
                $trackPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(52, 255, 255, 255), 1.0)
            }
            try {
                $graphics.FillPath($trackBrush, $trackPath)
                $graphics.DrawPath($trackPen, $trackPath)
            }
            finally {
                $trackBrush.Dispose()
                $trackPen.Dispose()
            }
        }
        finally { $trackPath.Dispose() }
        $knobSize = 26
        $knobX = if ($sender.Checked) { $sender.Width - $knobSize - 5 } else { 5 }
        $shadowBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60, 0, 0, 0))
        $knobBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(248, 250, 252))
        try {
            $graphics.FillEllipse($shadowBrush, ($knobX), 6, $knobSize, $knobSize)
            $graphics.FillEllipse($knobBrush, $knobX, 5, $knobSize, $knobSize)
        }
        finally {
            $shadowBrush.Dispose()
            $knobBrush.Dispose()
        }
    })
    $toggle.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            Toggle-Provider ([string]$sender.Tag)
        }
    })
    $Parent.Controls.Add($toggle)
    return $toggle
}

$selected = Load-State
$script:SelectedProviders = @($selected)

# Start the fusion host early so it initializes in parallel with the center
# form. Provider launchers fan out from the open timer, which fires after the
# form is built; the host polls the request file every 250ms and picks up the
# 'add' requests without blocking center startup.
if ($script:SelectedProviders.Count -gt 0) {
    try {
        Ensure-HostProcess
        Open-SelectedProviders
    }
    catch {
        Write-CenterError 'early-host-start' $_
    }
}
else {
    $script:StartupProvidersLaunched = $true
}

$background = [System.Drawing.Color]::FromArgb(11, 16, 27)
$surface = [System.Drawing.Color]::FromArgb(18, 25, 40)
$surfaceRaised = [System.Drawing.Color]::FromArgb(21, 29, 46)
$surfaceHover = [System.Drawing.Color]::FromArgb(28, 39, 60)
$foreground = [System.Drawing.Color]::FromArgb(248, 250, 252)
$muted = [System.Drawing.Color]::FromArgb(148, 163, 184)
$subtle = [System.Drawing.Color]::FromArgb(100, 116, 139)
$accent = [System.Drawing.Color]::FromArgb(125, 211, 252)
$accentSoft = [System.Drawing.Color]::FromArgb(28, 60, 104)
$border = [System.Drawing.Color]::FromArgb(46, 58, 82)
$success = [System.Drawing.Color]::FromArgb(52, 211, 153)

# Keep native DPI rendering, but give the typography and provider cards a
# clearly readable desktop scale instead of treating the panel like a chip.
# Compact card metrics + AutoScroll keep 6+ built-ins usable on ~1080p work areas.
$uiWidth = 860
$uiMargin = 40
$cardWidth = $uiWidth - ($uiMargin * 2) - 14
$cardHeight = 136
$cardGap = 11
$bottomButtonWidth = 184
$headerHeight = 140
$footerHeight = 76
$listTopPadding = 12
$futureHeight = 52
$contentListHeight = $listTopPadding + ($providers.Count * ($cardHeight + $cardGap)) + $futureHeight + 16
$workArea = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$maxFormHeight = [Math]::Max(560, $workArea.Height - 48)
$desiredHeight = $headerHeight + $contentListHeight + $footerHeight
$uiHeight = [Math]::Min($desiredHeight, $maxFormHeight)
$needsScroll = $desiredHeight -gt $maxFormHeight

$form = New-Object System.Windows.Forms.Form
$form.Text = 'QuotaDock'
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
# This window uses an explicit pixel layout. DPI awareness keeps the pixels
# native; automatic WinForms scaling would scale the hand-positioned controls
# a second time and can clip labels.
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
$form.ClientSize = New-Object System.Drawing.Size($uiWidth, $uiHeight)
$form.MinimumSize = New-Object System.Drawing.Size($uiWidth, [Math]::Min(560, $uiHeight))
$form.MaximumSize = New-Object System.Drawing.Size($uiWidth, $maxFormHeight)
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.Location = New-Object System.Drawing.Point(
    ($workArea.Left + 24),
    ($workArea.Bottom - $form.Height - 24)
)
$form.MaximizeBox = $false
$form.MinimizeBox = $true
$form.ShowInTaskbar = $false
$form.TopMost = $true
$form.BackColor = $background
$form.ForeColor = $foreground
$form.Font = New-UiFont 'Microsoft YaHei UI' 13
$form.Cursor = [System.Windows.Forms.Cursors]::Arrow
$form.Padding = New-Object System.Windows.Forms.Padding(1)
$form.Add_Shown({ Set-RoundedRegion $form 30 })
$form.Add_Resize({
    if ($form.IsHandleCreated) {
        Set-RoundedRegion $form 30
    }
})

$chrome = New-Object System.Windows.Forms.Panel
$chrome.Dock = [System.Windows.Forms.DockStyle]::Fill
$chrome.BackColor = $background
$chrome.Add_Paint({
    param($sender, $eventArgs)
    $g = $eventArgs.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $w = [float]$sender.Width
    $h = [float]$sender.Height
    $rect = New-Object System.Drawing.RectangleF(0, 0, $w, $h)
    $bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        $rect,
        [System.Drawing.Color]::FromArgb(255, 16, 22, 36),
        [System.Drawing.Color]::FromArgb(255, 9, 13, 22),
        [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
    )
    $g.FillRectangle($bgBrush, $rect)
    $bgBrush.Dispose()

    # Soft Obsidian Glass top-left ambient aura
    $glowPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    [void]$glowPath.AddEllipse(-80, -100, 420, 260)
    $glowBrush = New-Object System.Drawing.Drawing2D.PathGradientBrush($glowPath)
    $glowBrush.CenterColor = [System.Drawing.Color]::FromArgb(34, 96, 165, 250)
    $glowBrush.SurroundColors = @([System.Drawing.Color]::FromArgb(0, 96, 165, 250))
    $g.FillPath($glowBrush, $glowPath)
    $glowBrush.Dispose()
    $glowPath.Dispose()

    # Outer crisp glass rim
    $rimPath = New-CenterGlassPath 0.5 0.5 ($w - 1.5) ($h - 1.5) 29.0
    $rimPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(52, 255, 255, 255), 1.0)
    $g.DrawPath($rimPen, $rimPath)
    $rimPen.Dispose()
    $rimPath.Dispose()
})
$form.Controls.Add($chrome)
$chrome.Add_MouseDown({
    param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        [QuotaCenterNativeWindow]::BeginDrag($form.Handle)
    }
})

$title = New-Object System.Windows.Forms.Label
$title.Text = 'QuotaDock'
$title.Location = New-Object System.Drawing.Point(112, 24)
$title.AutoSize = $true
$title.Font = New-UiFont 'Microsoft YaHei UI' 38 ([System.Drawing.FontStyle]::Bold)
$title.ForeColor = $foreground
$title.BackColor = [System.Drawing.Color]::Transparent
$chrome.Controls.Add($title)
Add-DragHandler $title

$appLogoPath = Join-Path $root 'assets\app\QuotaDock-v2.png'
if (Test-Path -LiteralPath $appLogoPath) {
    $appLogo = New-Object System.Windows.Forms.PictureBox
    $appLogo.Location = New-Object System.Drawing.Point(42, 22)
    $appLogo.Size = New-Object System.Drawing.Size(54, 54)
    $appLogo.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $appLogo.BackColor = [System.Drawing.Color]::Transparent
    $appLogo.Image = [System.Drawing.Image]::FromFile($appLogoPath)
    $chrome.Controls.Add($appLogo)
    Add-DragHandler $appLogo
}

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = '选择平台，桌面浮窗会按你的选择显示，卡片实时预览当前余量。'
$subtitle.Location = New-Object System.Drawing.Point(44, 90)
$subtitle.Size = New-Object System.Drawing.Size(680, 32)
$subtitle.Font = New-UiFont 'Microsoft YaHei UI' 17
$subtitle.ForeColor = $muted
$subtitle.BackColor = [System.Drawing.Color]::Transparent
$subtitle.UseCompatibleTextRendering = $false
$chrome.Controls.Add($subtitle)
Add-DragHandler $subtitle

$closeButton = New-Object System.Windows.Forms.Button
$closeButton.Text = '×'
$closeButton.Location = New-Object System.Drawing.Point(($uiWidth - 82), 28)
$closeButton.Size = New-Object System.Drawing.Size(42, 42)
$closeButton.Font = New-UiFont 'Segoe UI' 24
$closeButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$closeButton.FlatAppearance.BorderSize = 0
$closeButton.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(38, 48, 70)
$closeButton.BackColor = [System.Drawing.Color]::FromArgb(24, 32, 48)
$closeButton.ForeColor = $muted
$closeButton.UseCompatibleTextRendering = $false
$closeButton.Cursor = [System.Windows.Forms.Cursors]::Arrow
$closeButton.Add_Click({ Hide-Center })
$chrome.Controls.Add($closeButton)
Set-RoundedRegion $closeButton 12

$updateButton = New-Object System.Windows.Forms.Button
$updateButton.Text = '↑  检查更新'
$updateButton.Location = New-Object System.Drawing.Point(($uiWidth - 246), 28)
$updateButton.Size = New-Object System.Drawing.Size(150, 42)
$updateButton.Font = New-UiFont 'Microsoft YaHei UI' 14 ([System.Drawing.FontStyle]::Bold)
$updateButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$updateButton.FlatAppearance.BorderSize = 0
$updateButton.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(34, 48, 74)
$updateButton.BackColor = [System.Drawing.Color]::FromArgb(22, 31, 48)
$updateButton.ForeColor = $foreground
$updateButton.UseCompatibleTextRendering = $false
$updateButton.Cursor = [System.Windows.Forms.Cursors]::Arrow
$updateButton.Add_Paint({
    param($sender, $eventArgs)
    $g = $eventArgs.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $p = New-CenterGlassPath 0.5 0.5 ($sender.Width - 1.5) ($sender.Height - 1.5) 12.0
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(52, 255, 255, 255), 1.0)
    $g.DrawPath($pen, $p)
    $pen.Dispose()
    $p.Dispose()
})
$updateButton.Add_Click({ Invoke-QuotaDockUpdateCheck })
$chrome.Controls.Add($updateButton)
Set-RoundedRegion $updateButton 12
$updateTip = New-Object System.Windows.Forms.ToolTip
$updateTip.SetToolTip($updateButton, '检查 QuotaDock 更新')

$divider = New-Object System.Windows.Forms.Panel
$divider.Location = New-Object System.Drawing.Point($uiMargin, 134)
$divider.Size = New-Object System.Drawing.Size($cardWidth, 1)
$divider.BackColor = [System.Drawing.Color]::FromArgb(32, 42, 62)
$chrome.Controls.Add($divider)

$scrollHost = New-Object System.Windows.Forms.Panel
$scrollHost.Location = New-Object System.Drawing.Point(0, $headerHeight)
$scrollHost.Size = New-Object System.Drawing.Size($uiWidth, ($uiHeight - $headerHeight - $footerHeight))
$scrollHost.BackColor = $background
$scrollHost.AutoScroll = $true
$scrollHost.HorizontalScroll.Maximum = 0
$scrollHost.HorizontalScroll.Enabled = $false
$scrollHost.HorizontalScroll.Visible = $false
$scrollHost.Add_HandleCreated({ [QuotaCenterNativeWindow]::EnableDarkScrollBar($scrollHost.Handle) })
$chrome.Controls.Add($scrollHost)

$providerList = New-Object System.Windows.Forms.Panel
$providerList.Location = New-Object System.Drawing.Point(0, 0)
$providerList.Size = New-Object System.Drawing.Size(($uiWidth - 26), $contentListHeight)
$providerList.BackColor = $background
$scrollHost.Controls.Add($providerList)

$index = 0
$script:DataTip = New-Object System.Windows.Forms.ToolTip
$script:DataTip.AutoPopDelay = 15000
foreach ($provider in $providers.Keys) {
    $profile = $providers[$provider]
    $y = $listTopPadding + ($index * ($cardHeight + $cardGap))

    $card = New-Object System.Windows.Forms.Panel
    $card.Tag = $provider
    $card.Location = New-Object System.Drawing.Point($uiMargin, $y)
    $card.Size = New-Object System.Drawing.Size($cardWidth, $cardHeight)
    $card.BackColor = $background
    $card.Cursor = [System.Windows.Forms.Cursors]::Arrow
    $providerList.Controls.Add($card)

    $brandName = switch ($provider) {
        'codex' { 'chatgpt-mark' }
        'opencode' { 'opencode-mark' }
        'grok' { 'grok-mark' }
        'grokbot' { 'grokbot-mark' }
        'muse' { 'muse-mark' }
        'claude' { 'claude-mark' }
        'antigravity' { 'antigravity-mark' }
        default { $profile.BrandPath }
    }
    $brand = Load-BrandImage $brandName
    $script:ProviderBrandImages[$provider] = $brand
    $script:ProviderHoverState[$provider] = $false

    $card.Add_Paint({
        param($sender, $eventArgs)
        $id = [string]$sender.Tag
        $g = $eventArgs.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $w = [float]$sender.Width
        $h = [float]$sender.Height
        $isOpen = Test-ProviderActuallyOpen $id
        $isHover = [bool]$script:ProviderHoverState[$id]
        $pAccent = Get-CenterProviderAccent $id

        $cardPath = New-CenterGlassPath 0.5 0.5 ($w - 1.5) ($h - 1.5) 16.0
        $rect = New-Object System.Drawing.RectangleF(0, 0, $w, $h)
        $cTop = if ($isOpen) {
            if ($isHover) { [System.Drawing.Color]::FromArgb(255, 28, 42, 66) } else { [System.Drawing.Color]::FromArgb(255, 22, 34, 54) }
        }
        elseif ($isHover) {
            [System.Drawing.Color]::FromArgb(255, 27, 36, 56)
        }
        else {
            [System.Drawing.Color]::FromArgb(255, 21, 28, 44)
        }
        $cBot = if ($isOpen) {
            [System.Drawing.Color]::FromArgb(255, 14, 22, 36)
        }
        else {
            [System.Drawing.Color]::FromArgb(255, 14, 19, 31)
        }
        $bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $cTop, $cBot, [System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
        $g.FillPath($bgBrush, $cardPath)
        $bgBrush.Dispose()

        # Subtle left accent aura when open or hovered
        $auraAlpha = if ($isOpen) { 38 } elseif ($isHover) { 24 } else { 14 }
        $clipState = $g.Save()
        try {
            $g.SetClip($cardPath)
            $auraPath = New-Object System.Drawing.Drawing2D.GraphicsPath
            [void]$auraPath.AddEllipse(-50, -50, 230, 210)
            $auraBrush = New-Object System.Drawing.Drawing2D.PathGradientBrush($auraPath)
            $auraBrush.CenterColor = [System.Drawing.Color]::FromArgb($auraAlpha, $pAccent.R, $pAccent.G, $pAccent.B)
            $auraBrush.SurroundColors = @([System.Drawing.Color]::FromArgb(0, $pAccent.R, $pAccent.G, $pAccent.B))
            $g.FillPath($auraBrush, $auraPath)
            $auraBrush.Dispose()
            $auraPath.Dispose()

            # 1px top specular highlight
            $specPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(46, 255, 255, 255), 1.0)
            $g.DrawLine($specPen, 20, 1, ($w - 20), 1)
            $specPen.Dispose()
        }
        finally {
            $g.Restore($clipState)
        }

        $rimColor = if ($isOpen) { [System.Drawing.Color]::FromArgb(110, $pAccent.R, $pAccent.G, $pAccent.B) } elseif ($isHover) { [System.Drawing.Color]::FromArgb(72, 255, 255, 255) } else { [System.Drawing.Color]::FromArgb(38, 255, 255, 255) }
        $rimPen = New-Object System.Drawing.Pen($rimColor, 1.0)
        $g.DrawPath($rimPen, $cardPath)
        $rimPen.Dispose()
        $cardPath.Dispose()

        # Unified Squircle Brand Tile (54x54)
        $tileX = 18.0; $tileY = 18.0; $tileS = 54.0
        $tilePath = New-CenterGlassPath $tileX $tileY $tileS $tileS 15.0
        $tileRect = New-Object System.Drawing.RectangleF($tileX, $tileY, $tileS, $tileS)
        $tileBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $tileRect,
            [System.Drawing.Color]::FromArgb(255, 31, 41, 61),
            [System.Drawing.Color]::FromArgb(255, 18, 24, 38),
            [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
        )
        $tileTint = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(24, $pAccent.R, $pAccent.G, $pAccent.B))
        $tilePen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(52, 255, 255, 255), 1.0)
        $g.FillPath($tileBrush, $tilePath)
        $g.FillPath($tileTint, $tilePath)
        $g.DrawPath($tilePen, $tilePath)
        $tileBrush.Dispose()
        $tileTint.Dispose()
        $tilePen.Dispose()
        $tilePath.Dispose()

        $img = $script:ProviderBrandImages[$id]
        if ($null -ne $img) {
            $imgState = $g.Save()
            try {
                $innerClip = New-CenterGlassPath ($tileX + 3) ($tileY + 3) ($tileS - 6) ($tileS - 6) 12.0
                $g.SetClip($innerClip)
                $innerClip.Dispose()
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $pad = 10.0
                $g.DrawImage($img, ($tileX + $pad), ($tileY + $pad), ($tileS - $pad * 2), ($tileS - $pad * 2))
            }
            finally {
                $g.Restore($imgState)
            }
        }
        else {
            $fbFont = New-UiFont 'Segoe UI Semibold' 24 ([System.Drawing.FontStyle]::Bold)
            $fbBrush = New-Object System.Drawing.SolidBrush($pAccent)
            $fbFmt = New-Object System.Drawing.StringFormat
            $fbFmt.Alignment = [System.Drawing.StringAlignment]::Center
            $fbFmt.LineAlignment = [System.Drawing.StringAlignment]::Center
            $g.DrawString($id.Substring(0, 1).ToUpperInvariant(), $fbFont, $fbBrush, $tileRect, $fbFmt)
            $fbFont.Dispose(); $fbBrush.Dispose(); $fbFmt.Dispose()
        }

        # Live quota pill + mini capsule bar on card
        $liveInfo = $script:ProviderLiveMetrics[$id]
        if ($null -ne $liveInfo) {
            $dotColor = if ($liveInfo.Failed) {
                [System.Drawing.Color]::FromArgb(251, 113, 133)
            }
            elseif (-not $liveInfo.HasSuccess) {
                [System.Drawing.Color]::FromArgb(100, 116, 139)
            }
            elseif ($liveInfo.Stale) {
                [System.Drawing.Color]::FromArgb(251, 191, 36)
            }
            elseif ($liveInfo.Manual) {
                [System.Drawing.Color]::FromArgb(125, 211, 252)
            }
            else {
                [System.Drawing.Color]::FromArgb(52, 211, 153)
            }
            $dotGlow = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60, $dotColor.R, $dotColor.G, $dotColor.B))
            $dotCore = New-Object System.Drawing.SolidBrush($dotColor)
            $g.FillEllipse($dotGlow, 93.0, 108.0, 11.0, 11.0)
            $g.FillEllipse($dotCore, 95.0, 110.0, 7.0, 7.0)
            $dotGlow.Dispose()
            $dotCore.Dispose()

            if ($null -ne $liveInfo.Metric) {
                $metric = $liveInfo.Metric
                $pillFont = New-UiFont 'Segoe UI Semibold' 15 ([System.Drawing.FontStyle]::Bold)
                $valColor = Get-CenterRemainingColor $metric.Percent
                $valText = [string]$metric.Text
                $sz = $g.MeasureString($valText, $pillFont)
                $pw = [Math]::Min(164.0, [Math]::Max(64.0, [single]($sz.Width + 22.0)))
                $px = [single]($w - 102.0 - $pw)
                $py = 14.0
                $pillPath = New-CenterGlassPath $px $py $pw 26.0 13.0
                $pillBg = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(24, $valColor.R, $valColor.G, $valColor.B))
                $pillPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(72, $valColor.R, $valColor.G, $valColor.B), 1.0)
                $g.FillPath($pillBg, $pillPath)
                $g.DrawPath($pillPen, $pillPath)
                $valBrush = New-Object System.Drawing.SolidBrush($valColor)
                $fmt = New-Object System.Drawing.StringFormat
                $fmt.Alignment = [System.Drawing.StringAlignment]::Center
                $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
                $g.DrawString($valText, $pillFont, $valBrush, (New-Object System.Drawing.RectangleF($px, $py, $pw, 26.0)), $fmt)
                $pillFont.Dispose(); $pillBg.Dispose(); $pillPen.Dispose(); $pillPath.Dispose(); $valBrush.Dispose(); $fmt.Dispose()

                # Mini capsule progress bar under the pill
                if ($null -ne $metric.Percent) {
                    $barX = $px
                    $barY = 46.0
                    $barW = $pw
                    $barH = 5.0
                    $tPath = New-CenterGlassPath $barX $barY $barW $barH 2.5
                    $tBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(160, 26, 35, 54))
                    $g.FillPath($tBrush, $tPath)
                    $tBrush.Dispose(); $tPath.Dispose()
                    $pctVal = [Math]::Max(0.0, [Math]::Min(100.0, [double]$metric.Percent))
                    if ($pctVal -gt 0) {
                        $fw = [Math]::Max(5.0, [single]($barW * $pctVal / 100.0))
                        $fPath = New-CenterGlassPath $barX $barY $fw $barH 2.5
                        $fBrush = New-Object System.Drawing.SolidBrush($valColor)
                        $g.FillPath($fBrush, $fPath)
                        $fBrush.Dispose(); $fPath.Dispose()
                    }
                }
            }
        }
    }.GetNewClosure())

    $check = New-Object System.Windows.Forms.CheckBox
    $check.Tag = $provider
    $check.Text = ''
    $check.Location = New-Object System.Drawing.Point(0, 0)
    $check.Size = New-Object System.Drawing.Size(1, 1)
    $check.Visible = $false
    $check.Checked = ($script:SelectedProviders -contains $provider)
    $check.Add_CheckedChanged({
        param($sender, $eventArgs)
        $id = [string]$sender.Tag
        Update-ProviderVisual $id
    }.GetNewClosure())
    $script:ProviderChecks[$provider] = $check
    $card.Controls.Add($check)

    $nameLabel = Add-TextLabel $profile.Title (New-Object System.Drawing.Point(90, 12)) (New-Object System.Drawing.Size(360, 32)) (New-UiFont 'Segoe UI Semibold' 23 ([System.Drawing.FontStyle]::Bold)) $foreground $card
    $descriptionLabel = Add-TextLabel $profile.Description (New-Object System.Drawing.Point(90, 47)) (New-Object System.Drawing.Size(375, 24)) (New-UiFont 'Microsoft YaHei UI' 14) $muted $card
    $statusText = Get-ProviderRuntimeCaption $provider
    $statusColor = if (Test-ProviderActuallyOpen $provider) { [System.Drawing.Color]::FromArgb(52, 211, 153) } else { $subtle }
    $statusLabel = Add-TextLabel $statusText (New-Object System.Drawing.Point(($cardWidth - 262), 57)) (New-Object System.Drawing.Size(160, 20)) (New-UiFont 'Microsoft YaHei UI' 12) $statusColor $card
    $statusLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $script:ProviderStatusLabels[$provider] = $statusLabel
    $dataLabel = Add-TextLabel '正在检查本地额度来源…' (New-Object System.Drawing.Point(110, 102)) (New-Object System.Drawing.Size(($cardWidth - 130), 22)) (New-UiFont 'Microsoft YaHei UI' 12) $muted $card
    $dataLabel.AutoEllipsis = $true
    $dataLabel.AccessibleName = $profile.Title + ' 数据来源与同步状态'
    $script:ProviderDataLabels[$provider] = $dataLabel

    $toggle = New-ProviderToggle $provider $card (New-Object System.Drawing.Point(($cardWidth - 84), 32)) ([bool]$check.Checked)
    $script:ProviderToggles[$provider] = $toggle
    Add-ProviderContextHandler $card $provider
    Add-ProviderContextHandler $nameLabel $provider
    Add-ProviderContextHandler $descriptionLabel $provider
    Add-ProviderContextHandler $toggle $provider

    # Every provider has a recoverable setup path, even before its first snapshot.
        $ctaText = if ($provider -eq 'claude') { '手动 JSON 说明 →' } elseif (@('grokbot', 'muse', 'antigravity') -contains $provider) { '同步器说明 →' } else { '首次配置与恢复 →' }
        $cta = New-Object System.Windows.Forms.LinkLabel
        $cta.Text = $ctaText
        $cta.Tag = $provider
        $cta.Location = New-Object System.Drawing.Point(90, 76)
        $cta.Size = New-Object System.Drawing.Size(220, 20)
        $cta.Font = New-UiFont 'Microsoft YaHei UI' 13
        $cta.LinkColor = $accent
        $cta.ActiveLinkColor = $foreground
        $cta.VisitedLinkColor = $accent
        $cta.BackColor = [System.Drawing.Color]::Transparent
        $cta.LinkBehavior = [System.Windows.Forms.LinkBehavior]::HoverUnderline
        $cta.Add_LinkClicked({
            param($sender, $eventArgs)
            $id = [string]$sender.Tag
            if ($id -eq 'claude') {
                Open-QuotaDockDoc 'docs\providers-grokbot-muse-claude.md'
            }
            elseif (@('grokbot', 'muse', 'antigravity') -contains $id) {
                Open-QuotaDockDoc ('adapters\' + $id + '\README.md')
            }
            else { Open-QuotaDockDoc 'docs\deployment-guide.md' }
        }.GetNewClosure())
        $card.Controls.Add($cta)
        $insights = New-Object System.Windows.Forms.LinkLabel
        $insights.Text = '本地趋势与预算提醒 →'
        $insights.Tag = $provider
        $insights.Location = New-Object System.Drawing.Point(340, 76)
        $insights.Size = New-Object System.Drawing.Size(240, 20)
        $insights.Font = New-UiFont 'Microsoft YaHei UI' 13
        $insights.LinkColor = $accent
        $insights.ActiveLinkColor = $foreground
        $insights.VisitedLinkColor = $accent
        $insights.LinkBehavior = [System.Windows.Forms.LinkBehavior]::HoverUnderline
        $insights.BackColor = [System.Drawing.Color]::Transparent
        $insights.Add_LinkClicked({ param($sender, $eventArgs) Open-QuotaInsights ([string]$sender.Tag) })
        $card.Controls.Add($insights)

    $card.Add_MouseEnter({
        param($sender, $eventArgs)
        $id = [string]$sender.Tag
        $script:ProviderHoverState[$id] = $true
        $sender.Invalidate()
    }.GetNewClosure())
    $card.Add_MouseLeave({
        param($sender, $eventArgs)
        $id = [string]$sender.Tag
        $script:ProviderHoverState[$id] = $false
        $sender.Invalidate()
    }.GetNewClosure())
    $card.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            Toggle-Provider ([string]$sender.Tag)
        }
    }.GetNewClosure())
    $nameLabel.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            Toggle-Provider ([string]$sender.Parent.Tag)
        }
    }.GetNewClosure())
    $descriptionLabel.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            Toggle-Provider ([string]$sender.Parent.Tag)
        }
    }.GetNewClosure())
    $index++
}

$futureY = $listTopPadding + ($providers.Count * ($cardHeight + $cardGap))
$future = New-Object System.Windows.Forms.Button
$future.Text = '+  添加其他平台'
$future.Location = New-Object System.Drawing.Point($uiMargin, $futureY)
$future.Size = New-Object System.Drawing.Size($cardWidth, $futureHeight)
$future.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$future.FlatAppearance.BorderSize = 0
$future.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(28, 38, 58)
$future.BackColor = [System.Drawing.Color]::FromArgb(18, 25, 40)
$future.ForeColor = $foreground
$future.Font = New-UiFont 'Microsoft YaHei UI' 17 ([System.Drawing.FontStyle]::Bold)
$future.UseCompatibleTextRendering = $false
$future.Cursor = [System.Windows.Forms.Cursors]::Arrow
$future.Enabled = $true
$future.Add_Paint({
    param($sender, $eventArgs)
    $g = $eventArgs.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $p = New-CenterGlassPath 0.5 0.5 ($sender.Width - 1.5) ($sender.Height - 1.5) 14.0
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(52, 255, 255, 255), 1.0)
    $pen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
    $g.DrawPath($pen, $p)
    $pen.Dispose()
    $p.Dispose()
})
$future.Add_Click({
    try {
        Open-AddProviderDialog
    }
    catch {
        Write-CenterError 'add-provider-click' $_
        Set-Status ('添加平台失败：' + $_.Exception.Message)
    }
})
$providerList.Controls.Add($future)
Set-RoundedRegion $future 14

$script:StatusLabel = New-Object System.Windows.Forms.Label
$script:StatusLabel.Text = if ($needsScroll) { '列表可滚动 · 选择已自动保存' } else { '选择已自动保存' }
$script:StatusLabel.Location = New-Object System.Drawing.Point(52, ($uiHeight - 52))
$script:StatusLabel.Size = New-Object System.Drawing.Size(440, 34)
$script:StatusLabel.Font = New-UiFont 'Microsoft YaHei UI' 16
$script:StatusLabel.ForeColor = $success
$script:StatusLabel.BackColor = [System.Drawing.Color]::Transparent
$script:StatusLabel.UseCompatibleTextRendering = $false
$chrome.Controls.Add($script:StatusLabel)

$trayButton = New-Object System.Windows.Forms.Button
$trayButton.Text = '隐藏到托盘'
$trayButton.Location = New-Object System.Drawing.Point(($uiWidth - $uiMargin - $bottomButtonWidth), ($uiHeight - 60))
$trayButton.Size = New-Object System.Drawing.Size($bottomButtonWidth, 46)
$trayButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$trayButton.FlatAppearance.BorderSize = 0
$trayButton.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(34, 46, 70)
$trayButton.BackColor = [System.Drawing.Color]::FromArgb(22, 31, 48)
$trayButton.ForeColor = $foreground
$trayButton.Font = New-UiFont 'Microsoft YaHei UI' 16
$trayButton.UseCompatibleTextRendering = $false
$trayButton.Cursor = [System.Windows.Forms.Cursors]::Arrow
$trayButton.Add_Paint({
    param($sender, $eventArgs)
    $g = $eventArgs.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $p = New-CenterGlassPath 0.5 0.5 ($sender.Width - 1.5) ($sender.Height - 1.5) 14.0
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(52, 255, 255, 255), 1.0)
    $g.DrawPath($pen, $p)
    $pen.Dispose()
    $p.Dispose()
})
$trayButton.Add_Click({ Hide-Center })
$chrome.Controls.Add($trayButton)
Set-RoundedRegion $trayButton 14

function Show-OnboardingOverlay {
    if (Test-OnboardingSeen) { return }
    $overlay = New-Object System.Windows.Forms.Panel
    $overlay.Name = 'OnboardingOverlay'
    $overlay.Dock = [System.Windows.Forms.DockStyle]::Fill
    $overlay.BackColor = [System.Drawing.Color]::FromArgb(230, 12, 14, 18)
    $chrome.Controls.Add($overlay)
    $overlay.BringToFront()

    $card = New-Object System.Windows.Forms.Panel
    $card.Size = New-Object System.Drawing.Size(640, 460)
    $card.Location = New-Object System.Drawing.Point([int](($uiWidth - 640) / 2), [int](($uiHeight - 460) / 2))
    $card.BackColor = [System.Drawing.Color]::FromArgb(16, 22, 36)
    $card.Add_Paint({
        param($sender, $eventArgs)
        $g = $eventArgs.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $w = [float]$sender.Width; $h = [float]$sender.Height
        $p = New-CenterGlassPath 0.5 0.5 ($w - 1.5) ($h - 1.5) 21.0
        $rect = New-Object System.Drawing.RectangleF(0, 0, $w, $h)
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $rect,
            [System.Drawing.Color]::FromArgb(255, 24, 33, 52),
            [System.Drawing.Color]::FromArgb(255, 13, 18, 30),
            [System.Drawing.Drawing2D.LinearGradientMode]::Vertical
        )
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(64, 255, 255, 255), 1.0)
        $g.FillPath($br, $p)
        $g.DrawPath($pen, $p)
        $br.Dispose(); $pen.Dispose(); $p.Dispose()
    })
    $overlay.Controls.Add($card)
    Set-RoundedRegion $card 22

    $h = Add-TextLabel '欢迎使用 QuotaDock' (New-Object System.Drawing.Point(36, 28)) (New-Object System.Drawing.Size(560, 40)) (New-UiFont 'Microsoft YaHei UI' 28 ([System.Drawing.FontStyle]::Bold)) $foreground $card
    $s1 = Add-TextLabel '① 选平台 — 在管理中心勾选要显示的额度浮窗，卡片上可直接看实时余量。' (New-Object System.Drawing.Point(36, 90)) (New-Object System.Drawing.Size(568, 36)) (New-UiFont 'Microsoft YaHei UI' 16) $foreground $card
    $s2 = Add-TextLabel '② 看来源状态 — 绿/黄/红状态点直观区分同步状态，未接入时点配置说明。' (New-Object System.Drawing.Point(36, 134)) (New-Object System.Drawing.Size(568, 36)) (New-UiFont 'Microsoft YaHei UI' 16) $foreground $card
    $s3 = Add-TextLabel '③ 浮窗融合与藏边 — 拖近卡片自动融合，拖到左/右/上边缘可自动藏边。' (New-Object System.Drawing.Point(36, 178)) (New-Object System.Drawing.Size(568, 36)) (New-UiFont 'Microsoft YaHei UI' 16) $foreground $card

    $s4 = Add-TextLabel '剩余百分比与金额余额分开显示；失败保留历史值。Claude 目前只读手动 JSON，没有内置自动同步。' (New-Object System.Drawing.Point(36, 222)) (New-Object System.Drawing.Size(568, 40)) (New-UiFont 'Microsoft YaHei UI' 13) $muted $card

    $docLink = New-Object System.Windows.Forms.LinkLabel
    $docLink.Text = '打开新手部署指南'
    $docLink.Location = New-Object System.Drawing.Point(36, 272)
    $docLink.Size = New-Object System.Drawing.Size(240, 26)
    $docLink.Font = New-UiFont 'Microsoft YaHei UI' 15
    $docLink.LinkColor = $accent
    $docLink.ActiveLinkColor = $foreground
    $docLink.LinkBehavior = [System.Windows.Forms.LinkBehavior]::HoverUnderline
    $docLink.BackColor = [System.Drawing.Color]::Transparent
    $docLink.Add_LinkClicked({ Open-QuotaDockDoc 'docs\deployment-guide.md' })
    $card.Controls.Add($docLink)

    $adapterLink = New-Object System.Windows.Forms.LinkLabel
    $adapterLink.Text = '查看适配器说明（Antigravity / Grok Bot / Muse / Claude）'
    $adapterLink.Location = New-Object System.Drawing.Point(36, 306)
    $adapterLink.Size = New-Object System.Drawing.Size(520, 26)
    $adapterLink.Font = New-UiFont 'Microsoft YaHei UI' 15
    $adapterLink.LinkColor = $accent
    $adapterLink.ActiveLinkColor = $foreground
    $adapterLink.LinkBehavior = [System.Windows.Forms.LinkBehavior]::HoverUnderline
    $adapterLink.BackColor = [System.Drawing.Color]::Transparent
    $adapterLink.Add_LinkClicked({ Open-QuotaDockDoc 'docs\providers-grokbot-muse-claude.md' })
    $card.Controls.Add($adapterLink)

    $startBtn = New-Object System.Windows.Forms.Button
    $startBtn.Text = '开始使用'
    $startBtn.Location = New-Object System.Drawing.Point(36, 360)
    $startBtn.Size = New-Object System.Drawing.Size(188, 48)
    $startBtn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $startBtn.FlatAppearance.BorderSize = 1
    $startBtn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(96, 165, 250)
    $startBtn.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(42, 82, 138)
    $startBtn.BackColor = [System.Drawing.Color]::FromArgb(30, 64, 112)
    $startBtn.ForeColor = $foreground
    $startBtn.Font = New-UiFont 'Microsoft YaHei UI' 16 ([System.Drawing.FontStyle]::Bold)
    $startBtn.UseCompatibleTextRendering = $false
    $saveOnboardingAction = ${function:Save-OnboardingSeen}
    $setOnboardingStatus = ${function:Set-Status}
    $startBtn.Add_Click({
        & $saveOnboardingAction
        $overlay.Dispose()
        & $setOnboardingStatus '新手引导已完成'
    }.GetNewClosure())
    $card.Controls.Add($startBtn)
    Set-RoundedRegion $startBtn 12
}

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.Renderer = New-Object QuotaDockMenuRenderer
$menu.BackColor = [System.Drawing.Color]::FromArgb(27, 33, 43)
$menu.ForeColor = $foreground
$menu.ShowImageMargin = $false
$menu.ShowCheckMargin = $true
$menu.AutoSize = $true
$menu.Padding = New-Object System.Windows.Forms.Padding(20, 18, 20, 18)
$menu.MinimumSize = New-Object System.Drawing.Size(420, 0)
$menu.Font = New-UiFont 'Microsoft YaHei UI' 18

$menuTitle = New-Object System.Windows.Forms.ToolStripMenuItem('QuotaDock  ·  浮窗控制')
$menuTitle.Enabled = $false
$menuTitle.Font = New-UiFont 'Microsoft YaHei UI' 16 ([System.Drawing.FontStyle]::Bold)
[void]$menu.Items.Add($menuTitle)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

foreach ($provider in $providers.Keys) {
    $providerTitle = $providers[$provider].Title
    $item = New-Object System.Windows.Forms.ToolStripMenuItem
    $item.Tag = $provider
    $item.CheckOnClick = $false
    $item.Text = $providerTitle + '  ·  ' + (Get-ProviderRuntimeCaption $provider)
    $item.Add_Click({
        param($sender, $eventArgs)
        $id = [string]$sender.Tag
        Set-ProviderEnabled $id (-not (Test-ProviderActuallyOpen $id))
    }.GetNewClosure())
    $script:TrayItems[$provider] = $item
    [void]$menu.Items.Add($item)
}

[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

$openItem = New-Object System.Windows.Forms.ToolStripMenuItem('打开 QuotaDock')
$openItem.Add_Click({ Show-Center })
[void]$menu.Items.Add($openItem)

$allOnItem = New-Object System.Windows.Forms.ToolStripMenuItem('全部显示')
$allOnItem.Add_Click({
    foreach ($provider in $providers.Keys) {
        Set-ProviderEnabled $provider $true
    }
})
[void]$menu.Items.Add($allOnItem)

$allOffItem = New-Object System.Windows.Forms.ToolStripMenuItem('全部关闭')
$allOffItem.Add_Click({
    foreach ($provider in $providers.Keys) {
        Set-ProviderEnabled $provider $false
    }
})
[void]$menu.Items.Add($allOffItem)

$refreshItem = New-Object System.Windows.Forms.ToolStripMenuItem('刷新运行状态')
$refreshItem.Add_Click({ Sync-HostRuntimeState; Set-Status '运行状态已刷新' })
[void]$menu.Items.Add($refreshItem)

[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

$guideItem = New-Object System.Windows.Forms.ToolStripMenuItem('新手指南')
$guideItem.Add_Click({ Open-QuotaDockDoc 'docs\deployment-guide.md' })
[void]$menu.Items.Add($guideItem)

$downloadItem = New-Object System.Windows.Forms.ToolStripMenuItem('下载页')
$downloadItem.Add_Click({ Open-QuotaDockUrl ($quotaDockDocsRoot + '/releases/latest') })
[void]$menu.Items.Add($downloadItem)

$privacyItem = New-Object System.Windows.Forms.ToolStripMenuItem('隐私说明')
$privacyItem.Add_Click({ Open-QuotaDockDoc 'docs\privacy.md' })
[void]$menu.Items.Add($privacyItem)

$githubItem = New-Object System.Windows.Forms.ToolStripMenuItem('GitHub')
$githubItem.Add_Click({ Open-QuotaDockUrl $quotaDockDocsRoot })
[void]$menu.Items.Add($githubItem)

$versionItem = New-Object System.Windows.Forms.ToolStripMenuItem('当前版本')
$versionItem.Add_Click({
    $ver = Get-QuotaDockAppVersion
    [void][System.Windows.Forms.MessageBox]::Show($form, ('QuotaDock ' + $ver), '当前版本', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
})
[void]$menu.Items.Add($versionItem)

[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$exitItem = New-Object System.Windows.Forms.ToolStripMenuItem('退出 QuotaDock')
[void]$menu.Items.Add($exitItem)

foreach ($item in @($menu.Items)) {
    if ($item -is [System.Windows.Forms.ToolStripMenuItem]) {
        $item.Font = $menu.Font
        $item.Padding = New-Object System.Windows.Forms.Padding(18, 14, 18, 14)
    }
}

$notify = New-Object System.Windows.Forms.NotifyIcon
if (Test-Path -LiteralPath $appIconPath) {
    $form.Icon = New-Object System.Drawing.Icon($appIconPath)
    $notify.Icon = New-Object System.Drawing.Icon($appIconPath)
}
else {
    $notify.Icon = [System.Drawing.SystemIcons]::Application
}
$notify.Text = 'QuotaDock'
$notify.ContextMenuStrip = $menu
$notify.Visible = $true
$notify.Add_DoubleClick({ Show-Center })
$menu.Add_Opening({ Sync-HostRuntimeState; Sync-TrayItems })
$menu.Add_Opened({ Set-ToolStripRoundedRegion $menu 16 }.GetNewClosure())

$exitItem.Add_Click({ Exit-Center })

$form.Add_FormClosing({
    param($sender, $eventArgs)
    if (-not $script:CenterExiting) {
        $eventArgs.Cancel = $true
        Hide-Center
    }
})

$script:CenterReady = $true
Update-ProviderDataSummary
Sync-HostRuntimeState
Save-State
Show-Center
Show-OnboardingOverlay
Start-QuotaDockUpdateCheck

$openTimer = New-Object System.Windows.Forms.Timer
$script:OpenTimer = $openTimer
$openTimer.Interval = 120
$openTimer.Add_Tick({
    $openTimer.Stop()
    Open-SelectedProviders
})
$openTimer.Start()

$stateTimer = New-Object System.Windows.Forms.Timer
$stateTimer.Interval = 350
$script:StateTimer = $stateTimer
$stateTimer.Add_Tick({
    try {
        Sync-HostRuntimeState
        Sync-UpdateCheckState
    }
    catch {
        Write-CenterError 'runtime-state-timer' $_
    }
})
$stateTimer.Start()
$dataTimer = New-Object System.Windows.Forms.Timer
$dataTimer.Interval = 5000
$dataTimer.Add_Tick({ try { Update-ProviderDataSummary } catch { Write-CenterError 'data-summary' $_ } })
$dataTimer.Start()

# Provider refreshes are short-lived one-shot workers. Keeping the center and
# the fusion host as the only resident PowerShell processes avoids three idle
# provider loops consuming memory for the whole session, while the provider
# mutexes still serialize an occasional refresh safely.
$providerSyncTimer = New-Object System.Windows.Forms.Timer
$script:ProviderSyncTimer = $providerSyncTimer
$providerSyncTimer.Interval = 60000
$providerSyncTimer.Add_Tick({
    foreach ($provider in @($script:SelectedProviders)) {
        Start-ProviderSyncOnce $provider
    }
})
$providerSyncTimer.Start()

if ($null -ne $script:ShowCenterEvent) {
    $showTimer = New-Object System.Windows.Forms.Timer
    $script:ShowTimer = $showTimer
    $showTimer.Interval = 400
    $showTimer.Add_Tick({
        if ($script:CenterExiting) {
            $showTimer.Stop()
            $showTimer.Dispose()
            $script:ShowTimer = $null
            return
        }
        try {
            if ($script:ShowCenterEvent.WaitOne(0)) {
                Show-Center
            }
        }
        catch {
            $showTimer.Stop()
            $showTimer.Dispose()
            $script:ShowTimer = $null
        }
    })
    $showTimer.Start()
}

try {
    [System.Windows.Forms.Application]::Run($form)
}
finally {
    $openTimer.Stop()
    $dataTimer.Stop()
    $dataTimer.Dispose()
    $script:OpenTimer = $null
    if ($null -ne $script:ShowTimer) {
        $script:ShowTimer.Stop()
        $script:ShowTimer.Dispose()
        $script:ShowTimer = $null
    }
    if ($null -ne $script:StateTimer) {
        $script:StateTimer.Stop()
        $script:StateTimer.Dispose()
        $script:StateTimer = $null
    }
    if ($null -ne $script:ProviderSyncTimer) {
        $script:ProviderSyncTimer.Stop()
        $script:ProviderSyncTimer.Dispose()
        $script:ProviderSyncTimer = $null
    }
    $notify.Visible = $false
    $notify.Dispose()
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}

if ($script:RestartCenter) {
    Start-Process -FilePath $powershell -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $MyInvocation.MyCommand.Path)
}

