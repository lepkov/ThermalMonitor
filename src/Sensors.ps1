#Requires -Version 7.4
Set-StrictMode -Version Latest

if (-not ('MonitorConfig' -as [type])) {
    . (Join-Path $PSScriptRoot 'Contracts.ps1')
}

function Test-IsAdministrator {
    <#
    .SYNOPSIS
        Returns $true when the current process runs with elevated Windows administrator privileges.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    throw [System.NotImplementedException]::new('Test-IsAdministrator is a skeleton stub; implement in Sensors slice.')
}

function Resolve-SensorCategory {
    <#
    .SYNOPSIS
        Maps a LibreHardwareMonitor HardwareType string to SensorCategory (Cpu, Gpu, Storage, Other).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([SensorCategory])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$HardwareType
    )

    throw [System.NotImplementedException]::new('Resolve-SensorCategory is a skeleton stub; implement in Sensors slice.')
}

function Initialize-SensorProvider {
    <#
    .SYNOPSIS
        Loads LibreHardwareMonitorLib.dll and opens a long-lived Computer sensor provider handle.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([psobject])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    throw [System.NotImplementedException]::new('Initialize-SensorProvider is a skeleton stub; implement in Sensors slice.')
}

function Read-TemperatureSensorBatch {
    <#
    .SYNOPSIS
        Polls temperature sensors from the active provider, applies validity bounds, exclude patterns, and optional nvidia-smi fallback.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([SensorProbeResult])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Provider,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    throw [System.NotImplementedException]::new('Read-TemperatureSensorBatch is a skeleton stub; implement in Sensors slice.')
}

function Close-SensorProvider {
    <#
    .SYNOPSIS
        Safely closes the LibreHardwareMonitor Computer handle and releases kernel driver resources.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter()]
        [psobject]$Provider
    )

    throw [System.NotImplementedException]::new('Close-SensorProvider is a skeleton stub; implement in Sensors slice.')
}
