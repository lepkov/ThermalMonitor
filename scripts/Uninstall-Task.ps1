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

if ($PSCmdlet.ShouldProcess($TaskName, 'Unregister Windows Scheduled Task')) {
    throw [System.NotImplementedException]::new('Uninstall-Task.ps1 is a skeleton stub; implement in TaskScheduler slice.')
}
