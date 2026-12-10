#Requires -Version 7.4
<#
.SYNOPSIS
    Registers the ThermalMonitor-LPKV-MSI-LAPTOP scheduled task (RunLevel Highest).
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; ScriptPath used upon implementation.')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'ThermalMonitor-LPKV-MSI-LAPTOP',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ScriptPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\ThermalMonitor.ps1')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($PSCmdlet.ShouldProcess($TaskName, 'Register elevated Windows Scheduled Task')) {
    throw [System.NotImplementedException]::new('Install-Task.ps1 is a skeleton stub; implement in TaskScheduler slice.')
}
