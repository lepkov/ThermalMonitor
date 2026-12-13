#Requires -Version 7.4
<#
.SYNOPSIS
    Registers the ThermalMonitor-LPKV-MSI-LAPTOP scheduled task (RunLevel Highest).
.DESCRIPTION
    Configures a Windows Scheduled Task for the current interactive user at
    logon, with Highest run level so LibreHardwareMonitorLib.dll can access
    the Windows kernel driver (MSR, SuperIO/EC, NVMe SMART). The task launches
    pwsh with -WindowStyle Hidden, so no console window is owned by the app;
    the tray icon lives in the interactive session (a SYSTEM/session-0 task
    cannot show one). Close-button safety for visible consoles is handled
    in src\ConsoleTrayUI.ps1.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'ThermalMonitor-LPKV-MSI-LAPTOP',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ScriptPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\ThermalMonitor.ps1'),

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config\monitor.config.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-IsCurrentProcessElevated {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Resolve-PwshExecutablePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Prefer a system-wide PowerShell 7 MSI install when present; otherwise
    # resolve the pwsh executable for the interactive user task.
    $programFilesPwsh = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    if (Test-Path -LiteralPath $programFilesPwsh -PathType Leaf) {
        return $programFilesPwsh
    }

    $commandSource = (Get-Command -Name 'pwsh' -ErrorAction Stop).Source
    $isWindowsAppsAlias = $commandSource -like '*\AppData\Local\Microsoft\WindowsApps\*'

    if ($isWindowsAppsAlias) {
        # For Store/MSIX PowerShell 7 installs, $PSHOME\pwsh.exe resolves to
        # C:\Program Files\WindowsApps\Microsoft.PowerShell_...\pwsh.exe, which
        # grants SYSTEM FullControl and avoids the per-user AppExecutionAlias.
        # Note: re-run Install-Task.ps1 if a Store update changes the versioned folder.
        $psHomePwsh = Join-Path $PSHOME 'pwsh.exe'
        if (Test-Path -LiteralPath $psHomePwsh -PathType Leaf) {
            return $psHomePwsh
        }
    }

    return $commandSource
}

if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
    throw [System.IO.FileNotFoundException]::new("ThermalMonitor script not found: '$ScriptPath'", $ScriptPath)
}
if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    throw [System.IO.FileNotFoundException]::new("Monitor config file not found: '$ConfigPath'", $ConfigPath)
}

$resolvedScriptPath = (Resolve-Path -LiteralPath $ScriptPath -ErrorAction Stop).Path
$resolvedConfigPath = (Resolve-Path -LiteralPath $ConfigPath -ErrorAction Stop).Path
$repoRoot = (Resolve-Path -LiteralPath (Split-Path $PSScriptRoot -Parent) -ErrorAction Stop).Path
$pwshPath = Resolve-PwshExecutablePath

$argumentList = @(
    '-NoLogo'
    '-NoProfile'
    '-NonInteractive'
    '-WindowStyle Hidden'
    '-ExecutionPolicy Bypass'
    "-File `"$resolvedScriptPath`""
    '-Mode Watch'
    "-ConfigPath `"$resolvedConfigPath`""
) -join ' '

$action = New-ScheduledTaskAction `
    -Execute $pwshPath `
    -Argument $argumentList `
    -WorkingDirectory $repoRoot

$currentUserId = "$env:USERDOMAIN\$env:USERNAME"
$triggers = @(
    (New-ScheduledTaskTrigger -AtLogOn -User $currentUserId)
)

# Interactive user principal with Highest run level: elevated access to the
# LHM kernel driver, .env and the local WinGet LibreHardwareMonitorLib.dll
# path, in the session where the tray icon can actually be seen. An
# AtStartup/SYSTEM task would run in session 0 with no visible tray.
$principal = New-ScheduledTaskPrincipal `
    -UserId $currentUserId `
    -LogonType Interactive `
    -RunLevel Highest

$settings = New-ScheduledTaskSettingsSet `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 5 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable

$isElevated = Test-IsCurrentProcessElevated
if (-not $isElevated) {
    Write-Warning 'Current process is not running as Administrator. Registering this task requires an elevated PowerShell session.'
}

$targetDescription = "Task '$TaskName' ($pwshPath $argumentList)"
if ($PSCmdlet.ShouldProcess($targetDescription, 'Register elevated Windows Scheduled Task')) {
    if (-not $isElevated) {
        throw [System.UnauthorizedAccessException]::new(
            "Administrator privileges are required to register scheduled task '$TaskName'. Re-run from an elevated PowerShell 7 prompt."
        )
    }

    $null = Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $action `
        -Trigger $triggers `
        -Principal $principal `
        -Settings $settings `
        -Description 'Autonomous LibreHardwareMonitor thermal monitoring and Telegram alerting for LPKV-MSI-LAPTOP (interactive logon, hidden window).' `
        -Force

    Write-Output "Scheduled task '$TaskName' registered successfully (Principal: $currentUserId, RunLevel: Highest, Trigger: AtLogOn, Pwsh: $pwshPath)."
}
