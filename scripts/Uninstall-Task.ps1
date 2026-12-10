#Requires -Version 7.4
<#
.SYNOPSIS
    Unregisters the ThermalMonitor-LPKV-MSI-LAPTOP scheduled task.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'ThermalMonitor-LPKV-MSI-LAPTOP'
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

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -eq $existingTask) {
    Write-Output "Scheduled task '$TaskName' is not registered. Nothing to uninstall."
    return
}

$isElevated = Test-IsCurrentProcessElevated
if (-not $isElevated) {
    Write-Warning 'Current process is not running as Administrator. Unregistering this task requires an elevated PowerShell session.'
}

if ($PSCmdlet.ShouldProcess($TaskName, 'Unregister Windows Scheduled Task')) {
    if (-not $isElevated) {
        throw [System.UnauthorizedAccessException]::new(
            "Administrator privileges are required to unregister scheduled task '$TaskName'. Re-run from an elevated PowerShell 7 prompt."
        )
    }

    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Output "Scheduled task '$TaskName' unregistered successfully."
}
