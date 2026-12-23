#Requires -Version 7.4
Set-StrictMode -Version Latest

if (-not ('MonitorConfig' -as [type])) {
    . (Join-Path $PSScriptRoot 'Contracts.ps1')
}

$script:ThermalMonitorVersion = '0.4.0'

function Get-ThermalMonitorVersion {
    <#
    .SYNOPSIS
        Returns the current ThermalMonitor application version string.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return $script:ThermalMonitorVersion
}

function Test-IsInteractiveSession {
    <#
    .SYNOPSIS
        Returns $true when running in an interactive non-SYSTEM user session.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not [Environment]::UserInteractive) {
        return $false
    }

    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        if ($null -ne $identity -and $null -ne $identity.User -and $identity.User.Value -eq 'S-1-5-18') {
            return $false
        }
    }
    catch {
        return $false
    }

    return $true
}

function Initialize-ConsoleWindowHelper {
    <#
    .SYNOPSIS
        Loads the Win32 console-window helper used to hide/show the console
        and to remove its Close (X) system-menu item.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param()

    if (-not ('ThermalMonitor.ConsoleWindowHelper' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ThermalMonitor {
    public static class ConsoleWindowHelper {
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr GetConsoleWindow();

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr GetSystemMenu(IntPtr hWnd, bool bRevert);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool DeleteMenu(IntPtr hMenu, uint uPosition, uint uFlags);

 [DllImport("user32.dll", SetLastError = true)]
 [return: MarshalAs(UnmanagedType.Bool)]
 public static extern bool ShowScrollBar(IntPtr hWnd, int wBar, bool bShow);
    }
}
'@ -ErrorAction Stop
    }
}

function Get-ConsoleWindowHandle {
    <#
    .SYNOPSIS
        Returns the HWND of this process console window, or IntPtr.Zero.
    #>
    [CmdletBinding()]
    [OutputType([IntPtr])]
    param()

    try {
        Initialize-ConsoleWindowHelper
        return [ThermalMonitor.ConsoleWindowHelper]::GetConsoleWindow()
    }
    catch {
        Write-Verbose "GetConsoleWindow failed: $($_.Exception.Message)"
        return [IntPtr]::Zero
    }
}

function Disable-ConsoleCloseButton {
    <#
    .SYNOPSIS
        Removes the Close (X) item from the console window system menu.

    .DESCRIPTION
        Clicking X sends CTRL_CLOSE_EVENT, which terminates the process
        after a short grace period no matter what a console handler
        returns. With the item deleted, an accidental X click does nothing;
        the tray menu (Exit) remains the way to stop the monitor.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [IntPtr]$Handle
    )

    if ($Handle -eq [IntPtr]::Zero) {
        return $false
    }
    try {
        Initialize-ConsoleWindowHelper
        $systemMenu = [ThermalMonitor.ConsoleWindowHelper]::GetSystemMenu($Handle, $false)
        if ($systemMenu -eq [IntPtr]::Zero) {
            return $false
        }
        # SC_CLOSE = 0xF060, MF_BYCOMMAND = 0x0000.
        return [ThermalMonitor.ConsoleWindowHelper]::DeleteMenu($systemMenu, 0xF060, 0x0000)
    }
    catch {
        Write-Verbose "Disabling console Close button failed: $($_.Exception.Message)"
        return $false
    }
}

function Invoke-ConsoleWindowVisibility {
    <#
    .SYNOPSIS
        Shows or hides the console window without detaching the process
        console (output keeps flowing to the hidden console).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [IntPtr]$Handle,

        [Parameter(Mandatory)]
        [bool]$Visible
    )

    if ($Handle -eq [IntPtr]::Zero) {
        return $false
    }
    try {
        Initialize-ConsoleWindowHelper
        # SW_SHOWNORMAL (1), not SW_SHOW (5): a console created hidden via
        # STARTUPINFO does not become visible on SW_SHOW alone. The first
        # ShowWindow call on such a window can also lag, so retry briefly
        # until the visibility flag actually flips.
        $command = if ($Visible) { 1 } else { 0 }  # SW_SHOWNORMAL / SW_HIDE
        for ($attempt = 0; $attempt -lt 3; $attempt++) {
            [void][ThermalMonitor.ConsoleWindowHelper]::ShowWindow($Handle, $command)
            if ([ThermalMonitor.ConsoleWindowHelper]::IsWindowVisible($Handle) -eq $Visible) {
                return $true
            }
            Start-Sleep -Milliseconds 100
        }
        return ([ThermalMonitor.ConsoleWindowHelper]::IsWindowVisible($Handle) -eq $Visible)
    }
    catch {
        Write-Verbose "Toggling console visibility failed: $($_.Exception.Message)"
        return $false
    }
}

function Show-ConsoleWindow {
    <#
    .SYNOPSIS
        Shows this process console window (see Invoke-ConsoleWindowVisibility).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [IntPtr]$Handle
    )

    return (Invoke-ConsoleWindowVisibility -Handle $Handle -Visible $true)
}

function Hide-ConsoleWindow {
    <#
    .SYNOPSIS
        Hides this process console window (see Invoke-ConsoleWindowVisibility).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [IntPtr]$Handle
    )

    return (Invoke-ConsoleWindowVisibility -Handle $Handle -Visible $false)
}

function Initialize-TrayStatusIcon {
    <#
    .SYNOPSIS
        Generates an in-memory 32x32 System.Drawing.Icon colored for Green, Yellow, or Red health status.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Green', 'Yellow', 'Red')]
        [string]$Level
    )

    if (-not ('ThermalMonitor.NativeIconHelper' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ThermalMonitor {
    public static class NativeIconHelper {
        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool DestroyIcon(IntPtr hIcon);
    }
}
'@ -ErrorAction Stop
    }

    $fillColor = switch ($Level) {
        'Red'    { [System.Drawing.Color]::FromArgb(255, 239, 68, 68) }
        'Yellow' { [System.Drawing.Color]::FromArgb(255, 250, 204, 21) }
        default  { [System.Drawing.Color]::FromArgb(255, 34, 197, 94) }
    }
    $ringColor = switch ($Level) {
        'Red'    { [System.Drawing.Color]::FromArgb(255, 254, 202, 202) }
        'Yellow' { [System.Drawing.Color]::FromArgb(255, 254, 240, 138) }
        default  { [System.Drawing.Color]::FromArgb(255, 187, 247, 208) }
    }

    $bmp = [System.Drawing.Bitmap]::new(32, 32, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)

        $bgBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 18, 24, 38))
        $borderPen = [System.Drawing.Pen]::new($ringColor, 2.2)
        $statusBrush = [System.Drawing.SolidBrush]::new($fillColor)
        $highlightBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(220, 255, 255, 255))
        try {
            $g.FillEllipse($bgBrush, 1, 1, 29, 29)
            $g.DrawEllipse($borderPen, 2, 2, 27, 27)
            $g.FillEllipse($statusBrush, 6, 6, 19, 19)
            $g.FillEllipse($highlightBrush, 10, 9, 5, 5)
        }
        finally {
            $bgBrush.Dispose()
            $borderPen.Dispose()
            $statusBrush.Dispose()
            $highlightBrush.Dispose()
        }

        $hIcon = $bmp.GetHicon()
        $icon = [System.Drawing.Icon]::FromHandle($hIcon)
        return @{
            Icon   = $icon
            Handle = $hIcon
        }
    }
    finally {
        $g.Dispose()
        $bmp.Dispose()
    }
}

function Get-ThermalHealthSummary {
    <#
    .SYNOPSIS
        Computes per-sensor display rows and overall Green/Yellow/Red health status.
    #>
    [CmdletBinding()]
    [OutputType([psobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [SensorReading[]]$Readings,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [MonitorStateFile]$State,

        [Parameter(Mandatory)]
        [bool]$IsDegraded
    )

    $rows = [System.Collections.Generic.List[psobject]]::new()
    $hasRed = $false
    $hasYellow = $IsDegraded
    [psobject]$hottestRow = $null
    $hottestRatio = -1.0

    $sortedReadings = @($Readings | Sort-Object -Property @{ Expression = 'Category'; Descending = $false }, @{ Expression = 'ValueC'; Descending = $true })
    foreach ($reading in $sortedReadings) {
        $threshold = Resolve-SensorThreshold -Reading $reading -Config $Config
        $sensorState = if ($State.Sensors.ContainsKey($reading.SensorKey)) { $State.Sensors[$reading.SensorKey] } else { $null }
        $isDisabled = ($null -eq $threshold) -or [bool]$threshold.Disabled

        $alertC = if ($null -ne $threshold) { [double]$threshold.AlertThresholdC } else { [double]::NaN }
        $recoveryC = if ($null -ne $threshold) { [double]$threshold.RecoveryThresholdC } else { [double]::NaN }
        $warnC = if (-not [double]::IsNaN($recoveryC) -and -not [double]::IsNaN($alertC)) {
            [Math]::Max(0.0, [Math]::Min($recoveryC - 5.0, $alertC - 10.0))
        }
        else {
            [double]::NaN
        }

        $peakC = if ($null -ne $sensorState -and $sensorState.PeakTempC -gt $reading.ValueC) {
            [double]$sensorState.PeakTempC
        }
        else {
            [double]$reading.ValueC
        }

        $level = 'Green'
        $statusText = 'Normal'
        if ($isDisabled) {
            $level = 'Disabled'
            $statusText = 'Disabled'
        }
        elseif (($reading.ValueC -gt $alertC) -or ($null -ne $sensorState -and $sensorState.Phase -eq [SensorAlertPhase]::Alerting)) {
            $level = 'Red'
            $statusText = 'ALERT'
            $hasRed = $true
        }
        elseif ($reading.ValueC -ge $warnC) {
            $level = 'Yellow'
            $statusText = 'Warm'
            $hasYellow = $true
        }

        $row = [pscustomobject]@{
            SensorName      = $reading.SensorName
            HardwareName    = $reading.HardwareName
            Category        = $reading.Category.ToString()
            ValueC          = [Math]::Round($reading.ValueC, 1)
            PeakC           = [Math]::Round($peakC, 1)
            AlertThresholdC = if (-not [double]::IsNaN($alertC)) { [Math]::Round($alertC, 1) } else { [double]::NaN }
            WarnThresholdC  = if (-not [double]::IsNaN($warnC)) { [Math]::Round($warnC, 1) } else { [double]::NaN }
            Level           = $level
            Status          = $statusText
            Source          = $reading.Source
        }
        $rows.Add($row)

        if (-not $isDisabled -and $alertC -gt 0.0) {
            $ratio = $reading.ValueC / $alertC
            if ($ratio -gt $hottestRatio) {
                $hottestRatio = $ratio
                $hottestRow = $row
            }
        }
    }

    $overallLevel = if ($hasRed) {
        'Red'
    }
    elseif ($hasYellow) {
        'Yellow'
    }
    else {
        'Green'
    }

    return [pscustomobject]@{
        OverallLevel = $overallLevel
        Rows         = $rows.ToArray()
        HottestRow   = $hottestRow
        SensorCount  = $rows.Count
    }
}

function Test-ThermalMonitorAutostartEnabled {
<#
.SYNOPSIS
Returns $true when the ThermalMonitor logon scheduled task is registered and enabled.
#>
[CmdletBinding()]
[OutputType([bool])]
param()

try {
$task = Get-ScheduledTask -TaskName 'ThermalMonitor' -ErrorAction SilentlyContinue
if ($null -eq $task) {
return $false
}
return ($task.State -ne 'Disabled')
}
catch {
Write-Verbose "Unable to query ThermalMonitor autostart task: $($_.Exception.Message)"
return $false
}
}

function Invoke-ThermalMonitorAutostartChange {
<#
.SYNOPSIS
Registers or unregisters the ThermalMonitor logon task, elevating via UAC when needed.
#>
[CmdletBinding()]
[OutputType([psobject])]
param(
[Parameter(Mandatory)]
[bool]$Enabled
)

$repoRoot = Split-Path $PSScriptRoot -Parent
$scriptName = if ($Enabled) { 'Install-Task.ps1' } else { 'Uninstall-Task.ps1' }
$scriptPath = Join-Path $repoRoot (Join-Path 'scripts' $scriptName)
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
return [pscustomobject]@{
Success = $false
Enabled = (Test-ThermalMonitorAutostartEnabled)
Message = "Autostart script not found: $scriptPath"
}
}

$pwshExe = Join-Path $PSHOME 'pwsh.exe'
if (-not (Test-Path -LiteralPath $pwshExe -PathType Leaf)) {
$pwshExe = (Get-Command -Name 'pwsh' -ErrorAction Stop).Source
}

$argumentList = "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`""
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
$isElevated = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)

try {
$startParams = @{
FilePath = $pwshExe
ArgumentList = $argumentList
WindowStyle = 'Hidden'
PassThru = $true
Wait = $true
}
if (-not $isElevated) {
$startParams['Verb'] = 'RunAs'
}
$process = Start-Process @startParams
$nowEnabled = Test-ThermalMonitorAutostartEnabled
if ($process.ExitCode -eq 0) {
return [pscustomobject]@{
Success = $true
Enabled = $nowEnabled
Message = if ($nowEnabled) { 'Autostart enabled (logon task).' } else { 'Autostart disabled.' }
}
}
return [pscustomobject]@{
Success = $false
Enabled = $nowEnabled
Message = "Autostart change failed (exit code $($process.ExitCode))."
}
}
catch {
return [pscustomobject]@{
Success = $false
Enabled = (Test-ThermalMonitorAutostartEnabled)
Message = "Autostart change failed: $($_.Exception.Message)"
}
}
}

function Initialize-ConsoleTrayUI {
    <#
    .SYNOPSIS
        Initializes the interactive terminal welcome banner and Windows system tray NotifyIcon.
    #>
    [CmdletBinding()]
    [OutputType([psobject])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogPath,

        [Parameter()]
        [switch]$NoTray
    )

    $version = Get-ThermalMonitorVersion
    $interactiveSession = Test-IsInteractiveSession
    $consoleInteractive = $interactiveSession -and (-not [Console]::IsOutputRedirected)

    $ui = [pscustomobject]@{
        Version            = $version
        StartedAt          = [datetimeoffset]::Now
        ConsoleInteractive = $consoleInteractive
        DashboardTopRow    = 0
        TrayEnabled        = $false
        NotifyIcon         = $null
        ContextMenu        = $null
        StatusMenuItem     = $null
        IconEntries        = @{}
        CurrentTrayLevel   = ''
        ExitRequested      = $false
        TestAlertRequested = $false
        AutostartToggleRequested = $false
        AutostartEnabled = Test-ThermalMonitorAutostartEnabled
        AutostartMenuItem = $null
        LastEventSummary   = 'Monitoring active'
        ConsoleWindowHandle = [IntPtr]::Zero
        ConsoleVisible     = $false
        ConsoleToggleMenuItem = $null
    }

    # A visible console window owned by a tray app is an accident waiting to
    # happen (X kills the process). Remove its Close item up front; when a
    # tray exists the user gets Hide/Show console items instead. Hidden
    # launches (-WindowStyle Hidden) keep working either way.
    $consoleHandle = Get-ConsoleWindowHandle
    if ($consoleHandle -ne [IntPtr]::Zero) {
 # SB_BOTH = 3; hide the scrollbar so the dashboard cannot be scrolled.
 try {
 [void][ThermalMonitor.ConsoleWindowHelper]::ShowScrollBar($consoleHandle, 3, $false)
 }
 catch {
 Write-Verbose "ShowScrollBar failed: $($_.Exception.Message)"
 }
        $ui.ConsoleWindowHandle = $consoleHandle
        try {
            $ui.ConsoleVisible = [ThermalMonitor.ConsoleWindowHelper]::IsWindowVisible($consoleHandle)
        }
        catch {
            Write-Verbose "IsWindowVisible failed: $($_.Exception.Message)"
            $ui.ConsoleVisible = $false
        }
        [void](Disable-ConsoleCloseButton -Handle $consoleHandle)
    }

    if ($consoleInteractive) {
        try {
            [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        }
        catch {
            Write-Verbose "Unable to set UTF-8 console output encoding: $($_.Exception.Message)"
        }

        try {
            $Host.UI.RawUI.WindowTitle = "ThermalMonitor v$version — $($Config.HostLabel)"
        }
        catch {
            Write-Verbose "Unable to set window title: $($_.Exception.Message)"
        }

        $esc = [char]27
        try {
            [Console]::Out.Write("$esc[?1049h")
            [Console]::Clear()
            [Console]::Out.Write("$esc[?25l")
        }
        catch {
            Write-Verbose "Console alternate screen/cursor hide skipped: $($_.Exception.Message)"
        }

        $cyan = "$esc[96m"
        $dim = "$esc[90m"
        $bold = "$esc[1m"
        $reset = "$esc[0m"
        $amber = "$esc[93m"

        $logoLines = @(
            "${cyan}  _____ _                             _ __  __             _ _             ${reset}",
            "${cyan} |_   _| |__   ___ _ __ _ __ ___   __ _| |  \/  | ___  _ __ (_) |_ ___  _ __ ${reset}",
            "${cyan}   | | | '_ \ / _ \ '__| '_ `` _ \ / _`` | | |\/| |/ _ \| '_ \| | __/ _ \| '__|${reset}",
            "${cyan}   | | | | | |  __/ |  | | | | | | (_| | | |  | | (_) | | | | | || (_) | |   ${reset}",
            "${cyan}   |_| |_| |_|\___|_|  |_| |_| |_|\__,_|_|_|  |_|\___/|_| |_|_|\__\___/|_|   ${reset}"
        )
        foreach ($line in $logoLines) {
            [Console]::Out.WriteLine($line)
        }

        $cpuAlert = [Math]::Round($Config.Thresholds.Cpu.AlertThresholdC, 0)
        $stoAlert = [Math]::Round($Config.Thresholds.Storage.AlertThresholdC, 0)
        [Console]::Out.WriteLine("${bold}  ThermalMonitor v$version${reset} ${dim}| Host: $($Config.HostLabel) | Poll: $($Config.PollIntervalSeconds)s | Thresholds: CPU/GPU >${cpuAlert}°C, SSD >${stoAlert}°C${reset}")
        [Console]::Out.WriteLine("${amber}  Controls:${reset} ${dim}Ctrl+C or right-click the tray icon -> Exit${reset}")
        [Console]::Out.WriteLine("${dim}  ──────────────────────────────────────────────────────────────────────────────${reset}")

        try {
            $ui.DashboardTopRow = [Console]::CursorTop
        }
        catch {
            $ui.DashboardTopRow = 9
        }
    }

    if ($interactiveSession -and (-not $NoTray)) {
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop

            $icons = @{
                Green  = Initialize-TrayStatusIcon -Level 'Green'
                Yellow = Initialize-TrayStatusIcon -Level 'Yellow'
                Red    = Initialize-TrayStatusIcon -Level 'Red'
            }

            $menu = [System.Windows.Forms.ContextMenuStrip]::new()
            $headerItem = [System.Windows.Forms.ToolStripMenuItem]::new("ThermalMonitor v$version ($($Config.HostLabel))")
            $headerItem.Enabled = $false
            [void]$menu.Items.Add($headerItem)

            $statusItem = [System.Windows.Forms.ToolStripMenuItem]::new('Status: starting...')
            $statusItem.Enabled = $false
            [void]$menu.Items.Add($statusItem)

            [void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

            $testItem = [System.Windows.Forms.ToolStripMenuItem]::new('Send test to Telegram')
            $uiRef = $ui
            $testItem.Add_Click({
                $uiRef.TestAlertRequested = $true
            }.GetNewClosure())
            [void]$menu.Items.Add($testItem)

            $logPathCopy = $LogPath
            $openLogItem = [System.Windows.Forms.ToolStripMenuItem]::new('Open log file')
            $openLogItem.Add_Click({
                if (Test-Path -LiteralPath $logPathCopy -PathType Leaf) {
                    Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$logPathCopy`""
                }
            }.GetNewClosure())
            [void]$menu.Items.Add($openLogItem)

            $autostartItem = [System.Windows.Forms.ToolStripMenuItem]::new()
            $autostartItem.Text = if ($ui.AutostartEnabled) { 'Disable Autostart on logon' } else { 'Enable Autostart on logon' }
            $autostartItemCopy = $autostartItem
            $autostartItem.Add_Click({
                $uiRef.AutostartToggleRequested = $true
            }.GetNewClosure())
            [void]$menu.Items.Add($autostartItem)
            $ui.AutostartMenuItem = $autostartItemCopy

            if ($ui.ConsoleWindowHandle -ne [IntPtr]::Zero) {
                $toggleText = if ($ui.ConsoleVisible) { 'Hide console window' } else { 'Show console window' }
                $consoleToggleItem = [System.Windows.Forms.ToolStripMenuItem]::new($toggleText)
                $toggleItemCopy = $consoleToggleItem
                $consoleToggleItem.Add_Click({
                    $newVisible = -not $uiRef.ConsoleVisible
                    $toggled = if ($newVisible) {
                        Show-ConsoleWindow -Handle $uiRef.ConsoleWindowHandle
                    }
                    else {
                        Hide-ConsoleWindow -Handle $uiRef.ConsoleWindowHandle
                    }
                    if ($toggled) {
                        $uiRef.ConsoleVisible = $newVisible
                        $toggleItemCopy.Text = if ($newVisible) { 'Hide console window' } else { 'Show console window' }
                    }
                }.GetNewClosure())
                [void]$menu.Items.Add($consoleToggleItem)
                $ui.ConsoleToggleMenuItem = $consoleToggleItem
            }

            [void]$menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())

            $exitItem = [System.Windows.Forms.ToolStripMenuItem]::new('Exit')
            $exitItem.Add_Click({
                $uiRef.ExitRequested = $true
            }.GetNewClosure())
            [void]$menu.Items.Add($exitItem)

            $notifyIcon = [System.Windows.Forms.NotifyIcon]::new()
            $notifyIcon.Icon = $icons['Green'].Icon
            $notifyIcon.Text = "ThermalMonitor v$version ($($Config.HostLabel))"
            $notifyIcon.ContextMenuStrip = $menu
            $notifyIcon.Visible = $true

            $ui.TrayEnabled = $true
            $ui.NotifyIcon = $notifyIcon
            $ui.ContextMenu = $menu
            $ui.StatusMenuItem = $statusItem
            $ui.IconEntries = $icons
            $ui.CurrentTrayLevel = 'Green'
        }
        catch {
            Write-Warning "System tray icon disabled: $($_.Exception.Message)"
        }
    }

    return $ui
}

function Format-FittedConsoleLine {
    <#
    .SYNOPSIS
        Clips plain text or pads line cleanly to console width without breaking ANSI sequences.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter(Mandatory)]
        [int]$MaxLength
    )

    if ($MaxLength -le 3 -or $Text.Length -le $MaxLength) {
        return $Text
    }
    return ($Text.Substring(0, $MaxLength - 1) + '…')
}

function Format-FittedAnsiConsoleLine {
    <#
    .SYNOPSIS
    Clips an ANSI-colored line to MaxLength visible characters and resets styling.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter(Mandatory)]
        [int]$MaxLength
    )

    if ($MaxLength -le 3 -or [string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $ansiPattern = [regex]::new('\x1B\[[0-9;?]*[ -/]*[@-~]')
    $plainText = $ansiPattern.Replace($Text, '')
    if ($plainText.Length -le $MaxLength) {
        return $Text
    }

    $limit = $MaxLength - 1
    $builder = [System.Text.StringBuilder]::new()
    $visible = 0
    $index = 0
    while ($index -lt $Text.Length -and $visible -lt $limit) {
        if ($Text[$index] -eq [char]27 -and ($index + 1) -lt $Text.Length -and $Text[$index + 1] -eq '[') {
            $end = $index + 2
            while ($end -lt $Text.Length -and -not ($Text[$end] -ge [char]64 -and $Text[$end] -le [char]126)) {
                $end++
            }
            if ($end -lt $Text.Length) {
                [void]$builder.Append($Text.Substring($index, $end - $index + 1))
                $index = $end + 1
                continue
            }
        }
        [void]$builder.Append($Text[$index])
        $visible++
        $index++
    }
    [void]$builder.Append('…')
    [void]$builder.Append("$([char]27)[0m")
    return $builder.ToString()
}

function Sync-ConsoleTrayUI {
    <#
    .SYNOPSIS
        Refreshes the real-time console temperature table and updates the tray icon color/tooltip.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$UiState,

        [Parameter(Mandatory)]
        [SensorProbeResult]$Probe,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [MonitorStateFile]$State,

        [Parameter(Mandatory)]
        [bool]$IsDegraded,

        [Parameter()]
        [AllowEmptyString()]
        [string]$DiagnosticDetail = ''
    )

    $summary = Get-ThermalHealthSummary -Readings $Probe.Readings -Config $Config -State $State -IsDegraded $IsDegraded
    $level = $summary.OverallLevel
    $nowLocal = [datetimeoffset]::Now
    $uptime = $nowLocal - $UiState.StartedAt
    $uptimeText = '{0:00}:{1:00}:{2:00}' -f [int]$uptime.TotalHours, $uptime.Minutes, $uptime.Seconds

    if ($UiState.TrayEnabled -and $null -ne $UiState.NotifyIcon) {
        if ($UiState.CurrentTrayLevel -ne $level -and $UiState.IconEntries.ContainsKey($level)) {
            $UiState.NotifyIcon.Icon = $UiState.IconEntries[$level].Icon
            $UiState.CurrentTrayLevel = $level
        }

        $levelText = switch ($level) {
            'Red'    { 'OVERHEAT' }
            'Yellow' { 'ELEVATED' }
            default  { 'NORMAL' }
        }

        $tooltip = if ($null -ne $summary.HottestRow) {
            $hot = $summary.HottestRow
            "ThermalMonitor [$levelText] $($hot.ValueC)°C ($($hot.SensorName))"
        }
        elseif ($IsDegraded) {
            "ThermalMonitor [$levelText] No CPU/GPU sensors"
        }
        else {
            "ThermalMonitor [$levelText] Sensors: $($summary.SensorCount)"
        }

        if ($tooltip.Length -gt 120) {
            $tooltip = $tooltip.Substring(0, 117) + '...'
        }
        $UiState.NotifyIcon.Text = $tooltip

        if ($null -ne $UiState.StatusMenuItem) {
            $menuText = if ($null -ne $summary.HottestRow) {
                "Status: $levelText | Max: $($summary.HottestRow.ValueC) °C ($($summary.HottestRow.SensorName))"
            }
            else {
                "Status: $levelText | Sensors: $($summary.SensorCount)"
            }
            $UiState.StatusMenuItem.Text = $menuText
        }
    }

    if (-not $UiState.ConsoleInteractive) {
        return
    }

    $esc = [char]27
    $reset = "$esc[0m"
    $dim = "$esc[90m"
    $bold = "$esc[1m"
    $green = "$esc[92m"
    $yellow = "$esc[93m"
    $red = "$esc[91m"
    $cyan = "$esc[96m"

    $badgeColor = switch ($level) {
        'Red'    { $red }
        'Yellow' { $yellow }
        default  { $green }
    }
    $badgeText = switch ($level) {
        'Red'    { 'OVERHEAT' }
        'Yellow' { 'WARNING' }
        default  { 'NORMAL' }
    }
    $adminText = if ($Probe.IsAdministrator) { "${green}Admin OK${reset}" } else { "${yellow}No Admin rights${reset}" }

    $consoleWidth = 100
    $consoleHeight = 30
    try {
        if ([Console]::WindowWidth -gt 0) {
            $consoleWidth = [Console]::WindowWidth
        }
        if ([Console]::WindowHeight -gt 0) {
            $consoleHeight = [Console]::WindowHeight
        }
    }
    catch {
        Write-Verbose "Unable to read console dimensions: $($_.Exception.Message)"
    }
    $winWidth = if ($consoleWidth -gt 40) { $consoleWidth } else { 100 }
    $availableRows = [Math]::Max(1, $consoleHeight - [Math]::Max(0, [int]$UiState.DashboardTopRow))
    $maxSensorRows = [Math]::Max(0, $availableRows - 7)

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("  ${bold}State:${reset} ${badgeColor}[$badgeText]${reset}  ${dim}|${reset}  ${cyan}$($nowLocal.ToString('HH:mm:ss'))${reset}  ${dim}|  Uptime: $uptimeText  |  Sensors: $($summary.SensorCount)  |${reset}  $adminText")

    if ($IsDegraded -and -not [string]::IsNullOrWhiteSpace($DiagnosticDetail)) {
        $clippedDiag = Format-FittedConsoleLine -Text $DiagnosticDetail -MaxLength ($winWidth - 18)
        $lines.Add("  ${yellow}Diagnostics:${reset} $clippedDiag")
    }
    else {
        $clippedEvent = Format-FittedConsoleLine -Text $UiState.LastEventSummary -MaxLength ($winWidth - 14)
        $lines.Add("  ${dim}Event:${reset} $clippedEvent")
    }

    $lines.Add('')
    $lines.Add(("  {0,-36} {1,-8} {2,8} {3,8} {4,8} {5,-10} {6}" -f 'Sensor', 'Type', 'Cur.°C', 'Peak°C', 'Limit', 'Status', 'Source'))
    $lines.Add("  ${dim}$('-' * [Math]::Min(96, $winWidth - 4))${reset}")

    $summaryRows = @($summary.Rows)
    if ($summaryRows.Count -eq 0) {
        if ($maxSensorRows -gt 0) {
            $lines.Add(" ${yellow}No valid temperature sensors available.${reset}")
        }
    }
    else {
        $visibleRowCount = [Math]::Min($summaryRows.Count, $maxSensorRows)
        if ($summaryRows.Count -gt $maxSensorRows -and $maxSensorRows -gt 0) {
            $visibleRowCount = $maxSensorRows - 1
        }
        for ($sensorIndex = 0; $sensorIndex -lt $visibleRowCount; $sensorIndex++) {
            $row = $summaryRows[$sensorIndex]
            $rowColor = switch ($row.Level) {
                'Red' { $red }
                'Yellow' { $yellow }
                'Disabled' { $dim }
                default { $green }
            }
            $nameDisplay = Format-FittedConsoleLine -Text $row.SensorName -MaxLength 35
            $threshText = if ([double]::IsNaN($row.AlertThresholdC)) { ' -' } else { '{0,6:0.0}°' -f $row.AlertThresholdC }
            $formatted = ' {0,-36} {1,-8} {2,7:0.0}° {3,7:0.0}° {4,8} {5,-10} {6}' -f `
                $nameDisplay, $row.Category, $row.ValueC, $row.PeakC, $threshText, $row.Status, $row.Source
            $lines.Add("${rowColor}${formatted}${reset}")
        }
        $hiddenRowCount = $summaryRows.Count - $visibleRowCount
        if ($hiddenRowCount -gt 0 -and $maxSensorRows -gt 0) {
            $lines.Add(" ${dim}... +$hiddenRowCount more sensor(s) (window too short)${reset}")
        }
    }

    $lines.Add('')
    $lines.Add("  ${dim}Tray indicator: ${green}● Normal${dim} | ${yellow}● Elevated (>=limit-10°C)${dim} | ${red}● Overheat (>limit)${reset}")

    while ($lines.Count -gt $availableRows) {
        $lines.RemoveAt($lines.Count - 1)
    }

    try {
        $bufferHeight = [Console]::BufferHeight
        $bufferWidth = [Math]::Max(1, [Console]::BufferWidth)
        $renderWidth = [Math]::Max(1, [Math]::Min($consoleWidth, $bufferWidth) - 1)
        $targetTop = [Math]::Max(0, [Math]::Min([int]$UiState.DashboardTopRow, $bufferHeight - 1))
        $availableRenderRows = [Math]::Min($lines.Count, [Math]::Max(0, $bufferHeight - $targetTop))
        $clearLine = "$esc[K"
        for ($renderIndex = 0; $renderIndex -lt $availableRenderRows; $renderIndex++) {
            $rowNumber = $targetTop + $renderIndex
            $lineText = Format-FittedAnsiConsoleLine -Text $lines[$renderIndex] -MaxLength $renderWidth
            [Console]::SetCursorPosition(0, $rowNumber)
            [Console]::Out.Write("$lineText$clearLine")
        }
        [Console]::Out.Write("$esc[0J")
    }
    catch {
        Write-Verbose "Console dashboard render skipped: $($_.Exception.Message)"
    }
}

function Show-TrayBalloon {
    <#
    .SYNOPSIS
        Displays a system tray balloon notification when tray UI is enabled.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$UiState,

        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string]$Text,

        [Parameter()]
        [ValidateSet('Info', 'Warning', 'Error')]
        [string]$IconType = 'Info'
    )

    if (-not $UiState.TrayEnabled -or $null -eq $UiState.NotifyIcon) {
        return
    }

    try {
        $tipIcon = [System.Windows.Forms.ToolTipIcon]$IconType
        $UiState.NotifyIcon.ShowBalloonTip(4000, $Title, $Text, $tipIcon)
    }
    catch {
        Write-Verbose "Balloon tip failed: $($_.Exception.Message)"
    }
}

function Wait-ConsoleTrayInterval {
    <#
    .SYNOPSIS
        Waits for PollIntervalSeconds while pumping WinForms tray events and checking for exit or test requests.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [psobject]$UiState,

        [Parameter(Mandatory)]
        [int]$Seconds
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $targetMs = [Math]::Max(100, $Seconds * 1000)

    while ($sw.ElapsedMilliseconds -lt $targetMs) {
        if ($UiState.ExitRequested) {
            return $false
        }
        if ($UiState.TestAlertRequested) {
            return $true
        }
        if ($UiState.AutostartToggleRequested) {
            return $true
        }
        if ($UiState.TrayEnabled) {
            [System.Windows.Forms.Application]::DoEvents()
            [System.Threading.Thread]::Sleep(100)
        }
        else {
            $remainingMs = [int]($targetMs - $sw.ElapsedMilliseconds)
            [System.Threading.Thread]::Sleep([Math]::Min(250, [Math]::Max(50, $remainingMs)))
        }
    }

    return (-not $UiState.ExitRequested)
}

function Close-ConsoleTrayUI {
    <#
    .SYNOPSIS
        Disposes the tray NotifyIcon, native GDI icon handles, and restores the console cursor.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter()]
        [psobject]$UiState
    )

    if ($null -eq $UiState) {
        return
    }

    if ($null -ne $UiState.NotifyIcon) {
        try {
            $UiState.NotifyIcon.Visible = $false
            $UiState.NotifyIcon.Dispose()
        }
        catch {
            Write-Verbose "NotifyIcon dispose error: $($_.Exception.Message)"
        }
        $UiState.NotifyIcon = $null
    }

    if ($null -ne $UiState.ContextMenu) {
        try {
            $UiState.ContextMenu.Dispose()
        }
        catch {
            Write-Verbose "ContextMenu dispose error: $($_.Exception.Message)"
        }
        $UiState.ContextMenu = $null
    }

    if ($null -ne $UiState.IconEntries) {
        foreach ($entry in $UiState.IconEntries.Values) {
            if ($null -ne $entry.Icon) {
                try { $entry.Icon.Dispose() } catch { Write-Verbose $_.Exception.Message }
            }
            if ($null -ne $entry.Handle -and $entry.Handle -ne [IntPtr]::Zero -and ('ThermalMonitor.NativeIconHelper' -as [type])) {
                try { [void][ThermalMonitor.NativeIconHelper]::DestroyIcon($entry.Handle) } catch { Write-Verbose $_.Exception.Message }
            }
        }
        $UiState.IconEntries = @{}
    }

    if ($UiState.ConsoleInteractive) {
        $esc = [char]27
        try {
            [Console]::Out.Write("$esc[?25h$esc[?1049l")
        }
        catch {
            Write-Verbose "Console cursor/screen restore skipped: $($_.Exception.Message)"
        }
    }
}
