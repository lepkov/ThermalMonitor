#Requires -Version 7.4
Set-StrictMode -Version Latest

if (-not ('MonitorConfig' -as [type])) {
    . (Join-Path $PSScriptRoot 'Contracts.ps1')
}

function Initialize-AlertEngineState {
    <#
    .SYNOPSIS
        Creates an empty MonitorStateFile bound to the configured host label.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([MonitorStateFile])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    throw [System.NotImplementedException]::new('Initialize-AlertEngineState is a skeleton stub; implement in AlertEngine slice.')
}

function Import-AlertEngineState {
    <#
    .SYNOPSIS
        Loads persisted sensor alert states from state/thermal-state.json or returns a fresh MonitorStateFile if absent.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([MonitorStateFile])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$StatePath,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    throw [System.NotImplementedException]::new('Import-AlertEngineState is a skeleton stub; implement in AlertEngine slice.')
}

function Export-AlertEngineState {
    <#
    .SYNOPSIS
        Atomically writes MonitorStateFile via temp file + rename to state/thermal-state.json.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [MonitorStateFile]$State,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$StatePath
    )

    throw [System.NotImplementedException]::new('Export-AlertEngineState is a skeleton stub; implement in AlertEngine slice.')
}

function Invoke-AlertEvaluation {
    <#
    .SYNOPSIS
        Evaluates SensorReading[] against MonitorStateFile and MonitorConfig (hysteresis, antispam, escalation) and emits AlertAction[].
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([AlertEvaluationResult])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [SensorReading[]]$Readings,

        [Parameter(Mandatory)]
        [MonitorStateFile]$State,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter()]
        [datetimeoffset]$Now = [datetimeoffset]::UtcNow
    )

    throw [System.NotImplementedException]::new('Invoke-AlertEvaluation is a skeleton stub; implement in AlertEngine slice.')
}
