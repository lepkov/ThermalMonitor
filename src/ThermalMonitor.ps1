#Requires -Version 7.4
<#
.SYNOPSIS
    ThermalMonitor CLI entrypoint.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateSet('Watch', 'Once', 'TestAlert')]
    [string]$Mode = 'Watch',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config\monitor.config.json'),

    [Parameter()]
    [switch]$NoTray
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Contracts.ps1')
. (Join-Path $PSScriptRoot 'Sensors.ps1')
. (Join-Path $PSScriptRoot 'AlertEngine.ps1')
. (Join-Path $PSScriptRoot 'TelegramNotifier.ps1')
. (Join-Path $PSScriptRoot 'ConsoleTrayUI.ps1')

function Resolve-MonitorPath {
    <#
    .SYNOPSIS
        Resolves a relative path against the repository root or returns a rooted path unchanged.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string]$Path,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$RepoRoot,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$DefaultRelativePath
    )

    $effectivePath = if ([string]::IsNullOrWhiteSpace($Path)) { $DefaultRelativePath } else { $Path }
    if ([System.IO.Path]::IsPathRooted($effectivePath)) {
        return $effectivePath
    }
    return (Join-Path $RepoRoot $effectivePath)
}

function Invoke-LogRotation {
    <#
    .SYNOPSIS
        Rotates LogPath across .1, .2, ... up to MaxFiles when size reaches MaxFileSizeMb.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogPath,

        [Parameter(Mandatory)]
        [int]$MaxFileSizeMb,

        [Parameter(Mandatory)]
        [int]$MaxFiles
    )

    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        return
    }

    $effectiveMaxMb = if ($MaxFileSizeMb -gt 0) { $MaxFileSizeMb } else { 5 }
    $maxBytes = [long]$effectiveMaxMb * 1MB
    $fileInfo = Get-Item -LiteralPath $LogPath -ErrorAction Stop
    if ($fileInfo.Length -lt $maxBytes) {
        return
    }

    if ($MaxFiles -le 0) {
        Remove-Item -LiteralPath $LogPath -Force
        return
    }

    for ($i = $MaxFiles - 1; $i -ge 1; $i--) {
        $srcPath = "$LogPath.$i"
        if (Test-Path -LiteralPath $srcPath -PathType Leaf) {
            $dstPath = "$LogPath.$($i + 1)"
            [System.IO.File]::Move($srcPath, $dstPath, $true)
        }
    }

    [System.IO.File]::Move($LogPath, "$LogPath.1", $true)
}

function Write-MonitorLog {
    <#
    .SYNOPSIS
        Writes a timestamped, token-redacted log line with size-based file rotation.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Message,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogPath,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [RuntimeSecrets]$Secrets
    )

    $logDir = Split-Path -Path $LogPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($logDir) -and -not (Test-Path -LiteralPath $logDir -PathType Container)) {
        [void](New-Item -Path $logDir -ItemType Directory -Force)
    }

    Invoke-LogRotation -LogPath $LogPath -MaxFileSizeMb $Config.Logging.MaxFileSizeMb -MaxFiles $Config.Logging.MaxFiles

    $botToken = if ($null -ne $Secrets.TelegramBotToken) { $Secrets.TelegramBotToken } else { '' }
    $safeMessage = Protect-TelegramToken -Text $Message -BotToken $botToken
    $timestamp = [datetimeoffset]::Now.ToString('yyyy-MM-dd HH:mm:ss.fff zzz')
    $line = "$timestamp [$Level] $safeMessage"
    Add-Content -LiteralPath $LogPath -Value $line -Encoding utf8
}

function Test-TelegramTokenConfigured {
    <#
    .SYNOPSIS
        Returns $true when Secrets.TelegramBotToken is present and not a placeholder value.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [RuntimeSecrets]$Secrets
    )

    $token = $Secrets.TelegramBotToken
    if ([string]::IsNullOrWhiteSpace($token)) {
        return $false
    }
    if ($token -in @('YOUR_TELEGRAM_BOT_TOKEN_HERE', 'YOUR_BOT_TOKEN_HERE')) {
        return $false
    }
    return $true
}

function Initialize-DiagnosticAlertAction {
    <#
    .SYNOPSIS
        Constructs a Diagnostic AlertAction for sensor probe degradation.
    #>
    [CmdletBinding()]
    [OutputType([AlertAction])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Detail,

        [Parameter(Mandatory)]
        [datetimeoffset]$Timestamp
    )

    $action = [AlertAction]::new()
    $action.EventType = [AlertEventType]::Diagnostic
    $action.SensorKey = 'system|sensor-probe'
    $action.DisplayName = "$($Config.HostLabel) / SensorProbe"
    $action.Category = [SensorCategory]::Other
    $action.CurrentTempC = 0.0
    $action.PeakTempC = 0.0
    $action.ThresholdC = 0.0
    $action.Duration = [timespan]::Zero
    $action.Timestamp = $Timestamp
    $action.DiagnosticDetail = $Detail
    return $action
}

[MonitorMode]$parsedMode = [MonitorMode]$Mode
$repoRoot = Split-Path $PSScriptRoot -Parent
$envFilePath = Join-Path $repoRoot '.env'

$config = Import-MonitorConfig -Path $ConfigPath
$secrets = Import-RuntimeSecret -EnvFilePath $envFilePath
$logPath = Resolve-MonitorPath -Path $config.Logging.LogPath -RepoRoot $repoRoot -DefaultRelativePath 'logs/thermal-monitor.log'

switch ($parsedMode) {
    ([MonitorMode]::Once) {
        $provider = $null
        try {
            $provider = Initialize-SensorProvider -Config $config
            $probe = Read-TemperatureSensorBatch -Provider $provider -Config $config

            if (-not $probe.IsAdministrator) {
                $adminWarn = 'Process is not running with Administrator privileges; LibreHardwareMonitor CPU/NVMe/EC sensors may be unavailable.'
                Write-Warning $adminWarn
                Write-MonitorLog -Level 'WARN' -Message $adminWarn -LogPath $logPath -Config $config -Secrets $secrets
            }

            if (@($probe.Diagnostics).Count -gt 0) {
                foreach ($diag in $probe.Diagnostics) {
                    Write-Warning $diag
                    Write-MonitorLog -Level 'WARN' -Message "Sensor diagnostic: $diag" -LogPath $logPath -Config $config -Secrets $secrets
                }
            }

            if (@($probe.Readings).Count -eq 0) {
                $emptyWarn = 'No valid temperature sensor readings were collected.'
                Write-Warning $emptyWarn
                Write-MonitorLog -Level 'WARN' -Message $emptyWarn -LogPath $logPath -Config $config -Secrets $secrets
                Write-Output $emptyWarn
            }
            else {
                $sortedReadings = $probe.Readings | Sort-Object -Property @{ Expression = 'Category'; Descending = $false }, @{ Expression = 'ValueC'; Descending = $true }
                $rows = foreach ($reading in $sortedReadings) {
                    $threshold = Resolve-SensorThreshold -Reading $reading -Config $config
                    $isDisabled = ($null -eq $threshold) -or [bool]$threshold.Disabled
                    $alertThresholdDisplay = if ($null -ne $threshold) { [Math]::Round([double]$threshold.AlertThresholdC, 1) } else { [double]::NaN }
                    $status = if ($isDisabled) {
                        'Disabled'
                    }
                    elseif ($reading.ValueC -gt [double]$threshold.AlertThresholdC) {
                        'Alerting'
                    }
                    else {
                        'Normal'
                    }

                    [pscustomobject]@{
                        SensorName       = $reading.SensorName
                        Category         = $reading.Category.ToString()
                        SensorIdentifier = $reading.SensorIdentifier
                        ValueC           = [Math]::Round($reading.ValueC, 1)
                        AlertThresholdC  = $alertThresholdDisplay
                        Status           = $status
                        Source           = $reading.Source
                    }
                }
                $rows | Format-Table -Property SensorName, Category, SensorIdentifier, ValueC, AlertThresholdC, Status, Source -AutoSize
            }
        }
        finally {
            if ($null -ne $provider) {
                Close-SensorProvider -Provider $provider
            }
        }
    }
    ([MonitorMode]::TestAlert) {
        if (-not (Test-TelegramTokenConfigured -Secrets $secrets)) {
            $tokenErr = 'TELEGRAM_BOT_TOKEN is missing or set to a placeholder. Configure it in .env or process environment variables.'
            Write-MonitorLog -Level 'ERROR' -Message $tokenErr -LogPath $logPath -Config $config -Secrets $secrets
            throw [System.InvalidOperationException]::new($tokenErr)
        }

        $result = Send-TelegramTestAlert -Config $config -Secrets $secrets
        if (-not $result.Success) {
            $rawErr = "Telegram test alert failed (HTTP $($result.StatusCode)): $($result.ErrorMessage)"
            $safeErr = Protect-TelegramToken -Text $rawErr -BotToken $secrets.TelegramBotToken
            Write-MonitorLog -Level 'ERROR' -Message $safeErr -LogPath $logPath -Config $config -Secrets $secrets
            throw [System.InvalidOperationException]::new($safeErr)
        }

        Write-MonitorLog -Level 'INFO' -Message "Telegram test alert delivered successfully (HTTP $($result.StatusCode))." -LogPath $logPath -Config $config -Secrets $secrets
        Write-Output 'Telegram test alert delivered successfully.'
    }
    ([MonitorMode]::Watch) {
        if (-not (Test-TelegramTokenConfigured -Secrets $secrets)) {
            $tokenErr = 'TELEGRAM_BOT_TOKEN is missing or set to a placeholder. Configure it in .env or process environment variables.'
            Write-MonitorLog -Level 'ERROR' -Message $tokenErr -LogPath $logPath -Config $config -Secrets $secrets
            throw [System.InvalidOperationException]::new($tokenErr)
        }

        $statePath = Resolve-MonitorPath -Path $config.StatePath -RepoRoot $repoRoot -DefaultRelativePath 'state/thermal-state.json'
        $state = Import-AlertEngineState -StatePath $statePath -Config $config
        $provider = $null
        $uiState = $null
        $lastStateFlushAt = [datetimeoffset]::UtcNow
        $wasDegraded = $false
        $diagnosticCooldownUntil = $null
        $lastDiagnosticsText = ''

        try {
            $provider = Initialize-SensorProvider -Config $config
            $uiState = Initialize-ConsoleTrayUI -Config $config -LogPath $logPath -NoTray:$NoTray
            Write-MonitorLog -Level 'INFO' -Message "ThermalMonitor v$($uiState.Version) Watch mode started (Host=$($config.HostLabel), PollInterval=$($config.PollIntervalSeconds)s)." -LogPath $logPath -Config $config -Secrets $secrets

            while (-not $uiState.ExitRequested) {
                if ($uiState.AutostartToggleRequested) {
$uiState.AutostartToggleRequested = $false
$wantAutostart = -not [bool]$uiState.AutostartEnabled
$autostartRes = Invoke-ThermalMonitorAutostartChange -Enabled $wantAutostart
$uiState.AutostartEnabled = [bool]$autostartRes.Enabled
if ($null -ne $uiState.AutostartMenuItem) {
$uiState.AutostartMenuItem.Text = if ($uiState.AutostartEnabled) { 'Disable Autostart on logon' } else { 'Enable Autostart on logon' }
}
if ($autostartRes.Success) {
$uiState.LastEventSummary = $autostartRes.Message
Write-MonitorLog -Level 'INFO' -Message "Tray autostart toggle: $($autostartRes.Message)" -LogPath $logPath -Config $config -Secrets $secrets
Show-TrayBalloon -UiState $uiState -Title 'ThermalMonitor' -Text $autostartRes.Message -IconType 'Info'
}
else {
$uiState.LastEventSummary = $autostartRes.Message
Write-MonitorLog -Level 'ERROR' -Message "Tray autostart toggle failed: $($autostartRes.Message)" -LogPath $logPath -Config $config -Secrets $secrets
Show-TrayBalloon -UiState $uiState -Title 'ThermalMonitor — Error' -Text $autostartRes.Message -IconType 'Error'
}
}

if ($uiState.TestAlertRequested) {
                    $uiState.TestAlertRequested = $false
                    $testRes = Send-TelegramTestAlert -Config $config -Secrets $secrets
                    if ($testRes.Success) {
                        $uiState.LastEventSummary = "Test notification sent (HTTP $($testRes.StatusCode))"
                        Write-MonitorLog -Level 'INFO' -Message "Tray menu test alert delivered (HTTP $($testRes.StatusCode))." -LogPath $logPath -Config $config -Secrets $secrets
                        Show-TrayBalloon -UiState $uiState -Title 'ThermalMonitor' -Text 'Test notification sent to Telegram.' -IconType 'Info'
                    }
                    else {
                        $safeTestErr = Protect-TelegramToken -Text $testRes.ErrorMessage -BotToken $secrets.TelegramBotToken
                        $uiState.LastEventSummary = "Telegram test error (HTTP $($testRes.StatusCode))"
                        Write-MonitorLog -Level 'ERROR' -Message "Tray menu test alert failed (HTTP $($testRes.StatusCode)): $safeTestErr" -LogPath $logPath -Config $config -Secrets $secrets
                        Show-TrayBalloon -UiState $uiState -Title 'ThermalMonitor — Error' -Text "Failed to send test (HTTP $($testRes.StatusCode))." -IconType 'Error'
                    }
                }

                $now = [datetimeoffset]::UtcNow
                $probe = Read-TemperatureSensorBatch -Provider $provider -Config $config

                $hasCpuOrGpu = @($probe.Readings | Where-Object { $_.Category -in @([SensorCategory]::Cpu, [SensorCategory]::Gpu) }).Count -gt 0
                $isDegraded = (-not $probe.IsAdministrator) -or (-not $hasCpuOrGpu)

                $actionsToSend = [System.Collections.Generic.List[AlertAction]]::new()
                $diagnosticPending = $false
                $diagDetail = ''

                if ($isDegraded) {
                    $reasons = [System.Collections.Generic.List[string]]::new()
                    if (-not $probe.IsAdministrator) {
                        $reasons.Add('Process lacks Administrator privileges')
                    }
                    if (-not $hasCpuOrGpu) {
                        $reasons.Add('No CPU or GPU temperature sensors detected')
                    }
                    if (@($probe.Diagnostics).Count -gt 0) {
                        $reasons.Add(($probe.Diagnostics -join '; '))
                    }
                    $diagDetail = $reasons -join '; '

                    if (-not $wasDegraded -and ($null -eq $diagnosticCooldownUntil -or $now -ge $diagnosticCooldownUntil)) {
                        Write-MonitorLog -Level 'ERROR' -Message "Sensor probe degraded: $diagDetail" -LogPath $logPath -Config $config -Secrets $secrets
                        $actionsToSend.Add((Initialize-DiagnosticAlertAction -Config $config -Detail $diagDetail -Timestamp $now))
                        $diagnosticPending = $true
                    }
                }
                else {
                    if ($wasDegraded) {
                        Write-MonitorLog -Level 'INFO' -Message 'Sensor probe recovered: CPU/GPU sensors and privileges healthy.' -LogPath $logPath -Config $config -Secrets $secrets
                        $wasDegraded = $false
                    }
                    $diagnosticCooldownUntil = $null

                    if (@($probe.Diagnostics).Count -gt 0) {
                        $diagText = $probe.Diagnostics -join '; '
                        if ($diagText -ne $lastDiagnosticsText) {
                            Write-MonitorLog -Level 'WARN' -Message "Sensor diagnostics: $diagText" -LogPath $logPath -Config $config -Secrets $secrets
                            $lastDiagnosticsText = $diagText
                        }
                    }
                    else {
                        $lastDiagnosticsText = ''
                    }
                }

                $eval = Invoke-AlertEvaluation -Readings $probe.Readings -State $state -Config $config -Now $now
                $stateDirty = $eval.StateChanged

                if ($null -ne $eval.Actions -and @($eval.Actions).Count -gt 0) {
                    foreach ($act in $eval.Actions) {
                        $actionsToSend.Add($act)
                    }
                }

                if ($actionsToSend.Count -gt 0) {
                    $sendResult = Send-TelegramAlertBatch -Actions $actionsToSend.ToArray() -Config $config -Secrets $secrets
                    if ($sendResult.Success) {
                        if ($diagnosticPending) {
                            $wasDegraded = $true
                            $diagnosticCooldownUntil = $null
                        }
                        $summary = ($actionsToSend | ForEach-Object { "$($_.EventType):$($_.SensorKey)=$($_.CurrentTempC)C" }) -join ', '
                        $uiState.LastEventSummary = "Sent to Telegram ($($actionsToSend.Count)): $($now.ToString('HH:mm:ss'))"
                        Write-MonitorLog -Level 'INFO' -Message "Delivered $($actionsToSend.Count) alert action(s) [$summary] (HTTP $($sendResult.StatusCode))." -LogPath $logPath -Config $config -Secrets $secrets
                    }
                    else {
                        $uiState.LastEventSummary = "Telegram error (HTTP $($sendResult.StatusCode))"
                        Write-MonitorLog -Level 'ERROR' -Message "Telegram batch delivery failed (HTTP $($sendResult.StatusCode)): $($sendResult.ErrorMessage)" -LogPath $logPath -Config $config -Secrets $secrets

                        $retryDelaySeconds = if ($null -ne $sendResult.RetryAfterSeconds -and $sendResult.RetryAfterSeconds -gt 0) {
                            [int]$sendResult.RetryAfterSeconds
                        }
                        else {
                            $config.PollIntervalSeconds
                        }
                        $cooldownUntil = $now.AddSeconds($retryDelaySeconds)

                        if ($diagnosticPending) {
                            $diagnosticCooldownUntil = $cooldownUntil
                        }

                        foreach ($action in $actionsToSend) {
                            if ($action.EventType -in @([AlertEventType]::Alert, [AlertEventType]::Repeat)) {
                                if ($state.Sensors.ContainsKey($action.SensorKey)) {
                                    $sensorState = $state.Sensors[$action.SensorKey]
                                    $sensorState.CooldownUntil = $cooldownUntil
                                    if ($action.EventType -eq [AlertEventType]::Alert) {
                                        $sensorState.LastAlertAt = $null
                                    }
                                    $stateDirty = $true
                                }
                            }
                        }
                    }
                }

                $hasAlertingSensors = @($state.Sensors.Values | Where-Object { $_.Phase -eq [SensorAlertPhase]::Alerting }).Count -gt 0
                $flushIntervalDue = $hasAlertingSensors -and (($now - $lastStateFlushAt).TotalSeconds -ge $config.StateFlushIntervalSeconds)

                if ($stateDirty -or $flushIntervalDue) {
                    Export-AlertEngineState -State $state -StatePath $statePath
                    $lastStateFlushAt = $now
                }

                Sync-ConsoleTrayUI -UiState $uiState -Probe $probe -Config $config -State $state -IsDegraded $isDegraded -DiagnosticDetail $diagDetail

                if (-not (Wait-ConsoleTrayInterval -UiState $uiState -Seconds $config.PollIntervalSeconds)) {
                    break
                }
            }
        }
        catch {
            if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) {
                throw
            }
            Write-MonitorLog -Level 'ERROR' -Message "Watch loop error: $($_.Exception.Message)" -LogPath $logPath -Config $config -Secrets $secrets
            throw
        }
        finally {
            if ($null -ne $uiState) {
                Close-ConsoleTrayUI -UiState $uiState
            }
            if ($null -ne $provider) {
                try {
                    Close-SensorProvider -Provider $provider
                }
                catch {
                    Write-MonitorLog -Level 'ERROR' -Message "Failed to close sensor provider: $($_.Exception.Message)" -LogPath $logPath -Config $config -Secrets $secrets
                }
            }
            if ($null -ne $state) {
                try {
                    Export-AlertEngineState -State $state -StatePath $statePath
                }
                catch {
                    Write-MonitorLog -Level 'ERROR' -Message "Failed to flush alert state on exit: $($_.Exception.Message)" -LogPath $logPath -Config $config -Secrets $secrets
                }
            }
            Write-MonitorLog -Level 'INFO' -Message 'ThermalMonitor Watch mode stopped.' -LogPath $logPath -Config $config -Secrets $secrets
        }
    }
}
