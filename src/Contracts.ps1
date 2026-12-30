#Requires -Version 7.4
Set-StrictMode -Version Latest

enum MonitorMode {
    Watch
    Once
    TestAlert
}

enum SensorCategory {
    Cpu
    Gpu
    Storage
    Other
}

enum AlertEventType {
    Alert
    Repeat
    Recovery
    Diagnostic
}

enum SensorAlertPhase {
    Normal
    Alerting
}

class SensorReading {
    [string]$SensorKey
    [string]$HardwareName
    [string]$HardwareIdentifier
    [string]$HardwareType
    [string]$SensorName
    [string]$SensorIdentifier
    [SensorCategory]$Category
    [double]$ValueC
    [datetimeoffset]$Timestamp
    [string]$Source
}

class ThresholdRule {
    [double]$AlertThresholdC
    [double]$RecoveryThresholdC
}

class SensorOverride {
    [string]$IdentifierPattern
    [Nullable[double]]$AlertThresholdC
    [Nullable[double]]$RecoveryThresholdC
    [bool]$Disabled
}

class CategoryThresholdsConfig {
    [ThresholdRule]$Cpu
    [ThresholdRule]$Gpu
    [ThresholdRule]$Storage
    [ThresholdRule]$Other
}

class TelegramConfig {
    [string]$ApiBaseUrl
    [string]$ChatId
    [Nullable[int]]$ThreadId
    [int]$TimeoutSeconds
    [int]$MaxRetries
}

class LoggingConfig {
    [string]$LogPath
    [int]$MaxFileSizeMb
    [int]$MaxFiles
}

class MonitorConfig {
    [string]$HostLabel
    [string]$LhmDllPath
    [bool]$EnableNvidiaSmiFallback
    [int]$PollIntervalSeconds
    [int]$RepeatIntervalSeconds
    [int]$RecoveryConsecutivePolls
    [double]$EscalationStepC
    [int]$EscalationCooldownSeconds
    [int]$RepeatBackoffFactor
    [int]$MaxRepeatIntervalSeconds
    [double]$MinValidTempC
    [double]$MaxValidTempC
    [string]$StatePath
    [int]$StateFlushIntervalSeconds
    [CategoryThresholdsConfig]$Thresholds
    [string[]]$ExcludeSensorPatterns
    [SensorOverride[]]$SensorOverrides
    [TelegramConfig]$Telegram
    [LoggingConfig]$Logging
}

class SensorState {
    [string]$SensorKey
    [string]$DisplayName
    [SensorCategory]$Category
    [SensorAlertPhase]$Phase
    [double]$AlertThresholdC
    [double]$RecoveryThresholdC
    [Nullable[datetimeoffset]]$AlertStartedAt
    [Nullable[datetimeoffset]]$LastAlertAt
    [double]$PeakTempC
    [double]$LastNotifiedPeakC
    [double]$LastValueC
    [int]$RecoveryStreak
    [int]$RepeatCount
    [Nullable[datetimeoffset]]$CooldownUntil
}

class MonitorStateFile {
    [int]$SchemaVersion
    [string]$HostLabel
    [datetimeoffset]$UpdatedAt
    [hashtable]$Sensors

    MonitorStateFile() {
        $this.SchemaVersion = 1
        $this.HostLabel = ''
        $this.UpdatedAt = [datetimeoffset]::UtcNow
        $this.Sensors = @{}
    }
}

class AlertAction {
    [AlertEventType]$EventType
    [string]$SensorKey
    [string]$DisplayName
    [SensorCategory]$Category
    [double]$CurrentTempC
    [double]$PeakTempC
    [double]$ThresholdC
    [timespan]$Duration
    [datetimeoffset]$Timestamp
    [string]$DiagnosticDetail
}

class AlertEvaluationResult {
    [AlertAction[]]$Actions
    [bool]$StateChanged

    AlertEvaluationResult() {
        $this.Actions = [AlertAction[]]@()
        $this.StateChanged = $false
    }
}

class SensorProbeResult {
    [SensorReading[]]$Readings
    [bool]$IsAdministrator
    [bool]$UsedNvidiaFallback
    [string[]]$Diagnostics

    SensorProbeResult() {
        $this.Readings = [SensorReading[]]@()
        $this.IsAdministrator = $false
        $this.UsedNvidiaFallback = $false
        $this.Diagnostics = [string[]]@()
    }
}

class TelegramSendResult {
    [bool]$Success
    [int]$StatusCode
    [Nullable[int]]$RetryAfterSeconds
    [string]$ErrorMessage
}

class RuntimeSecrets {
    [string]$TelegramBotToken
    [string]$ChatIdOverride
    [Nullable[int]]$ThreadIdOverride
}

function ConvertTo-ThresholdRule {
    [CmdletBinding()]
    [OutputType([ThresholdRule])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$RawRule,

        [Parameter(Mandatory)]
        [string]$CategoryName
    )

    if ($null -eq $RawRule.alertThresholdC -or $null -eq $RawRule.recoveryThresholdC) {
        throw [System.ArgumentException]::new("Thresholds.$CategoryName must define alertThresholdC and recoveryThresholdC.")
    }

    $alert = [double]$RawRule.alertThresholdC
    $recovery = [double]$RawRule.recoveryThresholdC
    if ($recovery -ge $alert) {
        throw [System.ArgumentException]::new("Thresholds.$CategoryName recoveryThresholdC ($recovery) must be strictly less than alertThresholdC ($alert).")
    }

    $rule = [ThresholdRule]::new()
    $rule.AlertThresholdC = $alert
    $rule.RecoveryThresholdC = $recovery
    return $rule
}

function Import-MonitorConfig {
    <#
    .SYNOPSIS
        Loads and validates config/monitor.config.json into a typed MonitorConfig instance.
    #>
    [CmdletBinding()]
    [OutputType([MonitorConfig])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("Monitor config file not found: $Path", $Path)
    }

    $rawJson = Get-Content -LiteralPath $Path -Raw -Encoding utf8
    $raw = $rawJson | ConvertFrom-Json -ErrorAction Stop

    # Optional host-specific overrides: config/<name>.local.json merges on top of the committed config.
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($Path) -replace '\.config$', ''
    $localPath = Join-Path $dir ($baseName + '.local.json')
    if (Test-Path -LiteralPath $localPath -PathType Leaf) {
        $localRaw = Get-Content -LiteralPath $localPath -Raw -Encoding utf8 | ConvertFrom-Json -ErrorAction Stop
        foreach ($prop in $localRaw.PSObject.Properties) {
            if ($null -ne $raw.PSObject.Properties[$prop.Name]) {
                $raw.($prop.Name) = $prop.Value
            }
            else {
                $raw | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($raw.hostLabel)) {
        throw [System.ArgumentException]::new('Config hostLabel must be a non-empty string.')
    }
    if ([string]::IsNullOrWhiteSpace($raw.lhmDllPath)) {
        throw [System.ArgumentException]::new('Config lhmDllPath must be a non-empty string.')
    }

    $pollInterval = [int]$raw.pollIntervalSeconds
    if ($pollInterval -lt 1) {
        throw [System.ArgumentException]::new('Config pollIntervalSeconds must be >= 1.')
    }

    $repeatInterval = [int]$raw.repeatIntervalSeconds
    if ($repeatInterval -lt $pollInterval) {
        throw [System.ArgumentException]::new('Config repeatIntervalSeconds must be >= pollIntervalSeconds.')
    }

    $recoveryPolls = [int]$raw.recoveryConsecutivePolls
    if ($recoveryPolls -lt 1) {
        throw [System.ArgumentException]::new('Config recoveryConsecutivePolls must be >= 1.')
    }

    $minTemp = [double]$raw.minValidTempC
    $maxTemp = [double]$raw.maxValidTempC
    if ($minTemp -ge $maxTemp) {
        throw [System.ArgumentException]::new('Config minValidTempC must be strictly less than maxValidTempC.')
    }

    if ($null -eq $raw.thresholds) {
        throw [System.ArgumentException]::new('Config thresholds section is required.')
    }
    $thresholds = [CategoryThresholdsConfig]::new()
    $thresholds.Cpu = ConvertTo-ThresholdRule -RawRule $raw.thresholds.cpu -CategoryName 'cpu'
    $thresholds.Gpu = ConvertTo-ThresholdRule -RawRule $raw.thresholds.gpu -CategoryName 'gpu'
    $thresholds.Storage = ConvertTo-ThresholdRule -RawRule $raw.thresholds.storage -CategoryName 'storage'
    $thresholds.Other = ConvertTo-ThresholdRule -RawRule $raw.thresholds.other -CategoryName 'other'

    if ($null -eq $raw.telegram -or [string]::IsNullOrWhiteSpace($raw.telegram.chatId)) {
        throw [System.ArgumentException]::new('Config telegram.chatId must be a non-empty string.')
    }
    $telegram = [TelegramConfig]::new()
    $telegram.ApiBaseUrl = [string]$raw.telegram.apiBaseUrl
    $telegram.ChatId = [string]$raw.telegram.chatId
    $telegram.ThreadId = if ($null -ne $raw.telegram.threadId) { [int]$raw.telegram.threadId } else { $null }
    $telegram.TimeoutSeconds = [int]$raw.telegram.timeoutSeconds
    $telegram.MaxRetries = [int]$raw.telegram.maxRetries

    if ($telegram.TimeoutSeconds -lt 1 -or $telegram.MaxRetries -lt 0) {
        throw [System.ArgumentException]::new('Config telegram timeoutSeconds must be >= 1 and maxRetries >= 0.')
    }

    if ($null -eq $raw.logging -or [string]::IsNullOrWhiteSpace($raw.logging.logPath)) {
        throw [System.ArgumentException]::new('Config logging.logPath must be a non-empty string.')
    }
    $logging = [LoggingConfig]::new()
    $logging.LogPath = [string]$raw.logging.logPath
    $logging.MaxFileSizeMb = [int]$raw.logging.maxFileSizeMb
    $logging.MaxFiles = [int]$raw.logging.maxFiles

    $overrides = [System.Collections.Generic.List[SensorOverride]]::new()
    if ($null -ne $raw.sensorOverrides) {
        foreach ($item in $raw.sensorOverrides) {
            if ([string]::IsNullOrWhiteSpace($item.identifierPattern)) {
                throw [System.ArgumentException]::new('Each sensorOverride must define identifierPattern.')
            }
            $ov = [SensorOverride]::new()
            $ov.IdentifierPattern = [string]$item.identifierPattern
            $ov.AlertThresholdC = if ($null -ne $item.alertThresholdC) { [double]$item.alertThresholdC } else { $null }
            $ov.RecoveryThresholdC = if ($null -ne $item.recoveryThresholdC) { [double]$item.recoveryThresholdC } else { $null }
            $ov.Disabled = [bool]$item.disabled
            $overrides.Add($ov)
        }
    }

    $cfg = [MonitorConfig]::new()
    $cfg.HostLabel = [string]$raw.hostLabel
    $cfg.LhmDllPath = [string]$raw.lhmDllPath
    $cfg.EnableNvidiaSmiFallback = [bool]$raw.enableNvidiaSmiFallback
    $cfg.PollIntervalSeconds = $pollInterval
    $cfg.RepeatIntervalSeconds = $repeatInterval
    $cfg.RecoveryConsecutivePolls = $recoveryPolls
    $cfg.EscalationStepC = [double]$raw.escalationStepC
    $cfg.EscalationCooldownSeconds = [int]$raw.escalationCooldownSeconds
    $backoffFactor = if ($null -ne $raw.repeatBackoffFactor) { [int]$raw.repeatBackoffFactor } else { 2 }
    if ($backoffFactor -lt 1) {
        throw [System.ArgumentException]::new('Config repeatBackoffFactor must be >= 1.')
    }
    $maxRepeat = if ($null -ne $raw.maxRepeatIntervalSeconds) { [int]$raw.maxRepeatIntervalSeconds } else { 3600 }
    if ($maxRepeat -lt $repeatInterval) {
        throw [System.ArgumentException]::new('Config maxRepeatIntervalSeconds must be >= repeatIntervalSeconds.')
    }
    $cfg.RepeatBackoffFactor = $backoffFactor
    $cfg.MaxRepeatIntervalSeconds = $maxRepeat
    $cfg.MinValidTempC = $minTemp
    $cfg.MaxValidTempC = $maxTemp
    $cfg.StatePath = [string]$raw.statePath
    $cfg.StateFlushIntervalSeconds = [int]$raw.stateFlushIntervalSeconds
    $cfg.Thresholds = $thresholds
    $cfg.ExcludeSensorPatterns = if ($null -ne $raw.excludeSensorPatterns) { [string[]]$raw.excludeSensorPatterns } else { [string[]]@() }
    $cfg.SensorOverrides = $overrides.ToArray()
    $cfg.Telegram = $telegram
    $cfg.Logging = $logging

    return $cfg
}

function Import-RuntimeSecret {
    <#
    .SYNOPSIS
        Loads Telegram bot credentials from .env (if present) and process environment variables without exposing them.
    #>
    [CmdletBinding()]
    [OutputType([RuntimeSecrets])]
    param(
        [Parameter()]
        [string]$EnvFilePath
    )

    $values = @{}
    if (-not [string]::IsNullOrWhiteSpace($EnvFilePath) -and (Test-Path -LiteralPath $EnvFilePath -PathType Leaf)) {
        foreach ($line in (Get-Content -LiteralPath $EnvFilePath -Encoding utf8)) {
            $trimmed = $line.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) {
                continue
            }
            $eqIndex = $trimmed.IndexOf('=')
            if ($eqIndex -lt 1) {
                continue
            }
            $key = $trimmed.Substring(0, $eqIndex).Trim()
            $val = $trimmed.Substring($eqIndex + 1).Trim()
            if (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))) {
                if ($val.Length -ge 2) {
                    $val = $val.Substring(1, $val.Length - 2)
                }
            }
            $values[$key] = $val
        }
    }

    $token = if (-not [string]::IsNullOrWhiteSpace($env:TELEGRAM_BOT_TOKEN)) {
        $env:TELEGRAM_BOT_TOKEN
    }
    elseif ($values.ContainsKey('TELEGRAM_BOT_TOKEN')) {
        $values['TELEGRAM_BOT_TOKEN']
    }
    else {
        ''
    }

    $chatOverride = if (-not [string]::IsNullOrWhiteSpace($env:TELEGRAM_CHAT_ID)) {
        $env:TELEGRAM_CHAT_ID
    }
    elseif ($values.ContainsKey('TELEGRAM_CHAT_ID')) {
        $values['TELEGRAM_CHAT_ID']
    }
    else {
        ''
    }

    $threadRaw = if (-not [string]::IsNullOrWhiteSpace($env:TELEGRAM_THREAD_ID)) {
        $env:TELEGRAM_THREAD_ID
    }
    elseif ($values.ContainsKey('TELEGRAM_THREAD_ID')) {
        $values['TELEGRAM_THREAD_ID']
    }
    else {
        ''
    }

    [Nullable[int]]$threadOverride = $null
    if (-not [string]::IsNullOrWhiteSpace($threadRaw)) {
        [int]$parsedThread = 0
        if (-not [int]::TryParse($threadRaw, [ref]$parsedThread)) {
            throw [System.ArgumentException]::new('TELEGRAM_THREAD_ID must be a valid integer.')
        }
        $threadOverride = $parsedThread
    }

    $secrets = [RuntimeSecrets]::new()
    $secrets.TelegramBotToken = $token
    $secrets.ChatIdOverride = $chatOverride
    $secrets.ThreadIdOverride = $threadOverride
    return $secrets
}
