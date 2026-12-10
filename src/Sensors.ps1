#Requires -Version 7.4
Set-StrictMode -Version Latest

if (-not ('MonitorConfig' -as [type])) {
    . (Join-Path $PSScriptRoot 'Contracts.ps1')
}

function Resolve-LhmDllPath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ConfiguredPath
    )

    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $candidatePath = if ([System.IO.Path]::IsPathRooted($ConfiguredPath)) {
        $ConfiguredPath
    }
    else {
        Join-Path -Path $repoRoot -ChildPath $ConfiguredPath
    }

    if (-not (Test-Path -LiteralPath $candidatePath -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("LibreHardwareMonitorLib.dll not found at: $candidatePath", $candidatePath)
    }

    return (Resolve-Path -LiteralPath $candidatePath -ErrorAction Stop).Path
}

function Initialize-LhmVisitorType {
    [CmdletBinding()]
    [OutputType([type])]
    param(
        [Parameter(Mandatory)]
        [System.Reflection.Assembly]$LhmAssembly
    )

    $existingType = 'ThermalMonitor.LhmUpdateVisitor' -as [type]
    if ($null -ne $existingType) {
        return $existingType
    }

    $visitorSource = @'
using LibreHardwareMonitor.Hardware;

namespace ThermalMonitor
{
    public sealed class LhmUpdateVisitor : IVisitor
    {
        public void VisitComputer(IComputer computer)
        {
            if (computer != null)
            {
                computer.Traverse(this);
            }
        }

        public void VisitHardware(IHardware hardware)
        {
            if (hardware == null)
            {
                return;
            }

            hardware.Update();
            foreach (IHardware subHardware in hardware.SubHardware)
            {
                subHardware.Accept(this);
            }
        }

        public void VisitSensor(ISensor sensor)
        {
        }

        public void VisitParameter(IParameter parameter)
        {
        }
    }
}
'@

    Add-Type -TypeDefinition $visitorSource -ReferencedAssemblies @($LhmAssembly.Location) -CompilerOptions '/nowarn:1701' -ErrorAction Stop
    return ('ThermalMonitor.LhmUpdateVisitor' -as [type])
}

function Test-SensorFiltered {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$SensorName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$SensorIdentifier,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$HardwareName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$HardwareIdentifier,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$SensorKey,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    if ($null -ne $Config.ExcludeSensorPatterns) {
        foreach ($pattern in $Config.ExcludeSensorPatterns) {
            if ([string]::IsNullOrWhiteSpace($pattern)) {
                continue
            }
            if (
                $SensorName -match $pattern -or
                $SensorIdentifier -match $pattern -or
                $HardwareName -match $pattern -or
                $HardwareIdentifier -match $pattern
            ) {
                return $true
            }
        }
    }

    if ($null -ne $Config.SensorOverrides) {
        foreach ($override in $Config.SensorOverrides) {
            if (-not $override.Disabled) {
                continue
            }
            if ([string]::IsNullOrWhiteSpace($override.IdentifierPattern)) {
                continue
            }
            if (
                $SensorIdentifier -match $override.IdentifierPattern -or
                $SensorKey -match $override.IdentifierPattern
            ) {
                return $true
            }
        }
    }

    return $false
}

function Add-HardwareTemperatureReading {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [object]$Hardware,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [datetimeoffset]$Timestamp,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[SensorReading]]$Readings,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.HashSet[object]]$VisitedHardware
    )

    if (-not $VisitedHardware.Add($Hardware)) {
        return
    }

    $hwName = [string]$Hardware.Name
    $hwId = [string]$Hardware.Identifier
    $hwTypeStr = [string]$Hardware.HardwareType
    $category = Resolve-SensorCategory -HardwareType $hwTypeStr

    if ($null -ne $Hardware.Sensors) {
        foreach ($sensor in $Hardware.Sensors) {
            if ($sensor.SensorType -ne [LibreHardwareMonitor.Hardware.SensorType]::Temperature) {
                continue
            }
            if ($null -eq $sensor.Value) {
                continue
            }

            $rawValue = [float]$sensor.Value
            if ([float]::IsNaN($rawValue) -or [float]::IsInfinity($rawValue)) {
                continue
            }

            $valueC = [double]$rawValue
            if ($valueC -le $Config.MinValidTempC -or $valueC -ge $Config.MaxValidTempC) {
                continue
            }

            $sensorName = [string]$sensor.Name
            $sensorId = [string]$sensor.Identifier
            $sensorKey = "$hwId|$sensorId"

            $isFiltered = Test-SensorFiltered `
                -SensorName $sensorName `
                -SensorIdentifier $sensorId `
                -HardwareName $hwName `
                -HardwareIdentifier $hwId `
                -SensorKey $sensorKey `
                -Config $Config

            if ($isFiltered) {
                continue
            }

            $reading = [SensorReading]::new()
            $reading.SensorKey = $sensorKey
            $reading.HardwareName = $hwName
            $reading.HardwareIdentifier = $hwId
            $reading.HardwareType = $hwTypeStr
            $reading.SensorName = $sensorName
            $reading.SensorIdentifier = $sensorId
            $reading.Category = $category
            $reading.ValueC = [Math]::Round($valueC, 2)
            $reading.Timestamp = $Timestamp
            $reading.Source = 'LibreHardwareMonitor'
            $Readings.Add($reading)
        }
    }

    if ($null -ne $Hardware.SubHardware) {
        foreach ($subHardware in $Hardware.SubHardware) {
            if ($null -ne $subHardware) {
                Add-HardwareTemperatureReading `
                    -Hardware $subHardware `
                    -Config $Config `
                    -Timestamp $Timestamp `
                    -Readings $Readings `
                    -VisitedHardware $VisitedHardware
            }
        }
    }
}

function Invoke-NvidiaSmiTemperatureFallback {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [datetimeoffset]$Timestamp,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[SensorReading]]$Readings,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$Diagnostics
    )

    $nvidiaCmd = Get-Command -Name 'nvidia-smi' -ErrorAction SilentlyContinue
    if ($null -eq $nvidiaCmd) {
        $Diagnostics.Add('LibreHardwareMonitor returned no GPU temperature readings and nvidia-smi was not found in PATH.')
        return $false
    }

    try {
        $rawOutput = & $nvidiaCmd.Source '--query-gpu=name,temperature.gpu' '--format=csv,noheader,nounits' 2>&1
        $exitCode = $LASTEXITCODE
    }
    catch {
        $Diagnostics.Add("nvidia-smi fallback execution failed: $($_.Exception.Message)")
        return $false
    }

    $outputLines = @($rawOutput | ForEach-Object { $_.ToString() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($exitCode -ne 0) {
        $detail = if ($outputLines.Count -gt 0) { $outputLines -join ' ' } else { 'no error output' }
        $Diagnostics.Add("nvidia-smi fallback failed with exit code $($exitCode): $detail")
        return $false
    }

    $addedAny = $false
    $gpuIndex = 0
    foreach ($line in $outputLines) {
        $trimmed = $line.Trim()
        $commaIdx = $trimmed.LastIndexOf(',')
        if ($commaIdx -lt 1 -or $commaIdx -ge ($trimmed.Length - 1)) {
            $gpuIndex++
            continue
        }

        $gpuName = $trimmed.Substring(0, $commaIdx).Trim()
        $tempText = $trimmed.Substring($commaIdx + 1).Trim()

        [double]$gpuTemp = 0.0
        $parsed = [double]::TryParse(
            $tempText,
            [System.Globalization.NumberStyles]::Float,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [ref]$gpuTemp
        )
        if (-not $parsed -or [double]::IsNaN($gpuTemp) -or [double]::IsInfinity($gpuTemp)) {
            $gpuIndex++
            continue
        }
        if ($gpuTemp -le $Config.MinValidTempC -or $gpuTemp -ge $Config.MaxValidTempC) {
            $gpuIndex++
            continue
        }

        $hwId = "/nvidia-smi/gpu/$gpuIndex"
        $sensorId = "/nvidia-smi/gpu/$gpuIndex/temperature/0"
        $sensorKey = "$hwId|$sensorId"
        $sensorName = 'GPU Core'

        $isFiltered = Test-SensorFiltered `
            -SensorName $sensorName `
            -SensorIdentifier $sensorId `
            -HardwareName $gpuName `
            -HardwareIdentifier $hwId `
            -SensorKey $sensorKey `
            -Config $Config

        if (-not $isFiltered) {
            $reading = [SensorReading]::new()
            $reading.SensorKey = $sensorKey
            $reading.HardwareName = $gpuName
            $reading.HardwareIdentifier = $hwId
            $reading.HardwareType = 'GpuNvidia'
            $reading.SensorName = $sensorName
            $reading.SensorIdentifier = $sensorId
            $reading.Category = [SensorCategory]::Gpu
            $reading.ValueC = [Math]::Round($gpuTemp, 2)
            $reading.Timestamp = $Timestamp
            $reading.Source = 'nvidia-smi'
            $Readings.Add($reading)
            $addedAny = $true
        }

        $gpuIndex++
    }

    if (-not $addedAny) {
        $Diagnostics.Add('nvidia-smi fallback returned no valid GPU temperature readings within configured bounds/filters.')
    }

    return $addedAny
}

function Test-IsAdministrator {
    <#
    .SYNOPSIS
        Returns $true when the current process runs with elevated Windows administrator privileges.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Resolve-SensorCategory {
    <#
    .SYNOPSIS
        Maps a LibreHardwareMonitor HardwareType string to SensorCategory (Cpu, Gpu, Storage, Other).
    #>
    [CmdletBinding()]
    [OutputType([SensorCategory])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$HardwareType
    )

    switch ($HardwareType.Trim()) {
        'Cpu' { return [SensorCategory]::Cpu }
        'GpuNvidia' { return [SensorCategory]::Gpu }
        'GpuAmd' { return [SensorCategory]::Gpu }
        'GpuIntel' { return [SensorCategory]::Gpu }
        'Storage' { return [SensorCategory]::Storage }
        default { return [SensorCategory]::Other }
    }
}

function Initialize-SensorProvider {
    <#
    .SYNOPSIS
        Loads LibreHardwareMonitorLib.dll and opens a long-lived Computer sensor provider handle.
    #>
    [CmdletBinding()]
    [OutputType([psobject])]
    param(
        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    $resolvedDllPath = Resolve-LhmDllPath -ConfiguredPath $Config.LhmDllPath

    $lhmAssembly = [System.AppDomain]::CurrentDomain.GetAssemblies() |
        Where-Object { $_.GetName().Name -eq 'LibreHardwareMonitorLib' } |
        Select-Object -First 1

    if ($null -eq $lhmAssembly) {
        $lhmAssembly = [System.Reflection.Assembly]::LoadFrom($resolvedDllPath)
    }

    if (-not ('LibreHardwareMonitor.Hardware.Computer' -as [type]) -or -not ('LibreHardwareMonitor.Hardware.IVisitor' -as [type])) {
        throw [System.TypeLoadException]::new("Loaded assembly '$resolvedDllPath' does not expose LibreHardwareMonitor.Hardware.Computer and IVisitor.")
    }

    $visitorType = Initialize-LhmVisitorType -LhmAssembly $lhmAssembly
    $visitor = [System.Activator]::CreateInstance($visitorType)

    $computer = [LibreHardwareMonitor.Hardware.Computer]::new()
    $computer.IsCpuEnabled = $true
    $computer.IsGpuEnabled = $true
    $computer.IsMotherboardEnabled = $true
    $computer.IsStorageEnabled = $true
    $computer.IsMemoryEnabled = $true
    $computer.IsControllerEnabled = $true

    $opened = $false
    try {
        $computer.Open()
        $opened = $true
        $computer.Accept($visitor)
    }
    catch {
        if ($opened) {
            try {
                $computer.Close()
            }
            catch {
                Write-Warning "Failed to close LibreHardwareMonitor Computer after initialization error: $($_.Exception.Message)"
            }
        }
        throw
    }

    return [pscustomobject]@{
        Computer        = $computer
        Visitor         = $visitor
        IsAdministrator = (Test-IsAdministrator)
        DllPath         = $resolvedDllPath
    }
}

function Read-TemperatureSensorBatch {
    <#
    .SYNOPSIS
        Polls temperature sensors from the active provider, applies validity bounds, exclude patterns, and optional nvidia-smi fallback.
    #>
    [CmdletBinding()]
    [OutputType([SensorProbeResult])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Provider,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config
    )

    $computerProp = $Provider.PSObject.Properties['Computer']
    $visitorProp = $Provider.PSObject.Properties['Visitor']
    if ($null -eq $computerProp -or $null -eq $computerProp.Value -or $null -eq $visitorProp -or $null -eq $visitorProp.Value) {
        throw [System.ArgumentException]::new('Provider must expose initialized Computer and Visitor handles.', 'Provider')
    }

    $computer = $computerProp.Value
    $visitor = $visitorProp.Value
    $computer.Accept($visitor)

    $now = [datetimeoffset]::UtcNow
    $readings = [System.Collections.Generic.List[SensorReading]]::new()
    $diagnostics = [System.Collections.Generic.List[string]]::new()
    $visitedHardware = [System.Collections.Generic.HashSet[object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)

    if ($null -ne $computer.Hardware) {
        foreach ($hardware in $computer.Hardware) {
            if ($null -ne $hardware) {
                Add-HardwareTemperatureReading `
                    -Hardware $hardware `
                    -Config $Config `
                    -Timestamp $now `
                    -Readings $readings `
                    -VisitedHardware $visitedHardware
            }
        }
    }

    $hasGpuReading = $false
    foreach ($reading in $readings) {
        if ($reading.Category -eq [SensorCategory]::Gpu) {
            $hasGpuReading = $true
            break
        }
    }

    $usedNvidiaFallback = $false
    if ($Config.EnableNvidiaSmiFallback -and -not $hasGpuReading) {
        $usedNvidiaFallback = Invoke-NvidiaSmiTemperatureFallback `
            -Config $Config `
            -Timestamp $now `
            -Readings $readings `
            -Diagnostics $diagnostics
    }

    $hasCpuReading = $false
    $hasAnyGpuReading = $false
    foreach ($reading in $readings) {
        if ($reading.Category -eq [SensorCategory]::Cpu) {
            $hasCpuReading = $true
        }
        elseif ($reading.Category -eq [SensorCategory]::Gpu) {
            $hasAnyGpuReading = $true
        }
    }

    $isAdmin = Test-IsAdministrator
    if (-not $isAdmin) {
        $diagnostics.Add('Process is not running as Administrator; LibreHardwareMonitor cannot read CPU MSR, SuperIO/EC, or NVMe SMART temperature sensors.')
    }
    if (-not $hasCpuReading) {
        $diagnostics.Add('No valid CPU temperature readings were collected from LibreHardwareMonitor.')
    }
    if (-not $hasAnyGpuReading) {
        $diagnostics.Add('No valid GPU temperature readings were collected from LibreHardwareMonitor or fallback.')
    }

    $result = [SensorProbeResult]::new()
    $result.Readings = $readings.ToArray()
    $result.IsAdministrator = $isAdmin
    $result.UsedNvidiaFallback = $usedNvidiaFallback
    $result.Diagnostics = $diagnostics.ToArray()
    return $result
}

function Close-SensorProvider {
    <#
    .SYNOPSIS
        Safely closes the LibreHardwareMonitor Computer handle and releases kernel driver resources.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter()]
        [psobject]$Provider
    )

    if ($null -eq $Provider) {
        return
    }

    $computerProp = $Provider.PSObject.Properties['Computer']
    if ($null -ne $computerProp -and $null -ne $computerProp.Value) {
        try {
            $computerProp.Value.Close()
        }
        catch {
            Write-Warning "Failed to close LibreHardwareMonitor Computer handle: $($_.Exception.Message)"
        }
    }
}
