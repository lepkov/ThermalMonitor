#Requires -Version 7.4
Set-StrictMode -Version Latest

if (-not ('MonitorConfig' -as [type])) {
    . (Join-Path $PSScriptRoot 'Contracts.ps1')
}

function Format-Iso8601Utc {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [datetimeoffset]$Value
    )

    return $Value.ToUniversalTime().UtcDateTime.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Test-JsonIntegerType {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return $false
    }
    return ($Value -is [byte]) -or ($Value -is [int16]) -or ($Value -is [int32]) -or ($Value -is [int64])
}

function Test-JsonNumberType {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return $false
    }
    if ((Test-JsonIntegerType -Value $Value) -or ($Value -is [decimal]) -or ($Value -is [single]) -or ($Value -is [double])) {
        $d = [double]$Value
        return (-not [double]::IsNaN($d)) -and (-not [double]::IsInfinity($d))
    }
    return $false
}

function Get-RequiredJsonPropertyValue {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Object,

        [Parameter(Mandatory)]
        [string]$PropertyName,

        [Parameter(Mandatory)]
        [string]$Context
    )

    $prop = $Object.PSObject.Properties[$PropertyName]
    if ($null -eq $prop) {
        throw [System.InvalidDataException]::new("State JSON validation error at ${Context}: missing required property '$PropertyName'.")
    }
    return $prop.Value
}

function Test-AllowedJsonProperty {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Object,

        [Parameter(Mandatory)]
        [string[]]$AllowedProperties,

        [Parameter(Mandatory)]
        [string]$Context
    )

    foreach ($prop in $Object.PSObject.Properties) {
        if ($AllowedProperties -cnotcontains $prop.Name) {
            throw [System.InvalidDataException]::new("State JSON validation error at ${Context}: unexpected property '$($prop.Name)'.")
        }
    }
}

function ConvertTo-StrictNonEmptyString {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [string]$FieldName
    )

    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) {
        throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' must be a non-empty string.")
    }
    return [string]$Value
}

function ConvertTo-StrictDouble {
    [CmdletBinding()]
    [OutputType([double])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [string]$FieldName
    )

    if (-not (Test-JsonNumberType -Value $Value)) {
        throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' must be a finite JSON number.")
    }
    return [double]$Value
}

function ConvertTo-StrictNonNegativeInt {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [string]$FieldName
    )

    if (-not (Test-JsonIntegerType -Value $Value)) {
        throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' must be an integer.")
    }
    $longVal = [int64]$Value
    if ($longVal -lt 0 -or $longVal -gt [int]::MaxValue) {
        throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' must be between 0 and $([int]::MaxValue).")
    }
    return [int]$longVal
}

function ConvertTo-StrictDateTimeOffset {
    [CmdletBinding()]
    [OutputType([datetimeoffset])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [string]$FieldName
    )

    if ($Value -is [datetimeoffset]) {
        return [datetimeoffset]$Value
    }
    if ($Value -is [datetime]) {
        $dt = [datetime]$Value
        if ($dt.Kind -eq [System.DateTimeKind]::Unspecified) {
            return [datetimeoffset]::new($dt, [timespan]::Zero)
        }
        return [datetimeoffset]::new($dt)
    }
    if ($Value -is [string] -and -not [string]::IsNullOrWhiteSpace($Value)) {
        [datetimeoffset]$parsed = [datetimeoffset]::MinValue
        if ([datetimeoffset]::TryParse($Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
            return $parsed
        }
    }

    throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' must be a valid ISO 8601 date-time.")
}

function ConvertTo-NullableStrictDateTimeOffset {
    [CmdletBinding()]
    [OutputType([Nullable[datetimeoffset]])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Object,

        [Parameter(Mandatory)]
        [string]$PropertyName,

        [Parameter(Mandatory)]
        [string]$Context
    )

    $prop = $Object.PSObject.Properties[$PropertyName]
    if ($null -eq $prop -or $null -eq $prop.Value) {
        return $null
    }
    return [Nullable[datetimeoffset]](ConvertTo-StrictDateTimeOffset -Value $prop.Value -FieldName "$Context.$PropertyName")
}

function ConvertTo-StrictEnum {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [type]$EnumType,

        [Parameter(Mandatory)]
        [string]$FieldName
    )

    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) {
        throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' must be a valid $($EnumType.Name) enum string.")
    }

    [string]$rawStr = [string]$Value
    $allowedNames = [Enum]::GetNames($EnumType)
    if ($allowedNames -cnotcontains $rawStr) {
        throw [System.InvalidDataException]::new("State JSON validation error: '$FieldName' value '$rawStr' is not in [$($allowedNames -join ', ')].")
    }

    return [Enum]::Parse($EnumType, $rawStr, $false)
}

function ConvertTo-SensorStateFromJson {
    [CmdletBinding()]
    [OutputType([SensorState])]
    param(
        [Parameter(Mandatory)]
        [string]$Key,

        [Parameter()]
        [AllowNull()]
        [object]$RawSensor
    )

    $context = "sensors['$Key']"
    if ($null -eq $RawSensor -or $RawSensor -isnot [psobject] -or $RawSensor -is [System.Collections.IList]) {
        throw [System.InvalidDataException]::new("State JSON validation error at ${context}: sensor entry must be a JSON object.")
    }

    $allowedProps = @(
        'sensorKey',
        'displayName',
        'category',
        'phase',
        'alertThresholdC',
        'recoveryThresholdC',
        'alertStartedAt',
        'lastAlertAt',
        'peakTempC',
        'lastNotifiedPeakC',
        'lastValueC',
        'recoveryStreak',
        'repeatCount',
        'cooldownUntil'
    )
    Test-AllowedJsonProperty -Object $RawSensor -AllowedProperties $allowedProps -Context $context

    $sensorKey = ConvertTo-StrictNonEmptyString -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'sensorKey' -Context $context) -FieldName "$context.sensorKey"
    if ($sensorKey -ne $Key) {
        throw [System.InvalidDataException]::new("State JSON validation error at ${context}: sensorKey '$sensorKey' does not match map key '$Key'.")
    }

    $state = [SensorState]::new()
    $state.SensorKey = $sensorKey
    $state.DisplayName = ConvertTo-StrictNonEmptyString -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'displayName' -Context $context) -FieldName "$context.displayName"
    $state.Category = [SensorCategory](ConvertTo-StrictEnum -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'category' -Context $context) -EnumType ([SensorCategory]) -FieldName "$context.category")
    $state.Phase = [SensorAlertPhase](ConvertTo-StrictEnum -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'phase' -Context $context) -EnumType ([SensorAlertPhase]) -FieldName "$context.phase")
    $state.AlertThresholdC = ConvertTo-StrictDouble -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'alertThresholdC' -Context $context) -FieldName "$context.alertThresholdC"
    $state.RecoveryThresholdC = ConvertTo-StrictDouble -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'recoveryThresholdC' -Context $context) -FieldName "$context.recoveryThresholdC"
    $state.AlertStartedAt = ConvertTo-NullableStrictDateTimeOffset -Object $RawSensor -PropertyName 'alertStartedAt' -Context $context
    $state.LastAlertAt = ConvertTo-NullableStrictDateTimeOffset -Object $RawSensor -PropertyName 'lastAlertAt' -Context $context
    $state.PeakTempC = ConvertTo-StrictDouble -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'peakTempC' -Context $context) -FieldName "$context.peakTempC"
    $state.LastNotifiedPeakC = ConvertTo-StrictDouble -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'lastNotifiedPeakC' -Context $context) -FieldName "$context.lastNotifiedPeakC"
    $state.LastValueC = ConvertTo-StrictDouble -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'lastValueC' -Context $context) -FieldName "$context.lastValueC"
    $state.RecoveryStreak = ConvertTo-StrictNonNegativeInt -Value (Get-RequiredJsonPropertyValue -Object $RawSensor -PropertyName 'recoveryStreak' -Context $context) -FieldName "$context.recoveryStreak"
    $state.RepeatCount = if ($null -ne $RawSensor.PSObject.Properties['repeatCount']) {
        ConvertTo-StrictNonNegativeInt -Value $RawSensor.repeatCount -FieldName "$context.repeatCount"
    }
    else {
        0
    }
    $state.CooldownUntil = ConvertTo-NullableStrictDateTimeOffset -Object $RawSensor -PropertyName 'cooldownUntil' -Context $context

    return $state
}

function Resolve-SensorThreshold {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [SensorReading]$Reading,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    $baseRule = switch ($Reading.Category) {
        ([SensorCategory]::Cpu) { $Config.Thresholds.Cpu }
        ([SensorCategory]::Gpu) { $Config.Thresholds.Gpu }
        ([SensorCategory]::Storage) { $Config.Thresholds.Storage }
        ([SensorCategory]::Other) { $Config.Thresholds.Other }
        default { throw [System.ArgumentOutOfRangeException]::new('Category', "Unsupported SensorCategory: $($Reading.Category)") }
    }

    if ($null -eq $baseRule) {
        throw [System.InvalidOperationException]::new("Missing threshold configuration for category $($Reading.Category).")
    }

    [double]$alertThresholdC = $baseRule.AlertThresholdC
    [double]$recoveryThresholdC = $baseRule.RecoveryThresholdC
    [bool]$disabled = $false

    if ($null -ne $Config.SensorOverrides) {
        foreach ($override in $Config.SensorOverrides) {
            if ($null -eq $override -or [string]::IsNullOrWhiteSpace($override.IdentifierPattern)) {
                continue
            }
            $matchesIdentifier = (-not [string]::IsNullOrEmpty($Reading.SensorIdentifier)) -and ($Reading.SensorIdentifier -match $override.IdentifierPattern)
            $matchesKey = (-not [string]::IsNullOrEmpty($Reading.SensorKey)) -and ($Reading.SensorKey -match $override.IdentifierPattern)
            if (-not ($matchesIdentifier -or $matchesKey)) {
                continue
            }

            if ($override.Disabled) {
                $disabled = $true
            }
            if ($null -ne $override.AlertThresholdC) {
                $alertThresholdC = [double]$override.AlertThresholdC
            }
            if ($null -ne $override.RecoveryThresholdC) {
                $recoveryThresholdC = [double]$override.RecoveryThresholdC
            }
        }
    }

    if (-not $disabled -and $recoveryThresholdC -ge $alertThresholdC) {
        throw [System.ArgumentException]::new("Effective recoveryThresholdC ($recoveryThresholdC) must be strictly less than alertThresholdC ($alertThresholdC) for sensor '$($Reading.SensorKey)'.")
    }

    return @{
        Disabled           = $disabled
        AlertThresholdC    = $alertThresholdC
        RecoveryThresholdC = $recoveryThresholdC
    }
}

function ConvertTo-SensorDisplayName {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [SensorReading]$Reading
    )

    if (-not [string]::IsNullOrWhiteSpace($Reading.HardwareName) -and -not [string]::IsNullOrWhiteSpace($Reading.SensorName)) {
        return "$($Reading.HardwareName) / $($Reading.SensorName)"
    }
    if (-not [string]::IsNullOrWhiteSpace($Reading.SensorName)) {
        return $Reading.SensorName
    }
    if (-not [string]::IsNullOrWhiteSpace($Reading.HardwareName)) {
        return $Reading.HardwareName
    }
    return $Reading.SensorKey
}

function Get-AlertDuration {
    [CmdletBinding()]
    [OutputType([timespan])]
    param(
        [Parameter()]
        [Nullable[datetimeoffset]]$AlertStartedAt,

        [Parameter(Mandatory)]
        [datetimeoffset]$Now
    )

    if ($null -eq $AlertStartedAt) {
        return [timespan]::Zero
    }
    $span = $Now - [datetimeoffset]$AlertStartedAt
    if ($span -lt [timespan]::Zero) {
        return [timespan]::Zero
    }
    return $span
}

function ConvertTo-AlertActionItem {
    [CmdletBinding()]
    [OutputType([AlertAction])]
    param(
        [Parameter(Mandatory)]
        [AlertEventType]$EventType,

        [Parameter(Mandatory)]
        [SensorState]$SensorState,

        [Parameter(Mandatory)]
        [double]$CurrentTempC,

        [Parameter(Mandatory)]
        [double]$PeakTempC,

        [Parameter(Mandatory)]
        [double]$ThresholdC,

        [Parameter(Mandatory)]
        [timespan]$Duration,

        [Parameter(Mandatory)]
        [datetimeoffset]$Timestamp
    )

    $action = [AlertAction]::new()
    $action.EventType = $EventType
    $action.SensorKey = $SensorState.SensorKey
    $action.DisplayName = $SensorState.DisplayName
    $action.Category = $SensorState.Category
    $action.CurrentTempC = $CurrentTempC
    $action.PeakTempC = $PeakTempC
    $action.ThresholdC = $ThresholdC
    $action.Duration = $Duration
    $action.Timestamp = $Timestamp
    $action.DiagnosticDetail = ''
    return $action
}

function Initialize-AlertEngineState {
    <#
    .SYNOPSIS
        Creates an empty MonitorStateFile bound to the configured host label.
    #>
    [CmdletBinding()]
    [OutputType([MonitorStateFile])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    if ([string]::IsNullOrWhiteSpace($Config.HostLabel)) {
        throw [System.ArgumentException]::new('Config.HostLabel must be a non-empty string.')
    }

    $state = [MonitorStateFile]::new()
    $state.SchemaVersion = 1
    $state.HostLabel = $Config.HostLabel
    $state.UpdatedAt = [datetimeoffset]::UtcNow
    $state.Sensors = @{}
    return $state
}

function Import-AlertEngineState {
    <#
    .SYNOPSIS
        Loads persisted sensor alert states from state/thermal-state.json or returns a fresh MonitorStateFile if absent.
    #>
    [CmdletBinding()]
    [OutputType([MonitorStateFile])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$StatePath,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    if (Test-Path -LiteralPath $StatePath -PathType Container) {
        throw [System.IO.IOException]::new("StatePath points to a directory instead of a file: $StatePath")
    }

    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        return Initialize-AlertEngineState -Config $Config
    }

    $rawJson = Get-Content -LiteralPath $StatePath -Raw -Encoding utf8 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($rawJson)) {
        throw [System.InvalidDataException]::new("State file '$StatePath' is empty or whitespace.")
    }

    $raw = $rawJson | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $raw -or $raw -isnot [psobject] -or $raw -is [System.Collections.IList]) {
        throw [System.InvalidDataException]::new("State file '$StatePath' must contain a top-level JSON object.")
    }

    Test-AllowedJsonProperty -Object $raw -AllowedProperties @('schemaVersion', 'hostLabel', 'updatedAt', 'sensors') -Context 'root'

    $rawSchemaVersion = Get-RequiredJsonPropertyValue -Object $raw -PropertyName 'schemaVersion' -Context 'root'
    if (-not (Test-JsonIntegerType -Value $rawSchemaVersion) -or [int64]$rawSchemaVersion -ne 1) {
        throw [System.InvalidDataException]::new("Unsupported state schemaVersion '$rawSchemaVersion' in '$StatePath'; expected 1.")
    }

    $hostLabel = ConvertTo-StrictNonEmptyString -Value (Get-RequiredJsonPropertyValue -Object $raw -PropertyName 'hostLabel' -Context 'root') -FieldName 'root.hostLabel'
    $updatedAt = ConvertTo-StrictDateTimeOffset -Value (Get-RequiredJsonPropertyValue -Object $raw -PropertyName 'updatedAt' -Context 'root') -FieldName 'root.updatedAt'
    $rawSensors = Get-RequiredJsonPropertyValue -Object $raw -PropertyName 'sensors' -Context 'root'

    if ($null -eq $rawSensors -or $rawSensors -isnot [psobject] -or $rawSensors -is [System.Collections.IList]) {
        throw [System.InvalidDataException]::new("State JSON validation error at root.sensors: must be a JSON object.")
    }

    $sensors = @{}
    foreach ($prop in $rawSensors.PSObject.Properties) {
        if ([string]::IsNullOrWhiteSpace($prop.Name)) {
            throw [System.InvalidDataException]::new('State JSON validation error at root.sensors: sensor key cannot be empty.')
        }
        $sensors[$prop.Name] = ConvertTo-SensorStateFromJson -Key $prop.Name -RawSensor $prop.Value
    }

    $state = [MonitorStateFile]::new()
    $state.SchemaVersion = 1
    $state.HostLabel = $hostLabel
    $state.UpdatedAt = $updatedAt
    $state.Sensors = $sensors
    return $state
}

function Export-AlertEngineState {
    <#
    .SYNOPSIS
        Atomically writes MonitorStateFile via temp file + rename to state/thermal-state.json.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [MonitorStateFile]$State,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$StatePath
    )

    if ($State.SchemaVersion -ne 1) {
        throw [System.InvalidDataException]::new("Cannot export MonitorStateFile with unsupported SchemaVersion $($State.SchemaVersion).")
    }
    if ([string]::IsNullOrWhiteSpace($State.HostLabel)) {
        throw [System.ArgumentException]::new('MonitorStateFile.HostLabel must be non-empty before export.')
    }

    $fullStatePath = [System.IO.Path]::GetFullPath($StatePath)
    $parentDir = [System.IO.Path]::GetDirectoryName($fullStatePath)
    if ([string]::IsNullOrWhiteSpace($parentDir)) {
        throw [System.ArgumentException]::new("Could not determine parent directory for StatePath: $StatePath")
    }

    if (-not (Test-Path -LiteralPath $parentDir -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $parentDir -Force -ErrorAction Stop
    }

    $State.UpdatedAt = [datetimeoffset]::UtcNow

    $serializedSensors = [ordered]@{}
    if ($null -ne $State.Sensors) {
        $sortedKeys = @($State.Sensors.Keys | Sort-Object)
        foreach ($key in $sortedKeys) {
            [SensorState]$sensor = $State.Sensors[$key]
            if ($null -eq $sensor) {
                continue
            }
            $serializedSensors[[string]$key] = [ordered]@{
                sensorKey          = [string]$sensor.SensorKey
                displayName        = [string]$sensor.DisplayName
                category           = $sensor.Category.ToString()
                phase              = $sensor.Phase.ToString()
                alertThresholdC    = [double]$sensor.AlertThresholdC
                recoveryThresholdC = [double]$sensor.RecoveryThresholdC
                alertStartedAt     = if ($null -ne $sensor.AlertStartedAt) { Format-Iso8601Utc -Value ([datetimeoffset]$sensor.AlertStartedAt) } else { $null }
                lastAlertAt        = if ($null -ne $sensor.LastAlertAt) { Format-Iso8601Utc -Value ([datetimeoffset]$sensor.LastAlertAt) } else { $null }
                peakTempC          = [double]$sensor.PeakTempC
                lastNotifiedPeakC  = [double]$sensor.LastNotifiedPeakC
                lastValueC         = [double]$sensor.LastValueC
                recoveryStreak     = [int]$sensor.RecoveryStreak
                repeatCount        = [int]$sensor.RepeatCount
                cooldownUntil      = if ($null -ne $sensor.CooldownUntil) { Format-Iso8601Utc -Value ([datetimeoffset]$sensor.CooldownUntil) } else { $null }
            }
        }
    }

    $payload = [ordered]@{
        schemaVersion = [int]$State.SchemaVersion
        hostLabel     = [string]$State.HostLabel
        updatedAt     = Format-Iso8601Utc -Value $State.UpdatedAt
        sensors       = $serializedSensors
    }

    $json = $payload | ConvertTo-Json -Depth 10
    $tmpPath = Join-Path $parentDir ('.thermal-state.{0}.{1}.tmp' -f $PID, [guid]::NewGuid().ToString('N'))

    try {
        [System.IO.File]::WriteAllText($tmpPath, $json, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::Move($tmpPath, $fullStatePath, $true)
    }
    catch {
        if (Test-Path -LiteralPath $tmpPath -PathType Leaf) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Invoke-AlertEvaluation {
    <#
    .SYNOPSIS
        Evaluates SensorReading[] against MonitorStateFile and MonitorConfig (hysteresis, antispam, escalation) and emits AlertAction[].
    #>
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

    if ($null -eq $State.Sensors) {
        $State.Sensors = @{}
    }

    $actions = [System.Collections.Generic.List[AlertAction]]::new()
    [bool]$stateChanged = $false

    foreach ($reading in $Readings) {
        if ($null -eq $reading -or [string]::IsNullOrWhiteSpace($reading.SensorKey)) {
            continue
        }

        $threshold = Resolve-SensorThreshold -Reading $reading -Config $Config
        if ([bool]$threshold.Disabled) {
            continue
        }

        [double]$alertThresholdC = [double]$threshold.AlertThresholdC
        [double]$recoveryThresholdC = [double]$threshold.RecoveryThresholdC
        $displayName = ConvertTo-SensorDisplayName -Reading $reading

        [SensorState]$sensorState = $null
        if ($State.Sensors.ContainsKey($reading.SensorKey)) {
            $sensorState = [SensorState]$State.Sensors[$reading.SensorKey]
            if ($sensorState.DisplayName -ne $displayName) {
                $sensorState.DisplayName = $displayName
                $stateChanged = $true
            }
            if ($sensorState.Category -ne $reading.Category) {
                $sensorState.Category = $reading.Category
                $stateChanged = $true
            }
            if ($sensorState.AlertThresholdC -ne $alertThresholdC) {
                $sensorState.AlertThresholdC = $alertThresholdC
                $stateChanged = $true
            }
            if ($sensorState.RecoveryThresholdC -ne $recoveryThresholdC) {
                $sensorState.RecoveryThresholdC = $recoveryThresholdC
                $stateChanged = $true
            }
        }
        else {
            $sensorState = [SensorState]::new()
            $sensorState.SensorKey = $reading.SensorKey
            $sensorState.DisplayName = $displayName
            $sensorState.Category = $reading.Category
            $sensorState.Phase = [SensorAlertPhase]::Normal
            $sensorState.AlertThresholdC = $alertThresholdC
            $sensorState.RecoveryThresholdC = $recoveryThresholdC
            $sensorState.AlertStartedAt = $null
            $sensorState.LastAlertAt = $null
            $sensorState.PeakTempC = $reading.ValueC
            $sensorState.LastNotifiedPeakC = $reading.ValueC
            $sensorState.LastValueC = $reading.ValueC
            $sensorState.RecoveryStreak = 0
            $sensorState.RepeatCount = 0
            $sensorState.CooldownUntil = $null
            $State.Sensors[$reading.SensorKey] = $sensorState
            $stateChanged = $true
        }

        $sensorState.LastValueC = $reading.ValueC
        [bool]$inCooldown = ($null -ne $sensorState.CooldownUntil) -and ($Now -lt [datetimeoffset]$sensorState.CooldownUntil)

        if ($sensorState.Phase -eq [SensorAlertPhase]::Normal) {
            if ($reading.ValueC -gt $alertThresholdC) {
                if ($inCooldown) {
                    if ($reading.ValueC -gt $sensorState.PeakTempC) {
                        $sensorState.PeakTempC = $reading.ValueC
                        $stateChanged = $true
                    }
                    if ($sensorState.RecoveryStreak -ne 0) {
                        $sensorState.RecoveryStreak = 0
                        $stateChanged = $true
                    }
                }
                else {
                    $sensorState.Phase = [SensorAlertPhase]::Alerting
                    $sensorState.AlertStartedAt = $Now
                    $sensorState.LastAlertAt = $Now
                    $sensorState.RepeatCount = 0
                    $sensorState.PeakTempC = $reading.ValueC
                    $sensorState.LastNotifiedPeakC = $reading.ValueC
                    $sensorState.RecoveryStreak = 0
                    $sensorState.CooldownUntil = $null
                    $stateChanged = $true

                    $actions.Add((ConvertTo-AlertActionItem `
                        -EventType ([AlertEventType]::Alert) `
                        -SensorState $sensorState `
                        -CurrentTempC $reading.ValueC `
                        -PeakTempC $sensorState.PeakTempC `
                        -ThresholdC $alertThresholdC `
                        -Duration ([timespan]::Zero) `
                        -Timestamp $Now))
                }
            }
            elseif ((-not $inCooldown) -and ($null -ne $sensorState.CooldownUntil)) {
                $sensorState.CooldownUntil = $null
                $stateChanged = $true
            }
        }
        else {
            if ($reading.ValueC -gt $recoveryThresholdC) {
                if ($sensorState.RecoveryStreak -ne 0) {
                    $sensorState.RecoveryStreak = 0
                    $stateChanged = $true
                }
                if ($reading.ValueC -gt $sensorState.PeakTempC) {
                    $sensorState.PeakTempC = $reading.ValueC
                    $stateChanged = $true
                }

                if (-not $inCooldown) {
                    [bool]$shouldRepeat = $false
                    if ($null -eq $sensorState.LastAlertAt) {
                        $shouldRepeat = $true
                    }
                    else {
                        [double]$elapsedSeconds = ($Now - [datetimeoffset]$sensorState.LastAlertAt).TotalSeconds
                        [double]$tempDelta = $reading.ValueC - $sensorState.LastNotifiedPeakC
                        [double]$effectiveRepeatSeconds = [double][math]::Min(
                            [double]$Config.MaxRepeatIntervalSeconds,
                            [double]$Config.RepeatIntervalSeconds * [math]::Pow([double]$Config.RepeatBackoffFactor, [double][math]::Max(0, $sensorState.RepeatCount - 1)))
                        if ($elapsedSeconds -ge $effectiveRepeatSeconds) {
                            $shouldRepeat = $true
                        }
                        elseif (($tempDelta -ge $Config.EscalationStepC) -and ($elapsedSeconds -ge $Config.EscalationCooldownSeconds)) {
                            $shouldRepeat = $true
                        }
                    }

                    if ($shouldRepeat) {
                        $duration = Get-AlertDuration -AlertStartedAt $sensorState.AlertStartedAt -Now $Now
                        $sensorState.LastAlertAt = $Now
                        $sensorState.LastNotifiedPeakC = $reading.ValueC
                        $sensorState.RepeatCount++
                        $sensorState.CooldownUntil = $null
                        $stateChanged = $true

                        $actions.Add((ConvertTo-AlertActionItem `
                            -EventType ([AlertEventType]::Repeat) `
                            -SensorState $sensorState `
                            -CurrentTempC $reading.ValueC `
                            -PeakTempC $sensorState.PeakTempC `
                            -ThresholdC $alertThresholdC `
                            -Duration $duration `
                            -Timestamp $Now))
                    }
                    elseif ($null -ne $sensorState.CooldownUntil) {
                        $sensorState.CooldownUntil = $null
                        $stateChanged = $true
                    }
                }
            }
            else {
                $sensorState.RecoveryStreak++
                $stateChanged = $true

                if ($sensorState.RecoveryStreak -ge $Config.RecoveryConsecutivePolls) {
                    $duration = Get-AlertDuration -AlertStartedAt $sensorState.AlertStartedAt -Now $Now
                    [double]$finalPeakC = $sensorState.PeakTempC

                    $actions.Add((ConvertTo-AlertActionItem `
                        -EventType ([AlertEventType]::Recovery) `
                        -SensorState $sensorState `
                        -CurrentTempC $reading.ValueC `
                        -PeakTempC $finalPeakC `
                        -ThresholdC $recoveryThresholdC `
                        -Duration $duration `
                        -Timestamp $Now))

                    $sensorState.Phase = [SensorAlertPhase]::Normal
                    $sensorState.AlertStartedAt = $null
                    $sensorState.LastAlertAt = $null
                    $sensorState.RecoveryStreak = 0
                    $sensorState.RepeatCount = 0
                    $sensorState.PeakTempC = $reading.ValueC
                    $sensorState.LastNotifiedPeakC = $reading.ValueC
                    $sensorState.CooldownUntil = $Now.AddSeconds($Config.RepeatIntervalSeconds)
                }
            }
        }
    }

    $result = [AlertEvaluationResult]::new()
    $result.Actions = $actions.ToArray()
    $result.StateChanged = $stateChanged
    return $result
}
