
<#
.SYNOPSIS
GenieX Benchmark Runner for sweeping models, devices, and prompt lengths.

.DESCRIPTION
Runs geniex-bench.exe across discovered GenieX models, target devices, and one or more
prompt lengths, collecting timing and optional hardware telemetry into timestamped
results.csv and results.json files.

.PARAMETER PromptTokens
One or more prompt lengths (in tokens) to benchmark. Alias: PromptLengths. Default: @(512).

.PARAMETER GenerateTokens
Number of tokens to generate per test. Default: 128.

.PARAMETER Repetitions
Number of repetitions per test. Default: 3.

.PARAMETER Devices
Target backend devices to benchmark. Default: @("cpu", "gpu", "npu", "hybrid").

.PARAMETER CooldownSeconds
Seconds to sleep between tests. Default: 5.

.PARAMETER RefreshModels
Re-run `geniex list` instead of loading an existing model-list.txt.

.PARAMETER ContextSize
Optional context capacity (-c) passed to geniex-bench.exe. Must be >= max(PromptTokens) + GenerateTokens when > 0. Default: 0 (runtime-selected).

.PARAMETER TimeoutSeconds
Per-test timeout in seconds (0 disables timeout). Default: 600.

.PARAMETER DisableTelemetry
Skip CPU/GPU/NPU performance counter and peak RAM polling.

.PARAMETER Help
Display usage information and exit. Aliases: h. Also supports --help, -?, and /?.

.EXAMPLE
.\benchmark-all.ps1

.EXAMPLE
.\benchmark-all.ps1 -PromptTokens 128, 512, 1024, 2048, 4096

.EXAMPLE
.\benchmark-all.ps1 -PromptTokens 128, 512, 1024, 2048, 4096 -ContextSize 8192

.EXAMPLE
.\benchmark-all.ps1 -Devices gpu, npu -PromptTokens 512, 2048 -Repetitions 5

.EXAMPLE
.\benchmark-all.ps1 --help
#>

# ============================================================
# GenieX Benchmark Runner
# ============================================================

[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias("PromptLengths")]
    [ValidateRange(1, 2147483647)]
    [int[]]$PromptTokens = @(512),
    [int]$GenerateTokens = 128,
    [int]$Repetitions = 3,
    [string[]]$Devices = @("cpu", "gpu", "npu", "hybrid"),
    [int]$CooldownSeconds = 5,
    [switch]$RefreshModels,
    [ValidateRange(0, 2147483647)]
    [int]$ContextSize = 0,
    [ValidateRange(0, 2147483647)]
    [int]$TimeoutSeconds = 600,
    [switch]$DisableTelemetry,
    [Alias("h")]
    [switch]$Help,
    [Parameter(DontShow = $true, ValueFromRemainingArguments = $true)]
    [string[]]$RemainingArgs
)

$ErrorActionPreference = "Stop"

function Show-Usage {
    Write-Host @"
GenieX Benchmark Runner

Usage:
  .\benchmark-all.ps1 [options]

Options:
  -PromptTokens, -PromptLengths <int[]>  Prompt lengths in tokens (default: 512)
  -GenerateTokens <int>                  Tokens to generate per run (default: 128)
  -Repetitions <int>                     Repetitions per test (default: 3)
  -Devices <string[]>                    Devices: cpu, gpu, npu, hybrid (default: all)
  -CooldownSeconds <int>                 Cooldown between tests in seconds (default: 5)
  -RefreshModels                         Re-run 'geniex list' to refresh model-list.txt
  -ContextSize <int>                     Fixed context capacity (-c); 0 = runtime default
  -TimeoutSeconds <int>                  Per-test timeout in seconds; 0 = none (default: 600)
  -DisableTelemetry                      Disable CPU/GPU/NPU counter & RAM polling
  -Help, -h, --help, -?, /?              Show this help message and exit

Examples:
  .\benchmark-all.ps1
  .\benchmark-all.ps1 -PromptTokens 128, 512, 1024, 2048, 4096
  .\benchmark-all.ps1 -PromptTokens 128, 512, 1024, 2048, 4096 -ContextSize 8192
  .\benchmark-all.ps1 -Devices gpu, npu -PromptTokens 512, 2048 -Repetitions 5
  .\benchmark-all.ps1 --help
"@
}

$ShowHelp = $Help -or ($RemainingArgs -contains "--help") -or ($RemainingArgs -contains "-help") -or ($RemainingArgs -contains "/?")
if ($ShowHelp) {
    Show-Usage
    return
}
if ($RemainingArgs.Count -gt 0) {
    throw "Unknown argument(s): $($RemainingArgs -join ', '). Run .\benchmark-all.ps1 --help for usage."
}

$PromptLengths = @($PromptTokens | Sort-Object -Unique)
if ($PromptLengths.Count -eq 0) { throw "Specify at least one prompt length." }
if ($ContextSize -gt 0 -and (($PromptLengths | Measure-Object -Maximum).Maximum + [long]$GenerateTokens) -gt $ContextSize) {
    throw "ContextSize must fit the longest prompt plus generated tokens."
}
if ($PromptLengths.Count -gt 1 -and $ContextSize -eq 0) {
    Write-Warning "Context capacity is runtime-selected. Specify -ContextSize for a controlled sweep if supported by your geniex-bench version."
}

$GenieX = "geniex"
$Bench = Join-Path $PSScriptRoot "geniex-bench.exe"

[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding

if (-not (Test-Path $Bench)) {
    throw "Benchmark executable not found: $Bench"
}

# ============================================================
# Model list discovery
# ============================================================

$ModelListFile = Join-Path $PSScriptRoot "model-list.txt"
$AlternativeFile = Join-Path $PSScriptRoot "model_list.txt"

if (-not (Test-Path $ModelListFile)) {
    if (Test-Path $AlternativeFile) {
        $ModelListFile = $AlternativeFile
    }
}

if ((Test-Path $ModelListFile) -and (-not $RefreshModels)) {

    Write-Host "Loading existing model list..." -ForegroundColor Cyan
    Write-Host "Source: $ModelListFile"

    $RawOutput = Get-Content $ModelListFile -Encoding UTF8

} else {

    Write-Host "Discovering GenieX models..." -ForegroundColor Cyan

    $PrevErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $RawOutput = & $GenieX list 2>&1
        $ListExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $PrevErrorAction
    }

    if ($ListExitCode -ne 0) {
        throw "geniex list failed: exit code $ListExitCode"
    }

    $RawOutput | Set-Content $ModelListFile -Encoding UTF8

    Write-Host "Saved: $ModelListFile" -ForegroundColor Green
}

# ============================================================
# Parse model list
# ============================================================

$Models = @(
    foreach ($Line in $RawOutput) {

        $CleanLine = (
            "$Line" -replace '\x1B\[[0-?]*[ -/]*[@-~]', ''
        ).Trim()

        if (-not $CleanLine -or $CleanLine.StartsWith("#")) {
            continue
        }

        $Name = $null
        $Size = "Unknown"
        $Precisions = $null

        # Format 1: repository/model:quantization
        if ($CleanLine -match '^(?<name>[\w.-]+/[\w.-]+):(?<precision>[\w.-]+)$') {

            $Name = $Matches["name"]
            $Precisions = $Matches["precision"]

        }
        # Format 2: geniex list table
        elseif ($CleanLine -match '(?<name>[\w.-]+/[\w.-]+)\s*[^a-zA-Z0-9]*\s*(?<size>\d+(?:\.\d+)?\s*[KMGT]i?B)\s*[^a-zA-Z0-9]*\s*(?<precision>[a-zA-Z0-9_, -]+)') {

            $Name = $Matches["name"]
            $Size = $Matches["size"]
            $Precisions = $Matches["precision"]

        }

        if (-not $Name) {
            continue
        }

        foreach ($Precision in ($Precisions -split '[,\s]+')) {

            if (-not $Precision) {
                continue
            }

            $Plugin = if ($Precision -match '^W\d+A\d+$') {
                "qairt"
            } else {
                "llama_cpp"
            }

            [PSCustomObject]@{
                Name      = $Name
                Size      = $Size
                Precision = $Precision
                Plugin    = $Plugin
            }
        }
    }
)

$Models = @(
    $Models | Sort-Object Name, Precision -Unique
)

if ($Models.Count -eq 0) {
    throw "No valid models found in $ModelListFile"
}

$Models | Format-Table -AutoSize

# ============================================================
# Output directory
# ============================================================

$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"

$OutputDir = Join-Path `
    $PSScriptRoot "benchmark-results-$Timestamp"

New-Item -ItemType Directory `
    -Path $OutputDir -Force | Out-Null

Copy-Item $ModelListFile `
    (Join-Path $OutputDir "model-list.txt")

$Results = @()
$CurrentTest = 0
$TotalTests = $Models.Count * $Devices.Count * $PromptLengths.Count

$GpuLuids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$SoftwareLuids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

if (-not $DisableTelemetry) {
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class DxgiLuidHelper {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DXGI_ADAPTER_DESC1 {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string Description;
        public uint VendorId;
        public uint DeviceId;
        public uint SubSysId;
        public uint Revision;
        public UIntPtr DedicatedVideoMemory;
        public UIntPtr DedicatedSystemMemory;
        public UIntPtr SharedSystemMemory;
        public uint AdapterLuidLow;
        public int AdapterLuidHigh;
        public uint Flags;
    }

    [ComImport, Guid("770aae78-f26f-4dba-a829-253c83d1b387"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIFactory1 {
        void SetPrivateData();
        void SetPrivateDataInterface();
        void GetPrivateData();
        void GetParent();
        [PreserveSig] int EnumAdapters(uint Adapter, out IntPtr ppAdapter);
        void MakeWindowAssociation();
        void GetWindowAssociation();
        void CreateSwapChain();
        void CreateSoftwareAdapter();
        [PreserveSig] int EnumAdapters1(uint Adapter, out IntPtr ppAdapter);
        [PreserveSig] bool IsCurrent();
    }

    [ComImport, Guid("29038f61-3839-4626-91fd-086879011a05"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDXGIAdapter1 {
        void SetPrivateData();
        void SetPrivateDataInterface();
        void GetPrivateData();
        void GetParent();
        [PreserveSig] int EnumOutputs();
        [PreserveSig] int GetDesc(IntPtr pDesc);
        [PreserveSig] int CheckInterfaceSupport();
        [PreserveSig] int GetDesc1(out DXGI_ADAPTER_DESC1 pDesc);
    }

    [DllImport("dxgi.dll")]
    private static extern int CreateDXGIFactory1(ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object ppFactory);

    public static string[] GetAdapterLuids() {
        var list = new List<string>();
        Guid iid = new Guid("770aae78-f26f-4dba-a829-253c83d1b387");
        object factoryObj;
        if (CreateDXGIFactory1(ref iid, out factoryObj) != 0 || factoryObj == null) return list.ToArray();
        var factory = (IDXGIFactory1)factoryObj;
        try {
            for (uint i = 0; ; i++) {
                IntPtr pAdapter;
                if (factory.EnumAdapters1(i, out pAdapter) != 0 || pAdapter == IntPtr.Zero) break;
                try {
                    var adapter = (IDXGIAdapter1)Marshal.GetObjectForIUnknown(pAdapter);
                    DXGI_ADAPTER_DESC1 desc;
                    if (adapter.GetDesc1(out desc) == 0) {
                        string luid = string.Format("luid_0x{0:x8}_0x{1:x8}", desc.AdapterLuidHigh, desc.AdapterLuidLow);
                        list.Add(luid + "|" + desc.Flags);
                    }
                } finally {
                    Marshal.Release(pAdapter);
                }
            }
        } finally {
            Marshal.ReleaseComObject(factoryObj);
        }
        return list.ToArray();
    }
}
"@ -ErrorAction Stop
        foreach ($Entry in [DxgiLuidHelper]::GetAdapterLuids()) {
            $Parts = $Entry -split '\|', 2
            $Luid = $Parts[0]
            $Flags = [uint32]$Parts[1]
            if (($Flags -band 2) -ne 0) {
                [void]$SoftwareLuids.Add($Luid)
            } else {
                [void]$GpuLuids.Add($Luid)
            }
        }
    } catch {
        # DXGI LUID discovery unavailable; fall back to engtype matching.
    }
}

Write-Host "Models: $($Models.Count)"
Write-Host "Total tests: $TotalTests"
Write-Host "Output: $OutputDir"

# ============================================================
# Run benchmarks
# ============================================================

foreach ($Model in $Models) {

    foreach ($Device in $Devices) {
        foreach ($PromptLength in $PromptLengths) {

            $CurrentTest++

            $ModelId = if ($Model.Plugin -eq "qairt") {
                $Model.Name
            } else {
                "$($Model.Name):$($Model.Precision)"
            }

            $SafeName = "$($Model.Name)_$($Model.Precision)" -replace '[^a-zA-Z0-9._-]', '_'

            $LogFile = Join-Path `
                $OutputDir "$SafeName-$Device-p$PromptLength.log"

            $ErrorFile = Join-Path `
                $OutputDir "$SafeName-$Device-p$PromptLength.stderr.log"

            $BenchArgs = @(
                "--plugin", $Model.Plugin
                "--device", $Device
                "-m", $ModelId
                "-p", "$PromptLength"
                "-n", "$GenerateTokens"
                "-r", "$Repetitions"
            )

            if ($ContextSize -gt 0) { $BenchArgs += @("-c", "$ContextSize") }

            Write-Host "`n========================================"
            Write-Host "[$CurrentTest/$TotalTests] $ModelId" `
                -ForegroundColor Cyan

            Write-Host "Plugin: $($Model.Plugin)"
            Write-Host "Device: $Device | Prompt: $PromptLength | Generation: $GenerateTokens"
            Write-Host "========================================"
            Write-Host "$Bench $($BenchArgs -join ' ')"

            $Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

            $ExitCode = $null
            $TTFT = $null
            $Prefill = $null
            $Decode = $null
            $Generated = $null
            $NGL = $null
            $PeakRAMBytes = 0L
            $PeakCPU = $null
            $PeakGPU = $null
            $PeakNPU = $null
            $TelState = $null
            $TelPs = $null
            $TelAsync = $null
            $Status = "FAILED"

            try {

                if (-not $DisableTelemetry) {
                    $TelState = [hashtable]::Synchronized(@{
                        Stop    = $false
                        PeakCPU = $null
                        PeakGPU = $null
                        PeakNPU = $null
                    })
                    $TelPs = [PowerShell]::Create()
                    [void]$TelPs.AddScript({
                        param($State, $GpuLuids, $SoftwareLuids)
                        $CpuCounter = '\Processor Information(_Total)\% Processor Utility'
                        $Counters = @($CpuCounter, '\GPU Engine(*)\Utilization Percentage')
                        $UseFallbackCpu = $false
                        while (-not $State.Stop) {
                            try {
                                $Sample = Get-Counter -Counter $Counters -SampleInterval 1 -MaxSamples 1 -ErrorAction Stop
                            } catch {
                                if (-not $UseFallbackCpu) {
                                    $UseFallbackCpu = $true
                                    $Counters = @('\Processor(_Total)\% Processor Time', '\GPU Engine(*)\Utilization Percentage')
                                }
                                Start-Sleep -Milliseconds 250
                                continue
                            }

                            $GpuTotals = @{}
                            $NpuTotals = @{}

                            foreach ($cs in $Sample.CounterSamples) {
                                $path = $cs.Path
                                if ($path -like '*\processor*') {
                                    $v = [math]::Min(100.0, [math]::Max(0.0, [double]$cs.CookedValue))
                                    if ($null -eq $State.PeakCPU -or $v -gt $State.PeakCPU) {
                                        $State.PeakCPU = $v
                                    }
                                } elseif ($path -like '*\gpu engine(*') {
                                    if ($path -match '(?i)(luid_0x[0-9a-f]+_0x[0-9a-f]+).*?engtype_([^\s\\)]+)') {
                                        $luid = $Matches[1].ToLowerInvariant()
                                        $eng = $Matches[2].ToLowerInvariant()
                                        if ($SoftwareLuids.Contains($luid)) { continue }
                                        $key = "$luid|$eng"
                                        $isNpu = ($eng -match 'npu') -or ($GpuLuids.Count -gt 0 -and -not $GpuLuids.Contains($luid))
                                        if ($isNpu) {
                                            $NpuTotals[$key] = ([double]($NpuTotals[$key] ?? 0.0)) + [double]$cs.CookedValue
                                        } else {
                                            $GpuTotals[$key] = ([double]($GpuTotals[$key] ?? 0.0)) + [double]$cs.CookedValue
                                        }
                                    }
                                }
                            }

                            if ($GpuTotals.Count -gt 0) {
                                $gMax = [math]::Min(100.0, [math]::Max(0.0, ($GpuTotals.Values | Measure-Object -Maximum).Maximum))
                                if ($null -eq $State.PeakGPU -or $gMax -gt $State.PeakGPU) { $State.PeakGPU = $gMax }
                            }
                            if ($NpuTotals.Count -gt 0) {
                                $nMax = [math]::Min(100.0, [math]::Max(0.0, ($NpuTotals.Values | Measure-Object -Maximum).Maximum))
                                if ($null -eq $State.PeakNPU -or $nMax -gt $State.PeakNPU) { $State.PeakNPU = $nMax }
                            }
                        }
                    }).AddArgument($TelState).AddArgument($GpuLuids).AddArgument($SoftwareLuids)
                    $TelAsync = $TelPs.BeginInvoke()
                }

                # Run as an independent native process.
                $Process = Start-Process `
                    -FilePath $Bench `
                    -ArgumentList $BenchArgs `
                    -WorkingDirectory $PSScriptRoot `
                    -NoNewWindow `
                    -RedirectStandardOutput $LogFile `
                    -RedirectStandardError $ErrorFile `
                    -PassThru

                $Exited = $false
                while ($true) {
                    if (-not $DisableTelemetry) {
                        try {
                            $Process.Refresh()
                            if ($Process.PeakWorkingSet64 -gt $PeakRAMBytes) {
                                $PeakRAMBytes = $Process.PeakWorkingSet64
                            }
                        } catch {}
                    }
                    if ($Process.WaitForExit(250)) {
                        $Exited = $true
                        break
                    }
                    if ($TimeoutSeconds -gt 0 -and $Stopwatch.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                        break
                    }
                }

                if (-not $Exited) {
                    try { $Process.Kill($true) } catch { try { $Process.Kill() } catch {} }
                    try { $Process.WaitForExit(5000) | Out-Null } catch {}
                    $ExitCode = -1
                    $Status = "TIMEOUT"
                } else {
                    $Process.WaitForExit()
                    $ExitCode = $Process.ExitCode
                }

                $StdoutText = if (Test-Path $LogFile) { Get-Content $LogFile -Raw -Encoding UTF8 } else { "" }
                $StderrText = if (Test-Path $ErrorFile) { Get-Content $ErrorFile -Raw -Encoding UTF8 } else { "" }
                $OutputText = ($StdoutText ?? "") + "`n" + ($StderrText ?? "")

                Write-Host $OutputText

                if ($Exited) {
                    if ($OutputText -match 'ttft=([\d.]+)ms') {
                        $TTFT = [double]$Matches[1]
                    }

                    if ($OutputText -match 'prefill=([\d.]+)tps') {
                        $Prefill = [double]$Matches[1]
                    }

                    if ($OutputText -match 'decode=([\d.]+)tps') {
                        $Decode = [double]$Matches[1]
                    }

                    if ($OutputText -match 'gen=(\d+)\s+tok') {
                        $Generated = [int]$Matches[1]
                    }

                    if ($OutputText -match 'ngl=(-?\d+)') {
                        $NGL = [int]$Matches[1]
                    }

                    if ($ExitCode -eq -1073741819) {
                        $Status = "ACCESS_VIOLATION"
                    }
                    elseif ($ExitCode -eq 0 -and $null -ne $Decode) {
                        $Status = "SUCCESS"
                    }
                    elseif ($ExitCode -eq 0) {
                        $Status = "NO_RESULT"
                    }
                }

            }
            catch {

                $_ | Out-File $ErrorFile -Append -Encoding UTF8

                Write-Host $_ -ForegroundColor Red
                $Status = "ERROR"

            }
            finally {

                $Stopwatch.Stop()
                if ($null -ne $TelState) {
                    $TelState.Stop = $true
                    if ($null -ne $TelAsync) {
                        try { [void]$TelAsync.AsyncWaitHandle.WaitOne(2000) } catch {}
                    }
                    if ($null -ne $TelPs) {
                        try { $TelPs.EndInvoke($TelAsync) | Out-Null } catch {}
                        $TelPs.Dispose()
                    }
                    $PeakCPU = $TelState.PeakCPU
                    $PeakGPU = $TelState.PeakGPU
                    $PeakNPU = $TelState.PeakNPU
                }

            }

            $Result = [PSCustomObject]@{
                Model           = $Model.Name
                Size            = $Model.Size
                Precision       = $Model.Precision
                Plugin          = $Model.Plugin
                Device          = $Device
                PromptTokens    = $PromptLength
                ContextSize     = if ($ContextSize -gt 0) { $ContextSize } else { $null }
                GenerateTokens  = $GenerateTokens
                Repetitions     = $Repetitions
                NGL             = $NGL
                TTFT_ms         = $TTFT
                Prefill_tps     = $Prefill
                Decode_tps      = $Decode
                GeneratedTokens = $Generated
                Duration_s      = [math]::Round(
                    $Stopwatch.Elapsed.TotalSeconds, 2
                )
                PeakRAM_MB      = if ($PeakRAMBytes -gt 0) { [math]::Round($PeakRAMBytes / 1MB, 1) } else { $null }
                PeakCPU_pct     = if ($null -ne $PeakCPU) { [math]::Round($PeakCPU, 1) } else { $null }
                PeakGPU_pct     = if ($null -ne $PeakGPU) { [math]::Round($PeakGPU, 1) } else { $null }
                PeakNPU_pct     = if ($null -ne $PeakNPU) { [math]::Round($PeakNPU, 1) } else { $null }
                ExitCode        = $ExitCode
                Status          = $Status
                LogFile         = Split-Path $LogFile -Leaf
                ErrorLogFile    = Split-Path $ErrorFile -Leaf
            }

            $Results += $Result

            $Results | Export-Csv `
                (Join-Path $OutputDir "results.csv") `
                -NoTypeInformation `
                -Encoding UTF8

            ConvertTo-Json -InputObject @($Results) -Depth 5 |
                Set-Content `
                    (Join-Path $OutputDir "results.json") `
                    -Encoding UTF8

            $Color = if ($Status -eq "SUCCESS") {
                "Green"
            } else {
                "Red"
            }

            Write-Host "Status: $Status" -ForegroundColor $Color
            Write-Host "Exit code: $ExitCode"

            Start-Sleep -Seconds $CooldownSeconds
        }
    }
}

# ============================================================
# Summary
# ============================================================

Write-Host "`nBENCHMARK COMPLETE" -ForegroundColor Green

$Results |
    Select-Object Model, Precision, Device, PromptTokens,
        Prefill_tps, Decode_tps, TTFT_ms, Status |
    Format-Table -AutoSize

Write-Host "`nRanked by prompt length, then decode speed:" -ForegroundColor Cyan

$Results |
    Where-Object { $_.Status -eq "SUCCESS" } |
    Sort-Object PromptTokens, @{ Expression = "Decode_tps"; Descending = $true } |
    Select-Object Model, Precision, Device, PromptTokens,
        Prefill_tps, Decode_tps |
    Format-Table -AutoSize

Write-Host "`nResults saved to: $OutputDir" -ForegroundColor Green

