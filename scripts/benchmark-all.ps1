
# ============================================================
# GenieX Benchmark Runner
# ============================================================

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
    [int]$ContextSize = 0
)

$ErrorActionPreference = "Stop"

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

    $RawOutput = & $GenieX list 2>&1
    $ListExitCode = $LASTEXITCODE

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

            $SafeName = $ModelId -replace '[^a-zA-Z0-9._-]', '_'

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
            $Status = "FAILED"

            try {

                # Run as an independent native process.
                $Process = Start-Process `
                    -FilePath $Bench `
                    -ArgumentList $BenchArgs `
                    -WorkingDirectory $PSScriptRoot `
                    -NoNewWindow `
                    -RedirectStandardOutput $LogFile `
                    -RedirectStandardError $ErrorFile `
                    -Wait `
                    -PassThru

                $ExitCode = $Process.ExitCode

                $OutputText = (
                    (Get-Content $LogFile -Raw -Encoding UTF8) +
                    "`n" +
                    (Get-Content $ErrorFile -Raw -Encoding UTF8)
                )

                Write-Host $OutputText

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
            catch {

                $_ | Out-File $ErrorFile -Append -Encoding UTF8

                Write-Host $_ -ForegroundColor Red
                $Status = "ERROR"

            }
            finally {

                $Stopwatch.Stop()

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
                ExitCode        = $ExitCode
                Status          = $Status
                LogFile         = Split-Path $LogFile -Leaf
                ErrorLogFile    = Split-Path $ErrorFile -Leaf
            }

            $Results += $Result

            $Results | Export-Csv `
                (Join-Path $OutputDir "results.csv") `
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

