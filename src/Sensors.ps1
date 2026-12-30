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

function Initialize-PawnIoNativeType {
    [CmdletBinding()]
    [OutputType([type])]
    param()

    $existingType = 'ThermalMonitor.PawnIoNative' -as [type]
    if ($null -ne $existingType) {
        return $existingType
    }

    $nativeSource = @'
using System;
using System.Runtime.InteropServices;

namespace ThermalMonitor
{
    public static class PawnIoNative
    {
        private static IntPtr _lib = IntPtr.Zero;

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int OpenFn(out IntPtr handle);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int LoadFn(IntPtr handle, byte[] blob, UIntPtr size);

        [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
        private delegate int ExecuteFn(
            IntPtr handle,
            string name,
            ulong[] input,
            UIntPtr inSize,
            ulong[] output,
            UIntPtr outSize,
            out UIntPtr returnSize);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int CloseFn(IntPtr handle);

        private static OpenFn _open;
        private static LoadFn _load;
        private static ExecuteFn _execute;
        private static CloseFn _close;

        public static void EnsureLoaded(string dllPath)
        {
            if (_lib != IntPtr.Zero)
            {
                return;
            }

            _lib = NativeLibrary.Load(dllPath);
            _open = Marshal.GetDelegateForFunctionPointer<OpenFn>(NativeLibrary.GetExport(_lib, "pawnio_open"));
            _load = Marshal.GetDelegateForFunctionPointer<LoadFn>(NativeLibrary.GetExport(_lib, "pawnio_load"));
            _execute = Marshal.GetDelegateForFunctionPointer<ExecuteFn>(NativeLibrary.GetExport(_lib, "pawnio_execute"));
            _close = Marshal.GetDelegateForFunctionPointer<CloseFn>(NativeLibrary.GetExport(_lib, "pawnio_close"));
        }

        public static IntPtr Open()
        {
            IntPtr handle;
            int hr = _open(out handle);
            if (hr < 0)
            {
                Marshal.ThrowExceptionForHR(hr);
            }
            return handle;
        }

        public static void Load(IntPtr handle, byte[] blob)
        {
            int hr = _load(handle, blob, (UIntPtr)blob.Length);
            if (hr < 0)
            {
                Marshal.ThrowExceptionForHR(hr);
            }
        }

        public static ulong[] Execute(IntPtr handle, string name, ulong[] input, int outCount)
        {
            ulong[] outBuf = new ulong[outCount];
            ulong[] inBuf = input ?? Array.Empty<ulong>();
            UIntPtr returnSize;
            int hr = _execute(
                handle,
                name,
                inBuf,
                (UIntPtr)inBuf.Length,
                outBuf,
                (UIntPtr)outCount,
                out returnSize);
            if (hr < 0)
            {
                Marshal.ThrowExceptionForHR(hr);
            }
            return outBuf;
        }

        public static void Close(IntPtr handle)
        {
            if (handle != IntPtr.Zero && _close != null)
            {
                _close(handle);
            }
        }
    }
}
'@

    Add-Type -TypeDefinition $nativeSource -ErrorAction Stop
    return ('ThermalMonitor.PawnIoNative' -as [type])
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

function Add-ValidatedSensorReading {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$HardwareName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$HardwareIdentifier,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$HardwareType,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$SensorName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$SensorIdentifier,

        [Parameter(Mandatory)]
        [SensorCategory]$Category,

        [Parameter(Mandatory)]
        [double]$ValueC,

        [Parameter(Mandatory)]
        [datetimeoffset]$Timestamp,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Source,

        [Parameter(Mandatory)]
        [MonitorConfig]$Config,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[SensorReading]]$Readings
    )

    if ([double]::IsNaN($ValueC) -or [double]::IsInfinity($ValueC)) {
        return $false
    }
    if ($ValueC -le $Config.MinValidTempC -or $ValueC -ge $Config.MaxValidTempC) {
        return $false
    }

    $sensorKey = "$HardwareIdentifier|$SensorIdentifier"
    $isFiltered = Test-SensorFiltered `
        -SensorName $SensorName `
        -SensorIdentifier $SensorIdentifier `
        -HardwareName $HardwareName `
        -HardwareIdentifier $HardwareIdentifier `
        -SensorKey $sensorKey `
        -Config $Config

    if ($isFiltered) {
        return $false
    }

    $reading = [SensorReading]::new()
    $reading.SensorKey = $sensorKey
    $reading.HardwareName = $HardwareName
    $reading.HardwareIdentifier = $HardwareIdentifier
    $reading.HardwareType = $HardwareType
    $reading.SensorName = $SensorName
    $reading.SensorIdentifier = $SensorIdentifier
    $reading.Category = $Category
    $reading.ValueC = [Math]::Round($ValueC, 2)
    $reading.Timestamp = $Timestamp
    $reading.Source = $Source
    $Readings.Add($reading)
    return $true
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

            [void](Add-ValidatedSensorReading `
                -HardwareName $hwName `
                -HardwareIdentifier $hwId `
                -HardwareType $hwTypeStr `
                -SensorName ([string]$sensor.Name) `
                -SensorIdentifier ([string]$sensor.Identifier) `
                -Category $category `
                -ValueC ([double]$rawValue) `
                -Timestamp $Timestamp `
                -Source 'LibreHardwareMonitor' `
                -Config $Config `
                -Readings $Readings)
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
        if ($parsed) {
            $hwId = "/nvidia-smi/gpu/$gpuIndex"
            $sensorId = "/nvidia-smi/gpu/$gpuIndex/temperature/0"
            if (Add-ValidatedSensorReading `
                -HardwareName $gpuName `
                -HardwareIdentifier $hwId `
                -HardwareType 'GpuNvidia' `
                -SensorName 'GPU Core' `
                -SensorIdentifier $sensorId `
                -Category ([SensorCategory]::Gpu) `
                -ValueC $gpuTemp `
                -Timestamp $Timestamp `
                -Source 'nvidia-smi' `
                -Config $Config `
                -Readings $Readings) {
                $addedAny = $true
            }
        }

        $gpuIndex++
    }

    if (-not $addedAny) {
        $Diagnostics.Add('nvidia-smi fallback returned no valid GPU temperature readings within configured bounds/filters.')
    }

    return $addedAny
}

function Resolve-SmartctlExecutablePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $vendored = Join-Path $repoRoot 'lib\smartmontools\smartctl.exe'
    if (Test-Path -LiteralPath $vendored -PathType Leaf) {
        return $vendored
    }

    $cmd = Get-Command -Name 'smartctl' -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        return $cmd.Source
    }

    return ''
}

function Get-SmartctlTemperatureFromJson {
    [CmdletBinding()]
    [OutputType([Nullable[double]])]
    param(
        [Parameter(Mandatory)]
        [psobject]$SmartJson
    )

    $tempProp = $SmartJson.PSObject.Properties['temperature']
    if ($null -ne $tempProp -and $null -ne $tempProp.Value) {
        $curProp = $tempProp.Value.PSObject.Properties['current']
        if ($null -ne $curProp -and $null -ne $curProp.Value) {
            return [double]$curProp.Value
        }
    }

    $nvmeProp = $SmartJson.PSObject.Properties['nvme_smart_health_information_log']
    if ($null -ne $nvmeProp -and $null -ne $nvmeProp.Value) {
        $nvmeTemp = $nvmeProp.Value.PSObject.Properties['temperature']
        if ($null -ne $nvmeTemp -and $null -ne $nvmeTemp.Value) {
            return [double]$nvmeTemp.Value
        }
    }

    $ataProp = $SmartJson.PSObject.Properties['ata_smart_attributes']
    if ($null -ne $ataProp -and $null -ne $ataProp.Value) {
        $tableProp = $ataProp.Value.PSObject.Properties['table']
        if ($null -ne $tableProp -and $null -ne $tableProp.Value) {
            foreach ($attrId in @(194, 190)) {
                $entry = @($tableProp.Value | Where-Object { $_.id -eq $attrId } | Select-Object -First 1)
                if ($entry.Count -gt 0 -and $null -ne $entry[0].raw -and $null -ne $entry[0].raw.value) {
                    $rawTemp = [int]([long]$entry[0].raw.value -band 0xFFL)
                    if ($rawTemp -gt 0) {
                        return [double]$rawTemp
                    }
                }
            }
        }
    }

    return $null
}

function Invoke-SmartctlProbe {
    [CmdletBinding()]
    [OutputType([psobject])]
    param(
        [Parameter(Mandatory)]
        [string]$SmartctlPath,

        [Parameter(Mandatory)]
        [string]$DevicePath
    )

    try {
        $rawOut = & $SmartctlPath '-j' '-A' '-i' $DevicePath 2>$null
        $jsonText = ($rawOut | ForEach-Object { $_.ToString() }) -join "`n"
        if ([string]::IsNullOrWhiteSpace($jsonText)) {
            return [pscustomobject]@{ Found = $false; ControllerUnavailable = $false }
        }
        $parsed = $jsonText | ConvertFrom-Json -ErrorAction Stop

        $controllerUnavailable = $false
        $smartctlMeta = $parsed.PSObject.Properties['smartctl']
        if ($null -ne $smartctlMeta -and $null -ne $smartctlMeta.Value) {
            $msgs = $smartctlMeta.Value.PSObject.Properties['messages']
            if ($null -ne $msgs -and $null -ne $msgs.Value) {
                $joined = ($msgs.Value | ForEach-Object { [string]$_.string }) -join ' '
                if ($joined -match 'access denied|No such file|Open failed') {
                    $controllerUnavailable = $true
                }
            }
        }

        $temp = Get-SmartctlTemperatureFromJson -SmartJson $parsed
        if ($null -eq $temp) {
            return [pscustomobject]@{ Found = $false; ControllerUnavailable = $controllerUnavailable }
        }

        $modelName = $DevicePath
        $modelProp = $parsed.PSObject.Properties['model_name']
        if ($null -ne $modelProp -and -not [string]::IsNullOrWhiteSpace([string]$modelProp.Value)) {
            $modelName = ([string]$modelProp.Value).Trim()
        }

        $serial = ''
        $serialProp = $parsed.PSObject.Properties['serial_number']
        if ($null -ne $serialProp -and -not [string]::IsNullOrWhiteSpace([string]$serialProp.Value)) {
            $serial = ([string]$serialProp.Value).Trim()
        }

        return [pscustomobject]@{
            Found                 = $true
            ControllerUnavailable = $false
            DevicePath            = $DevicePath
            ModelName             = $modelName
            Serial                = $serial
            TempC                 = [double]$temp
        }
    }
    catch {
        Write-Verbose "smartctl probe failed for ${DevicePath}: $($_.Exception.Message)"
        return [pscustomobject]@{ Found = $false; ControllerUnavailable = $false }
    }
}

function Add-StorageFallbackReading {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Provider,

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

    $smartctlPath = [string]$Provider.SmartctlPath
    $addedAny = $false
    $seenSerials = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    if (-not [string]::IsNullOrWhiteSpace($smartctlPath)) {
        if ($Provider.IsAdministrator) {
            $needDiscovery = (-not $Provider.SmartctlDiscovered) -or (
                @($Provider.SmartctlDevices).Count -eq 0 -and
                (([datetimeoffset]::UtcNow - $Provider.LastSmartctlDiscoveryAt).TotalSeconds -ge 60)
            )

            if ($needDiscovery) {
                $discovered = [System.Collections.Generic.List[string]]::new()
                $candidates = [System.Collections.Generic.List[string]]::new()

                try {
                    $scanRaw = & $smartctlPath '--scan' '-j' 2>$null
                    $scanText = ($scanRaw | ForEach-Object { $_.ToString() }) -join "`n"
                    if (-not [string]::IsNullOrWhiteSpace($scanText)) {
                        $scanObj = $scanText | ConvertFrom-Json -ErrorAction Stop
                        $devicesProp = $scanObj.PSObject.Properties['devices']
                        if ($null -ne $devicesProp -and $null -ne $devicesProp.Value) {
                            foreach ($dev in $devicesProp.Value) {
                                $nameProp = $dev.PSObject.Properties['name']
                                if ($null -ne $nameProp -and -not [string]::IsNullOrWhiteSpace([string]$nameProp.Value)) {
                                    $candidates.Add([string]$nameProp.Value)
                                }
                            }
                        }
                    }
                }
                catch {
                    Write-Verbose "smartctl --scan failed: $($_.Exception.Message)"
                }

                # Probe Intel RST / CSMI RAID physical drive slots (csmi0,0..3, csmi1,0..3)
                foreach ($ctrl in @(0, 1)) {
                    foreach ($port in 0..3) {
                        $csmiDev = "/dev/csmi$ctrl,$port"
                        $probeHit = Invoke-SmartctlProbe -SmartctlPath $smartctlPath -DevicePath $csmiDev
                        if ($probeHit.Found) {
                            $discovered.Add($csmiDev)
                            if (-not [string]::IsNullOrWhiteSpace($probeHit.Serial)) {
                                [void]$seenSerials.Add($probeHit.Serial)
                            }
                            $safeDev = ($csmiDev -replace '[^A-Za-z0-9_-]', '_').Trim('_')
                            $shortTag = $csmiDev -replace '^/dev/', ''
                            $sensorLabel = "SSD ($shortTag): $($probeHit.ModelName)"
                            if (Add-ValidatedSensorReading `
                                -HardwareName "$($probeHit.ModelName) ($csmiDev)" `
                                -HardwareIdentifier "/smartctl/$safeDev" `
                                -HardwareType 'Storage' `
                                -SensorName $sensorLabel `
                                -SensorIdentifier "/smartctl/$safeDev/temperature/0" `
                                -Category ([SensorCategory]::Storage) `
                                -ValueC $probeHit.TempC `
                                -Timestamp $Timestamp `
                                -Source 'smartctl' `
                                -Config $Config `
                                -Readings $Readings) {
                                $addedAny = $true
                            }
                        }
                        elseif ($probeHit.ControllerUnavailable) {
                            break
                        }
                    }
                }

                foreach ($cand in $candidates) {
                    if ($discovered.Contains($cand)) {
                        continue
                    }
                    $probeHit = Invoke-SmartctlProbe -SmartctlPath $smartctlPath -DevicePath $cand
                    if ($probeHit.Found) {
                        if (-not [string]::IsNullOrWhiteSpace($probeHit.Serial) -and -not $seenSerials.Add($probeHit.Serial)) {
                            continue
                        }
                        $discovered.Add($cand)
                        $safeDev = ($cand -replace '[^A-Za-z0-9_-]', '_').Trim('_')
                        $shortTag = $cand -replace '^/dev/', ''
                        $sensorLabel = "SSD ($shortTag): $($probeHit.ModelName)"
                        if (Add-ValidatedSensorReading `
                            -HardwareName "$($probeHit.ModelName) ($cand)" `
                            -HardwareIdentifier "/smartctl/$safeDev" `
                            -HardwareType 'Storage' `
                            -SensorName $sensorLabel `
                            -SensorIdentifier "/smartctl/$safeDev/temperature/0" `
                            -Category ([SensorCategory]::Storage) `
                            -ValueC $probeHit.TempC `
                            -Timestamp $Timestamp `
                            -Source 'smartctl' `
                            -Config $Config `
                            -Readings $Readings) {
                            $addedAny = $true
                        }
                    }
                }

                $Provider.SmartctlDevices = $discovered.ToArray()
                $Provider.SmartctlDiscovered = $true
                $Provider.LastSmartctlDiscoveryAt = [datetimeoffset]::UtcNow
                if ($addedAny -or @($Provider.SmartctlDevices).Count -gt 0) {
                    return
                }
            }
            elseif (@($Provider.SmartctlDevices).Count -gt 0) {
                foreach ($dev in $Provider.SmartctlDevices) {
                    $probeHit = Invoke-SmartctlProbe -SmartctlPath $smartctlPath -DevicePath $dev
                    if (-not $probeHit.Found) {
                        continue
                    }
                    if (-not [string]::IsNullOrWhiteSpace($probeHit.Serial) -and -not $seenSerials.Add($probeHit.Serial)) {
                        continue
                    }
                    $safeDev = ($dev -replace '[^A-Za-z0-9_-]', '_').Trim('_')
                    $shortTag = $dev -replace '^/dev/', ''
                    $sensorLabel = "SSD ($shortTag): $($probeHit.ModelName)"
                    if (Add-ValidatedSensorReading `
                        -HardwareName "$($probeHit.ModelName) ($dev)" `
                        -HardwareIdentifier "/smartctl/$safeDev" `
                        -HardwareType 'Storage' `
                        -SensorName $sensorLabel `
                        -SensorIdentifier "/smartctl/$safeDev/temperature/0" `
                        -Category ([SensorCategory]::Storage) `
                        -ValueC $probeHit.TempC `
                        -Timestamp $Timestamp `
                        -Source 'smartctl' `
                        -Config $Config `
                        -Readings $Readings) {
                        $addedAny = $true
                    }
                }
                if ($addedAny) {
                    return
                }
            }
        }
    }

    if ($Provider.IsAdministrator -and -not $addedAny) {
        try {
            $disks = Get-PhysicalDisk -ErrorAction SilentlyContinue
            $idx = 0
            foreach ($disk in $disks) {
                $rel = $disk | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
                if ($null -ne $rel -and $null -ne $rel.Temperature) {
                    $tempVal = [double]$rel.Temperature
                    $hwName = if ([string]::IsNullOrWhiteSpace($disk.FriendlyName)) { "Disk $idx" } else { [string]$disk.FriendlyName }
                    if (Add-ValidatedSensorReading `
                        -HardwareName $hwName `
                        -HardwareIdentifier "/win-storage/$idx" `
                        -HardwareType 'Storage' `
                        -SensorName "SSD #${idx}: $hwName" `
                        -SensorIdentifier "/win-storage/$idx/temperature/0" `
                        -Category ([SensorCategory]::Storage) `
                        -ValueC $tempVal `
                        -Timestamp $Timestamp `
                        -Source 'WindowsStorage' `
                        -Config $Config `
                        -Readings $Readings) {
                        $addedAny = $true
                    }
                }
                $idx++
            }
        }
        catch {
            $Diagnostics.Add("Windows Storage reliability temperature check failed: $($_.Exception.Message)")
        }
    }

    if (-not $addedAny -and -not $Provider.IsAdministrator) {
        $Diagnostics.Add('Storage NVMe SMART/CSMI temperatures require Administrator privileges.')
    }
}

function Add-PawnIoPchTemperatureReading {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Provider,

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

    if ($Provider.PawnIoPchHandle -eq [IntPtr]::Zero) {
        return
    }

    try {
        $out = [ThermalMonitor.PawnIoNative]::Execute($Provider.PawnIoPchHandle, 'ioctl_read_raw', [ulong[]]@(), 2)
        $raw = [uint64]$out[0]
        $route = [uint64]$out[1]

        [double]$pchTemp = [double]::NaN
        if ($route -eq 2UL) {
            $valBits = [int]($raw -band 0x1FFUL)
            $isValid = (($raw -band 0x200UL) -ne 0UL) -and ($valBits -gt 0) -and ($valBits -lt 0x1FF)
            if ($isValid) {
                $pchTemp = [double]$valBits
            }
        }
        elseif ($route -eq 1UL) {
            $valBits = [int]($raw -band 0x1FFUL)
            if ($valBits -gt 0 -and $valBits -lt 0x1FF) {
                $pchTemp = ([double]$valBits * 0.5) - 50.0
            }
        }

        if (-not [double]::IsNaN($pchTemp)) {
            [void](Add-ValidatedSensorReading `
                -HardwareName 'Intel PCH' `
                -HardwareIdentifier '/intel-pch/0' `
                -HardwareType 'Motherboard' `
                -SensorName 'PCH Temperature' `
                -SensorIdentifier '/intel-pch/0/temperature/0' `
                -Category ([SensorCategory]::Other) `
                -ValueC $pchTemp `
                -Timestamp $Timestamp `
                -Source 'PawnIO:IntelPCHThermal' `
                -Config $Config `
                -Readings $Readings)
        }
    }
    catch {
        $Diagnostics.Add("PawnIO IntelPCHThermal read failed: $($_.Exception.Message)")
    }
}

function Add-HwInfoVsbReading {
    [CmdletBinding()]
    [OutputType([void])]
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

    try {
        $vsbKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\HWiNFO64\VSB')
        if ($null -eq $vsbKey) {
            return
        }
        try {
            for ($i = 0; $i -lt 128; $i++) {
                $sensorName = [string]$vsbKey.GetValue("Sensor$i")
                if ([string]::IsNullOrWhiteSpace($sensorName)) {
                    continue
                }
                $label = [string]$vsbKey.GetValue("Label$i")
                $rawText = [string]$vsbKey.GetValue("ValueRaw$i")
                if ([string]::IsNullOrWhiteSpace($rawText)) {
                    $valueText = [string]$vsbKey.GetValue("Value$i")
                    $rawText = ($valueText -replace '\s*[^\d,.\-+eE]+\s*$', '').Trim()
                }
                [double]$valueC = 0.0
                if (-not [double]::TryParse($rawText, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$valueC)) {
                    continue
                }

                $displayName = if ([string]::IsNullOrWhiteSpace($label)) { $sensorName } else { $label }
                $hardwareId = "/hwinfo-vsb/$i"
                [void](Add-ValidatedSensorReading `
                    -HardwareName $sensorName `
                    -HardwareIdentifier $hardwareId `
                    -HardwareType 'Motherboard' `
                    -SensorName $displayName `
                    -SensorIdentifier "$hardwareId/temperature/$i" `
                    -Category ([SensorCategory]::Other) `
                    -ValueC $valueC `
                    -Timestamp $Timestamp `
                    -Source 'HWiNFO:VSB' `
                    -Config $Config `
                    -Readings $Readings)
            }
        }
        finally {
            $vsbKey.Dispose()
        }
    }
    catch {
        $Diagnostics.Add("HWiNFO VSB read failed: $($_.Exception.Message)")
    }
}

function Add-AcpiThermalZoneReading {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Provider,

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

    $addedZones = 0
    try {
        $zones = Get-CimInstance -Namespace 'root/cimv2' -ClassName 'Win32_PerfFormattedData_Counters_ThermalZoneInformation' -ErrorAction SilentlyContinue
        $idx = 0
        foreach ($zone in $zones) {
            [double]$tempC = [double]::NaN
            $hpProp = $zone.PSObject.Properties['HighPrecisionTemperature']
            $tProp = $zone.PSObject.Properties['Temperature']
            if ($null -ne $hpProp -and $null -ne $hpProp.Value -and [double]$hpProp.Value -gt 0.0) {
                $tempC = ([double]$hpProp.Value / 10.0) - 273.15
            }
            elseif ($null -ne $tProp -and $null -ne $tProp.Value -and [double]$tProp.Value -gt 0.0) {
                $tempC = [double]$tProp.Value - 273.15
            }

            if (-not [double]::IsNaN($tempC)) {
                $zName = if ([string]::IsNullOrWhiteSpace([string]$zone.Name)) { "Zone #$idx" } else { [string]$zone.Name }
                if (Add-ValidatedSensorReading `
                    -HardwareName 'ACPI Thermal Zone' `
                    -HardwareIdentifier '/acpi/thermal' `
                    -HardwareType 'Motherboard' `
                    -SensorName "ACPI $zName" `
                    -SensorIdentifier "/acpi/thermal/$idx" `
                    -Category ([SensorCategory]::Other) `
                    -ValueC $tempC `
                    -Timestamp $Timestamp `
                    -Source 'ACPI' `
                    -Config $Config `
                    -Readings $Readings) {
                    $addedZones++
                }
            }
            $idx++
        }
    }
    catch {
        $Diagnostics.Add("ACPI ThermalZoneInformation query failed: $($_.Exception.Message)")
    }

    if ($Provider.IsAdministrator -and $addedZones -eq 0) {
        try {
            $wmiZones = Get-CimInstance -Namespace 'root/wmi' -ClassName 'MSAcpi_ThermalZoneTemperature' -ErrorAction SilentlyContinue
            $idx = 0
            foreach ($wz in $wmiZones) {
                if ($null -ne $wz.CurrentTemperature -and [double]$wz.CurrentTemperature -gt 0.0) {
                    $tempC = ([double]$wz.CurrentTemperature / 10.0) - 273.15
                    $zName = if ([string]::IsNullOrWhiteSpace([string]$wz.InstanceName)) { "ACPI Zone #$idx" } else { [string]$wz.InstanceName }
                    [void](Add-ValidatedSensorReading `
                        -HardwareName 'ACPI Thermal Zone' `
                        -HardwareIdentifier '/acpi/wmi-thermal' `
                        -HardwareType 'Motherboard' `
                        -SensorName $zName `
                        -SensorIdentifier "/acpi/wmi-thermal/$idx" `
                        -Category ([SensorCategory]::Other) `
                        -ValueC $tempC `
                        -Timestamp $Timestamp `
                        -Source 'ACPI:WMI' `
                        -Config $Config `
                        -Readings $Readings)
                }
                $idx++
            }
        }
        catch {
            Write-Verbose "MSAcpi_ThermalZoneTemperature query skipped: $($_.Exception.Message)"
        }
    }
}

function Add-MsiEcReading {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Provider,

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

    $wmiAcpi = $Provider.MsiWmiAcpi
    if ($null -eq $wmiAcpi) {
        return
    }

    try {
        $inBytes = [byte[]]::new(3)
        $res = $wmiAcpi.InvokeWmiMethod([MSIWMIACPI2.WmiAcpiLib2+Methods]::Get_Temperature, [byte]0, $inBytes)
        if ($null -eq $res -or -not $res.InvokeMethodResult -or $null -eq $res.Data) {
            return
        }

        $data = [byte[]]$res.Data
        if ($data.Length -ge 3) {
            $sysRaw = [int]$data[2]
            if ($sysRaw -gt 0 -and $sysRaw -ne 0xFF) {
                [void](Add-ValidatedSensorReading `
                    -HardwareName 'MSI Embedded Controller' `
                    -HardwareIdentifier '/msi-ec/0' `
                    -HardwareType 'EmbeddedController' `
                    -SensorName 'EC System' `
                    -SensorIdentifier '/msi-ec/0/temperature/2' `
                    -Category ([SensorCategory]::Other) `
                    -ValueC ([double]$sysRaw) `
                    -Timestamp $Timestamp `
                    -Source 'MSI_ACPI' `
                    -Config $Config `
                    -Readings $Readings)
            }
        }

        $hasCpu = @($Readings | Where-Object { $_.Category -eq [SensorCategory]::Cpu }).Count -gt 0
        $hasGpu = @($Readings | Where-Object { $_.Category -eq [SensorCategory]::Gpu }).Count -gt 0

        if (-not $hasCpu -and $data.Length -ge 1) {
            $cpuRaw = [int]$data[0]
            if ($cpuRaw -gt 0 -and $cpuRaw -ne 0xFF) {
                [void](Add-ValidatedSensorReading `
                    -HardwareName 'MSI Embedded Controller' `
                    -HardwareIdentifier '/msi-ec/0' `
                    -HardwareType 'Cpu' `
                    -SensorName 'EC CPU' `
                    -SensorIdentifier '/msi-ec/0/temperature/0' `
                    -Category ([SensorCategory]::Cpu) `
                    -ValueC ([double]$cpuRaw) `
                    -Timestamp $Timestamp `
                    -Source 'MSI_ACPI' `
                    -Config $Config `
                    -Readings $Readings)
            }
        }

        if (-not $hasGpu -and $data.Length -ge 2) {
            $gpuRaw = [int]$data[1]
            if ($gpuRaw -gt 0 -and $gpuRaw -ne 0xFF) {
                [void](Add-ValidatedSensorReading `
                    -HardwareName 'MSI Embedded Controller' `
                    -HardwareIdentifier '/msi-ec/0' `
                    -HardwareType 'GpuNvidia' `
                    -SensorName 'EC GPU' `
                    -SensorIdentifier '/msi-ec/0/temperature/1' `
                    -Category ([SensorCategory]::Gpu) `
                    -ValueC ([double]$gpuRaw) `
                    -Timestamp $Timestamp `
                    -Source 'MSI_ACPI' `
                    -Config $Config `
                    -Readings $Readings)
            }
        }
    }
    catch {
        $Diagnostics.Add("MSI_ACPI EC temperature read failed: $($_.Exception.Message)")
    }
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
        Loads LibreHardwareMonitorLib.dll and optional PawnIO/MSI_ACPI/smartctl probes into a long-lived provider handle.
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

    $isAdmin = Test-IsAdministrator
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $initDiagnostics = [System.Collections.Generic.List[string]]::new()

    [IntPtr]$pawnIoPchHandle = [IntPtr]::Zero
    $pchBinPath = Join-Path $repoRoot 'lib\pawnio\IntelPCHThermal.bin'
    $pawnDllCandidates = @(
        'C:\Program Files\PawnIO\PawnIOLib.dll',
        (Join-Path $repoRoot 'lib\pawnio\PawnIOLib.dll')
    )
    $pawnDllPath = $pawnDllCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    if ($isAdmin -and $null -ne $pawnDllPath -and (Test-Path -LiteralPath $pchBinPath -PathType Leaf)) {
        try {
            $null = Initialize-PawnIoNativeType
            [ThermalMonitor.PawnIoNative]::EnsureLoaded($pawnDllPath)
            $service = Get-Service -Name PawnIO -ErrorAction SilentlyContinue
            if ($null -eq $service) {
                $initDiagnostics.Add('PawnIO IntelPCHThermal unavailable: PawnIO service is not installed.')
            }
            elseif ($service.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
                $initDiagnostics.Add("PawnIO IntelPCHThermal unavailable: PawnIO service status is $($service.Status).")
            }
            else {
                $handle = [ThermalMonitor.PawnIoNative]::Open()
                try {
                    $blob = [System.IO.File]::ReadAllBytes($pchBinPath)
                    [ThermalMonitor.PawnIoNative]::Load($handle, $blob)
                    $pawnIoPchHandle = $handle
                }
                catch {
                    [ThermalMonitor.PawnIoNative]::Close($handle)
                    if ($_.Exception.InnerException -is [System.Runtime.InteropServices.COMException] -and $_.Exception.InnerException.HResult -eq -2147024463) {
                        $initDiagnostics.Add('PawnIO IntelPCHThermal unsupported on this host: no supported Intel LPC/eSPI or PCH thermal PCI device was found (0x800701B1).')
                    }
                    else {
                        throw
                    }
                }
            }
        }
        catch {
            $initDiagnostics.Add("PawnIO IntelPCHThermal unavailable: $($_.Exception.Message)")
        }
    }

    $msiWmiAcpi = $null
    $msiDllPath = 'C:\Program Files (x86)\MSI\MSI NBFoundation Service\MSIWMIACPI2.dll'
    if ($isAdmin -and (Test-Path -LiteralPath $msiDllPath -PathType Leaf)) {
        try {
            $msiAsm = [System.AppDomain]::CurrentDomain.GetAssemblies() |
                Where-Object { $_.GetName().Name -eq 'MSIWMIACPI2' } |
                Select-Object -First 1
            if ($null -eq $msiAsm) {
                $null = [System.Reflection.Assembly]::LoadFrom($msiDllPath)
            }
            $msiWmiAcpi = [MSIWMIACPI2.WmiAcpiLib2]::GlobalInstance
        }
        catch {
            $initDiagnostics.Add("MSI_ACPI WMI initialization skipped: $($_.Exception.Message)")
        }
    }

    $smartctlPath = Resolve-SmartctlExecutablePath

    return [pscustomobject]@{
        Computer                = $computer
        Visitor                 = $visitor
        IsAdministrator         = $isAdmin
        DllPath                 = $resolvedDllPath
        PawnIoPchHandle         = $pawnIoPchHandle
        MsiWmiAcpi              = $msiWmiAcpi
        SmartctlPath            = $smartctlPath
        SmartctlDevices         = [string[]]@()
        SmartctlDiscovered      = $false
        LastSmartctlDiscoveryAt = [datetimeoffset]::MinValue
        InitDiagnostics         = $initDiagnostics.ToArray()
    }
}

function Read-TemperatureSensorBatch {
    <#
    .SYNOPSIS
        Polls temperature sensors from LibreHardwareMonitor, smartctl CSMI/NVMe, PawnIO PCH, ACPI thermal zones, and MSI EC.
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

    if ($null -ne $Provider.PSObject.Properties['InitDiagnostics'] -and $null -ne $Provider.InitDiagnostics) {
        foreach ($initDiag in $Provider.InitDiagnostics) {
            if (-not [string]::IsNullOrWhiteSpace($initDiag)) {
                $diagnostics.Add($initDiag)
            }
        }
    }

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
    $hasStorageReading = $false
    foreach ($reading in $readings) {
        if ($reading.Category -eq [SensorCategory]::Gpu) {
            $hasGpuReading = $true
        }
        elseif ($reading.Category -eq [SensorCategory]::Storage) {
            $hasStorageReading = $true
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

    if (-not $hasStorageReading) {
        Add-StorageFallbackReading -Provider $Provider -Config $Config -Timestamp $now -Readings $readings -Diagnostics $diagnostics
    }

    Add-PawnIoPchTemperatureReading -Provider $Provider -Config $Config -Timestamp $now -Readings $readings -Diagnostics $diagnostics
    Add-HwInfoVsbReading -Config $Config -Timestamp $now -Readings $readings -Diagnostics $diagnostics
    Add-AcpiThermalZoneReading -Provider $Provider -Config $Config -Timestamp $now -Readings $readings -Diagnostics $diagnostics
    Add-MsiEcReading -Provider $Provider -Config $Config -Timestamp $now -Readings $readings -Diagnostics $diagnostics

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
        $diagnostics.Add('Process is not running as Administrator; LibreHardwareMonitor cannot read CPU MSR, PCH/EC, or NVMe SMART temperature sensors.')
    }
    if (-not $hasCpuReading) {
        $diagnostics.Add('No valid CPU temperature readings were collected from LibreHardwareMonitor or fallback.')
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
        Safely closes LibreHardwareMonitor Computer and PawnIO handles and releases kernel driver resources.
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

    $pawnProp = $Provider.PSObject.Properties['PawnIoPchHandle']
    if ($null -ne $pawnProp -and $null -ne $pawnProp.Value -and ([IntPtr]$pawnProp.Value) -ne [IntPtr]::Zero) {
        try {
            [ThermalMonitor.PawnIoNative]::Close([IntPtr]$pawnProp.Value)
            $Provider.PawnIoPchHandle = [IntPtr]::Zero
        }
        catch {
            Write-Warning "Failed to close PawnIO PCH handle: $($_.Exception.Message)"
        }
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
