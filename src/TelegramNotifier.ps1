#Requires -Version 7.4
Set-StrictMode -Version Latest

if (-not ('MonitorConfig' -as [type])) {
    . (Join-Path $PSScriptRoot 'Contracts.ps1')
}

function Protect-TelegramToken {
    <#
    .SYNOPSIS
        Redacts any occurrence of the Telegram bot token from log/error strings.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter()]
        [AllowEmptyString()]
        [string]$BotToken
    )

    throw [System.NotImplementedException]::new('Protect-TelegramToken is a skeleton stub; implement in TelegramNotifier slice.')
}

function Format-AlertMessage {
    <#
    .SYNOPSIS
        Formats a batched Telegram message from one tick's AlertAction[] sorted by temperature descending.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AlertAction[]]$Actions,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    throw [System.NotImplementedException]::new('Format-AlertMessage is a skeleton stub; implement in TelegramNotifier slice.')
}

function Send-TelegramAlertBatch {
    <#
    .SYNOPSIS
        Sends batched AlertAction[] to Telegram Bot API sendMessage with retry/429 handling and zero token leakage.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([TelegramSendResult])]
    param(
        [Parameter(Mandatory)]
        [AlertAction[]]$Actions,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [RuntimeSecrets]$Secrets
    )

    throw [System.NotImplementedException]::new('Send-TelegramAlertBatch is a skeleton stub; implement in TelegramNotifier slice.')
}

function Send-TelegramTestAlert {
    <#
    .SYNOPSIS
        Sends a diagnostic test alert to the configured Telegram chat/thread to verify delivery.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Skeleton contract stub; parameters used upon implementation.')]
    [CmdletBinding()]
    [OutputType([TelegramSendResult])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [RuntimeSecrets]$Secrets
    )

    throw [System.NotImplementedException]::new('Send-TelegramTestAlert is a skeleton stub; implement in TelegramNotifier slice.')
}
