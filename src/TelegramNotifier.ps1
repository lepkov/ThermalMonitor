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

    if ([string]::IsNullOrEmpty($Text)) {
        return ''
    }

    if ([string]::IsNullOrWhiteSpace($BotToken)) {
        return $Text
    }

    $sanitized = $Text.Replace($BotToken, '***REDACTED***')
    $encodedToken = [System.Uri]::EscapeDataString($BotToken)
    if (-not [string]::IsNullOrEmpty($encodedToken) -and $encodedToken -cne $BotToken) {
        $sanitized = $sanitized.Replace($encodedToken, '***REDACTED***')
        $lowerHexEncoded = [regex]::Replace($encodedToken, '%[0-9A-F]{2}', {
                param($match)
                $match.Value.ToLowerInvariant()
            })
        if ($lowerHexEncoded -cne $encodedToken) {
            $sanitized = $sanitized.Replace($lowerHexEncoded, '***REDACTED***')
        }
    }

    return $sanitized
}

function Format-DurationText {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [timespan]$Duration
    )

    $safeDuration = if ($Duration -lt [timespan]::Zero) { [timespan]::Zero } else { $Duration }
    $totalHours = [int][math]::Floor($safeDuration.TotalHours)
    return ('{0:00}:{1:00}:{2:00}' -f $totalHours, $safeDuration.Minutes, $safeDuration.Seconds)
}

function Format-ThresholdNumber {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [double]$Value
    )

    return $Value.ToString('0.##', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Format-AlertMessage {
    <#
    .SYNOPSIS
        Formats a batched Telegram message from one tick's AlertAction[] sorted by temperature descending.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AlertAction[]]$Actions,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    if ($null -eq $Actions -or $Actions.Count -eq 0) {
        return ''
    }

    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $hostLabel = if ([string]::IsNullOrWhiteSpace($Config.HostLabel)) { 'UNKNOWN-HOST' } else { $Config.HostLabel }
    $sections = [System.Collections.Generic.List[string]]::new()

    $orderedTypes = @(
        [AlertEventType]::Alert,
        [AlertEventType]::Repeat,
        [AlertEventType]::Recovery,
        [AlertEventType]::Diagnostic
    )

    foreach ($eventType in $orderedTypes) {
        $group = @($Actions | Where-Object { $_.EventType -eq $eventType })
        if ($group.Count -eq 0) {
            continue
        }

        $lines = [System.Collections.Generic.List[string]]::new()

        switch ($eventType) {
            ([AlertEventType]::Alert) {
                $sorted = @($group | Sort-Object -Property CurrentTempC -Descending)
                $maxThreshold = [double]($sorted | Measure-Object -Property ThresholdC -Maximum).Maximum
                if ($maxThreshold -le 0) {
                    $maxThreshold = $Config.Thresholds.Cpu.AlertThresholdC
                }
                $headerThreshold = Format-ThresholdNumber -Value $maxThreshold
                $lines.Add("🔥 ${hostLabel}: ПЕРЕГРЕВ (> $headerThreshold °C)")

                foreach ($item in $sorted) {
                    $name = if ([string]::IsNullOrWhiteSpace($item.DisplayName)) { $item.SensorKey } else { $item.DisplayName }
                    $tempStr = $item.CurrentTempC.ToString('F1', $inv)
                    $threshStr = Format-ThresholdNumber -Value $item.ThresholdC
                    $peakStr = $item.PeakTempC.ToString('F1', $inv)
                    $lines.Add("• ${name}: $tempStr °C (порог $threshStr °C, пик $peakStr °C)")
                }
            }
            ([AlertEventType]::Repeat) {
                $sorted = @($group | Sort-Object -Property CurrentTempC -Descending)
                $lines.Add("🔁 ${hostLabel}: ПЕРЕГРЕВ ПРОДОЛЖАЕТСЯ")

                $maxDuration = [timespan]::Zero
                foreach ($item in $sorted) {
                    $name = if ([string]::IsNullOrWhiteSpace($item.DisplayName)) { $item.SensorKey } else { $item.DisplayName }
                    $tempStr = $item.CurrentTempC.ToString('F1', $inv)
                    $threshStr = Format-ThresholdNumber -Value $item.ThresholdC
                    $peakStr = $item.PeakTempC.ToString('F1', $inv)
                    $lines.Add("• ${name}: $tempStr °C (порог $threshStr °C, пик $peakStr °C)")

                    if ($item.Duration -gt $maxDuration) {
                        $maxDuration = $item.Duration
                    }
                }

                $durationStr = Format-DurationText -Duration $maxDuration
                $lines.Add("Длительность: $durationStr")
            }
            ([AlertEventType]::Recovery) {
                $sorted = @($group | Sort-Object -Property CurrentTempC -Descending)
                $lines.Add("✅ ${hostLabel}: ТЕМПЕРАТУРА В НОРМЕ")

                foreach ($item in $sorted) {
                    $name = if ([string]::IsNullOrWhiteSpace($item.DisplayName)) { $item.SensorKey } else { $item.DisplayName }
                    $tempStr = $item.CurrentTempC.ToString('F1', $inv)
                    $peakStr = $item.PeakTempC.ToString('F1', $inv)
                    $durationStr = Format-DurationText -Duration $item.Duration
                    $lines.Add("• ${name}: $tempStr °C (пик был $peakStr °C, длительность $durationStr)")
                }
            }
            ([AlertEventType]::Diagnostic) {
                $lines.Add("⚠️ ${hostLabel}: ДИАГНОСТИКА")

                foreach ($item in $group) {
                    $detail = if (-not [string]::IsNullOrWhiteSpace($item.DiagnosticDetail)) {
                        $item.DiagnosticDetail
                    }
                    elseif (-not [string]::IsNullOrWhiteSpace($item.DisplayName)) {
                        $item.DisplayName
                    }
                    else {
                        $item.SensorKey
                    }
                    $lines.Add("• $detail")
                }
            }
        }

        $sections.Add(($lines -join "`n"))
    }

    $message = $sections -join "`n`n"
    if ($message.Length -gt 4096) {
        $suffix = "`n... (сообщение обрезано)"
        $message = $message.Substring(0, 4096 - $suffix.Length) + $suffix
    }

    return $message
}

function Initialize-TelegramSendResult {
    [CmdletBinding()]
    [OutputType([TelegramSendResult])]
    param(
        [Parameter(Mandatory)]
        [bool]$Success,

        [Parameter(Mandatory)]
        [int]$StatusCode,

        [Parameter()]
        [Nullable[int]]$RetryAfterSeconds = $null,

        [Parameter()]
        [AllowEmptyString()]
        [string]$ErrorMessage = ''
    )

    $result = [TelegramSendResult]::new()
    $result.Success = $Success
    $result.StatusCode = $StatusCode
    $result.RetryAfterSeconds = $RetryAfterSeconds
    $result.ErrorMessage = $ErrorMessage
    return $result
}

function Get-RetryAfterSecondsFromResponse {
    [CmdletBinding()]
    [OutputType([Nullable[int]])]
    param(
        [Parameter()]
        [object]$ResponseBody,

        [Parameter()]
        [object]$ResponseHeaders
    )

    $parsedBody = $ResponseBody
    if ($ResponseBody -is [string] -and -not [string]::IsNullOrWhiteSpace($ResponseBody)) {
        try {
            $parsedBody = $ResponseBody | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            $parsedBody = $null
        }
    }

    if ($null -ne $parsedBody -and $parsedBody -isnot [string]) {
        $paramsProp = $parsedBody.PSObject.Properties['parameters']
        if ($null -ne $paramsProp -and $null -ne $paramsProp.Value) {
            $retryProp = $paramsProp.Value.PSObject.Properties['retry_after']
            if ($null -ne $retryProp -and $null -ne $retryProp.Value) {
                [int]$parsedRetry = 0
                if ([int]::TryParse([string]$retryProp.Value, [ref]$parsedRetry) -and $parsedRetry -ge 0) {
                    return [Nullable[int]]$parsedRetry
                }
            }
        }
    }

    if ($null -ne $ResponseHeaders) {
        foreach ($entry in $ResponseHeaders.GetEnumerator()) {
            if ([string]::Equals([string]$entry.Key, 'Retry-After', [System.StringComparison]::OrdinalIgnoreCase)) {
                $rawVal = @($entry.Value) | Select-Object -First 1
                [int]$headerRetry = 0
                if ($null -ne $rawVal -and [int]::TryParse([string]$rawVal, [ref]$headerRetry) -and $headerRetry -ge 0) {
                    return [Nullable[int]]$headerRetry
                }
            }
        }
    }

    return $null
}

function Get-TelegramResponseErrorDescription {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [object]$ResponseBody
    )

    if ($null -eq $ResponseBody) {
        return ''
    }

    if ($ResponseBody -is [string]) {
        $trimmed = $ResponseBody.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            return ''
        }
        try {
            $parsed = $trimmed | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $parsed -and $null -ne $parsed.PSObject.Properties['description']) {
                return [string]$parsed.PSObject.Properties['description'].Value
            }
        }
        catch {
            return $trimmed
        }
        return $trimmed
    }

    $descProp = $ResponseBody.PSObject.Properties['description']
    if ($null -ne $descProp -and -not [string]::IsNullOrWhiteSpace([string]$descProp.Value)) {
        return [string]$descProp.Value
    }

    return ''
}

function Invoke-TelegramSendMessage {
    [CmdletBinding()]
    [OutputType([TelegramSendResult])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$MessageText,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [RuntimeSecrets]$Secrets
    )

    $botToken = if ($null -ne $Secrets.TelegramBotToken) { $Secrets.TelegramBotToken } else { '' }
    if ([string]::IsNullOrWhiteSpace($botToken)) {
        return Initialize-TelegramSendResult -Success $false -StatusCode 0 -ErrorMessage 'Telegram BotToken is missing.'
    }

    if ([string]::IsNullOrWhiteSpace($MessageText)) {
        return Initialize-TelegramSendResult -Success $false -StatusCode 0 -ErrorMessage 'Telegram message text is empty.'
    }

    $chatId = if (-not [string]::IsNullOrWhiteSpace($Secrets.ChatIdOverride)) {
        $Secrets.ChatIdOverride.Trim()
    }
    else {
        $Config.Telegram.ChatId.Trim()
    }
    if ([string]::IsNullOrWhiteSpace($chatId)) {
        return Initialize-TelegramSendResult -Success $false -StatusCode 0 -ErrorMessage 'Telegram ChatId is missing.'
    }

    [Nullable[int]]$threadId = if ($null -ne $Secrets.ThreadIdOverride) {
        $Secrets.ThreadIdOverride
    }
    else {
        $Config.Telegram.ThreadId
    }

    $apiBaseUrl = if ([string]::IsNullOrWhiteSpace($Config.Telegram.ApiBaseUrl)) {
        'https://api.telegram.org'
    }
    else {
        $Config.Telegram.ApiBaseUrl.Trim().TrimEnd('/')
    }

    $payload = [ordered]@{
        chat_id                  = $chatId
        text                     = $MessageText
        disable_web_page_preview = $true
    }
    if ($null -ne $threadId -and [int]$threadId -gt 0 -and [int]$threadId -ne 1) {
        $payload['message_thread_id'] = [int]$threadId
    }

    $jsonBody = $payload | ConvertTo-Json -Compress -Depth 4
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($jsonBody)
    $uri = "$apiBaseUrl/bot$botToken/sendMessage"

    $maxRetries = [math]::Max(0, $Config.Telegram.MaxRetries)
    $maxAttempts = 1 + $maxRetries
    $timeoutSeconds = [math]::Max(1, $Config.Telegram.TimeoutSeconds)
    $maxRetryDelaySeconds = 30

    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $statusCode = 0
        $responseHeaders = $null

        try {
            $irmParams = @{
                Uri                      = $uri
                Method                   = 'Post'
                Body                     = $bodyBytes
                ContentType              = 'application/json; charset=utf-8'
                ConnectionTimeoutSeconds = $timeoutSeconds
                OperationTimeoutSeconds  = $timeoutSeconds
                SkipHttpErrorCheck       = $true
                StatusCodeVariable       = 'statusCode'
                ResponseHeadersVariable  = 'responseHeaders'
                ErrorAction              = 'Stop'
            }
            if ($uri.StartsWith('https://', [System.StringComparison]::OrdinalIgnoreCase)) {
                $irmParams['SslProtocol'] = [Microsoft.PowerShell.Commands.WebSslProtocol]'Tls12, Tls13'
            }

            $response = Invoke-RestMethod @irmParams

            if ($statusCode -ge 200 -and $statusCode -lt 300) {
                $okProp = if ($null -ne $response -and $response -isnot [string]) {
                    $response.PSObject.Properties['ok']
                }
                else {
                    $null
                }
                if ($null -ne $okProp -and $okProp.Value -eq $false) {
                    $desc = Get-TelegramResponseErrorDescription -ResponseBody $response
                    $rawErr = if ([string]::IsNullOrWhiteSpace($desc)) {
                        "Telegram API returned ok=false with HTTP $statusCode."
                    }
                    else {
                        "Telegram API returned ok=false (HTTP $statusCode): $desc"
                    }
                    $safeErr = Protect-TelegramToken -Text $rawErr -BotToken $botToken
                    return Initialize-TelegramSendResult -Success $false -StatusCode $statusCode -ErrorMessage $safeErr
                }

                return Initialize-TelegramSendResult -Success $true -StatusCode $statusCode
            }

            $desc = Get-TelegramResponseErrorDescription -ResponseBody $response
            $rawErr = if ([string]::IsNullOrWhiteSpace($desc)) {
                "Telegram API returned HTTP $statusCode."
            }
            else {
                "Telegram API returned HTTP ${statusCode}: $desc"
            }
            $safeErr = Protect-TelegramToken -Text $rawErr -BotToken $botToken

            if ($statusCode -eq 429) {
                $retryAfter = Get-RetryAfterSecondsFromResponse -ResponseBody $response -ResponseHeaders $responseHeaders
                if ($attempt -lt $maxAttempts) {
                    $delaySeconds = if ($null -ne $retryAfter -and $retryAfter -gt 0) {
                        [math]::Min([int]$retryAfter, $maxRetryDelaySeconds)
                    }
                    else {
                        [math]::Min($attempt, $maxRetryDelaySeconds)
                    }
                    Start-Sleep -Seconds $delaySeconds
                    continue
                }
                return Initialize-TelegramSendResult -Success $false -StatusCode $statusCode -RetryAfterSeconds $retryAfter -ErrorMessage $safeErr
            }

            if (($statusCode -ge 500 -and $statusCode -lt 600) -or $statusCode -eq 408) {
                if ($attempt -lt $maxAttempts) {
                    $delaySeconds = [math]::Min($attempt, $maxRetryDelaySeconds)
                    Start-Sleep -Seconds $delaySeconds
                    continue
                }
                return Initialize-TelegramSendResult -Success $false -StatusCode $statusCode -ErrorMessage $safeErr
            }

            return Initialize-TelegramSendResult -Success $false -StatusCode $statusCode -ErrorMessage $safeErr
        }
        catch {
            $errParts = [System.Collections.Generic.List[string]]::new()
            if (-not [string]::IsNullOrWhiteSpace($_.Exception.Message)) {
                $errParts.Add($_.Exception.Message)
            }
            if ($null -ne $_.Exception.InnerException -and -not [string]::IsNullOrWhiteSpace($_.Exception.InnerException.Message)) {
                if ($_.Exception.InnerException.Message -ne $_.Exception.Message) {
                    $errParts.Add($_.Exception.InnerException.Message)
                }
            }
            $rawErr = if ($errParts.Count -gt 0) {
                $errParts -join ' | '
            }
            else {
                'Unknown transport error while calling Telegram API.'
            }
            $safeErr = Protect-TelegramToken -Text $rawErr -BotToken $botToken

            if ($attempt -lt $maxAttempts) {
                $delaySeconds = [math]::Min($attempt, $maxRetryDelaySeconds)
                Start-Sleep -Seconds $delaySeconds
                continue
            }

            return Initialize-TelegramSendResult -Success $false -StatusCode $statusCode -ErrorMessage $safeErr
        }
    }

    return Initialize-TelegramSendResult -Success $false -StatusCode 0 -ErrorMessage 'Telegram send exhausted all attempts without a result.'
}

function Send-TelegramAlertBatch {
    <#
    .SYNOPSIS
        Sends batched AlertAction[] to Telegram Bot API sendMessage with retry/429 handling and zero token leakage.
    #>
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

    if ($null -eq $Actions -or $Actions.Count -eq 0) {
        return Initialize-TelegramSendResult -Success $false -StatusCode 0 -ErrorMessage 'No alert actions provided to Send-TelegramAlertBatch.'
    }

    $messageText = Format-AlertMessage -Actions $Actions -Config $Config
    return Invoke-TelegramSendMessage -MessageText $messageText -Config $Config -Secrets $Secrets
}

function Send-TelegramTestAlert {
    <#
    .SYNOPSIS
        Sends a diagnostic test alert to the configured Telegram chat/thread to verify delivery.
    #>
    [CmdletBinding()]
    [OutputType([TelegramSendResult])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [RuntimeSecrets]$Secrets
    )

    $hostLabel = if ([string]::IsNullOrWhiteSpace($Config.HostLabel)) { 'UNKNOWN-HOST' } else { $Config.HostLabel }
    $testMessage = "[TEST] ThermalMonitor on ${hostLabel}: тестовое уведомление в топик Alerts"
    return Invoke-TelegramSendMessage -MessageText $testMessage -Config $Config -Secrets $Secrets
}
