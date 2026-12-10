#Requires -Version 7.4
<#
.SYNOPSIS
    ThermalMonitor CLI entrypoint for LPKV-MSI-LAPTOP.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateSet('Watch', 'Once', 'TestAlert')]
    [string]$Mode = 'Watch',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config\monitor.config.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Contracts.ps1')
. (Join-Path $PSScriptRoot 'Sensors.ps1')
. (Join-Path $PSScriptRoot 'AlertEngine.ps1')
. (Join-Path $PSScriptRoot 'TelegramNotifier.ps1')

[MonitorMode]$parsedMode = [MonitorMode]$Mode
$repoRoot = Split-Path $PSScriptRoot -Parent
$envFilePath = Join-Path $repoRoot '.env'

$config = Import-MonitorConfig -Path $ConfigPath
$secrets = Import-RuntimeSecret -EnvFilePath $envFilePath

switch ($parsedMode) {
    ([MonitorMode]::Once) {
        $provider = $null
        try {
            $provider = Initialize-SensorProvider -Config $config
            $probe = Read-TemperatureSensorBatch -Provider $provider -Config $config
            $probe.Readings | Format-Table -AutoSize
        }
        finally {
            if ($null -ne $provider) {
                Close-SensorProvider -Provider $provider
            }
        }
    }
    ([MonitorMode]::TestAlert) {
        if ([string]::IsNullOrWhiteSpace($secrets.TelegramBotToken) -or $secrets.TelegramBotToken -eq 'YOUR_TELEGRAM_BOT_TOKEN_HERE') {
            throw [System.InvalidOperationException]::new('TELEGRAM_BOT_TOKEN is missing or placeholder. Set it in .env or environment variables.')
        }
        $result = Send-TelegramTestAlert -Config $config -Secrets $secrets
        if (-not $result.Success) {
            throw [System.InvalidOperationException]::new("Telegram test alert failed (HTTP $($result.StatusCode)): $($result.ErrorMessage)")
        }
        Write-Output 'Telegram test alert delivered successfully.'
    }
    ([MonitorMode]::Watch) {
        if ([string]::IsNullOrWhiteSpace($secrets.TelegramBotToken) -or $secrets.TelegramBotToken -eq 'YOUR_TELEGRAM_BOT_TOKEN_HERE') {
            throw [System.InvalidOperationException]::new('TELEGRAM_BOT_TOKEN is missing or placeholder. Set it in .env or environment variables.')
        }
        $statePath = if ([System.IO.Path]::IsPathRooted($config.StatePath)) {
            $config.StatePath
        }
        else {
            Join-Path $repoRoot $config.StatePath
        }
        $provider = $null
        try {
            $provider = Initialize-SensorProvider -Config $config
            $state = Import-AlertEngineState -StatePath $statePath -Config $config
            $probe = Read-TemperatureSensorBatch -Provider $provider -Config $config
            $eval = Invoke-AlertEvaluation -Readings $probe.Readings -State $state -Config $config
            if ($eval.Actions.Count -gt 0) {
                [void](Send-TelegramAlertBatch -Actions $eval.Actions -Config $config -Secrets $secrets)
            }
            if ($eval.StateChanged) {
                Export-AlertEngineState -State $state -StatePath $statePath
            }
        }
        finally {
            if ($null -ne $provider) {
                Close-SensorProvider -Provider $provider
            }
        }
    }
}
