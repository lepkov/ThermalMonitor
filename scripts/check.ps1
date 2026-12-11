#Requires -Version 7.4
<#
.SYNOPSIS
    Unified verification script: PowerShell AST/typecheck + PSScriptAnalyzer lint + pre-commit-gate.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path $PSScriptRoot -Parent
Push-Location $repoRoot
try {
    Write-Output '=== [1/3] PowerShell AST & Contract Typecheck ==='
    $psFiles = Get-ChildItem -Path @('src', 'scripts') -Filter '*.ps1' -Recurse -File -ErrorAction Stop
    if (Test-Path -LiteralPath 'tests' -PathType Container) {
        $psFiles += Get-ChildItem -Path 'tests' -Filter '*.ps1' -Recurse -File
    }

    $parseFailures = [System.Collections.Generic.List[string]]::new()
    foreach ($file in $psFiles) {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        foreach ($err in $errors) {
            $parseFailures.Add("$($file.FullName):$($err.Extent.StartLineNumber): $($err.Message)")
        }
    }
    if ($parseFailures.Count -gt 0) {
        $parseFailures | ForEach-Object { Write-Error $_ -ErrorAction Continue }
        throw [System.InvalidOperationException]::new("AST parse check failed with $($parseFailures.Count) error(s).")
    }
    Write-Output "AST parse passed ($($psFiles.Count) files)."

    $typecheckSnippet = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. .\src\Contracts.ps1
. .\src\Sensors.ps1
. .\src\AlertEngine.ps1
. .\src\TelegramNotifier.ps1
. .\src\ConsoleTrayUI.ps1
$null = Get-Command .\src\ThermalMonitor.ps1 -ErrorAction Stop
$null = Get-Command .\scripts\Install-Task.ps1 -ErrorAction Stop
$null = Get-Command .\scripts\Uninstall-Task.ps1 -ErrorAction Stop
$cfg = Import-MonitorConfig -Path .\config\monitor.config.json
if ($cfg.HostLabel -ne 'LPKV-MSI-LAPTOP') {
    throw "Unexpected HostLabel: $($cfg.HostLabel)"
}
'@
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($typecheckSnippet))
    pwsh -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded
    if ($LASTEXITCODE -ne 0) {
        throw [System.InvalidOperationException]::new("Contract typecheck failed with exit code $LASTEXITCODE.")
    }
    Write-Output 'Contract & config typecheck passed.'

    Write-Output '=== [2/3] PSScriptAnalyzer Lint ==='
    if (-not (Get-Module -ListAvailable -Name 'PSScriptAnalyzer')) {
        throw [System.InvalidOperationException]::new('PSScriptAnalyzer module is not installed. Run: Install-PSResource PSScriptAnalyzer -Scope CurrentUser')
    }
    Import-Module PSScriptAnalyzer -ErrorAction Stop
    $settingsPath = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
    $lintPaths = @('src', 'scripts')
    if (Test-Path -LiteralPath 'tests' -PathType Container) {
        $lintPaths += 'tests'
    }
    $findings = foreach ($dir in $lintPaths) {
        Invoke-ScriptAnalyzer -Path (Join-Path $repoRoot $dir) -Recurse -Settings $settingsPath
    }
    $findingsArray = @($findings)
    if ($findingsArray.Count -gt 0) {
        $findingsArray | Format-Table -Property Severity, RuleName, ScriptName, Line, Message -AutoSize | Out-String | Write-Warning
        throw [System.InvalidOperationException]::new("PSScriptAnalyzer reported $($findingsArray.Count) finding(s).")
    }
    Write-Output 'PSScriptAnalyzer passed (0 findings).'

    Write-Output '=== [3/3] Pre-commit Gate ==='
    python (Join-Path $repoRoot 'scripts\pre-commit-gate.py') --all
    if ($LASTEXITCODE -ne 0) {
        throw [System.InvalidOperationException]::new("pre-commit-gate.py failed with exit code $LASTEXITCODE.")
    }

    Write-Output 'ALL CHECKS PASSED.'
}
finally {
    Pop-Location
}
