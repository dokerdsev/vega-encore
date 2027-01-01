# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# bench-matrix.ps1 -- runner for the task-3 measurement matrix.
#
# Why not Start-Process: in this PS 5.1 environment Start-Process -PassThru returns
# a process object whose ExitCode is always null, and it re-encodes native output.
# This script uses System.Diagnostics.Process directly:
#   * stdout/stderr are decoded as UTF-8 and written back byte-faithfully (no mojibake),
#   * ExitCode is real,
#   * timeout kills the process,
#   * GPU Adapter Memory counters are sampled while the process runs.
#
# Usage (bench mode adds "-o json" and renders a readable table from it):
#   .\scripts\bench-matrix.ps1 -Name vulkan-bench-base -Exe $env:VEGA_ROOT\baseline\vulkan\llama-bench.exe `
#       -BenchArgs -m <model> -p 512 -n 128 -r 3 -ngl 99 -t 2
#   .\scripts\bench-matrix.ps1 -Name cpu-ppl-c8 -Exe ...\llama-perplexity.exe `
#       -RunArgs -m <model> -f <corpus> -c 4096 --chunks 8 -ngl 0 -t 2
#
# Outputs (results\):
#   <Name>.txt       bench: rendered table;  run: raw stdout
#   <Name>.json      bench: raw llama-bench JSON; run: meta only
#   <Name>.err.log   raw stderr
#   <Name>.meta.json run parameters, duration, VRAM peaks, exit code, timeout flag

[CmdletBinding(DefaultParameterSetName = 'Bench')]
param(
    [Parameter(Mandatory = $true)][string]$Name,
    [Parameter(Mandatory = $true)][string]$Exe,

    [Parameter(ParameterSetName = 'Bench', Mandatory = $true)][string[]]$BenchArgs,
    [Parameter(ParameterSetName = 'Run',   Mandatory = $true)][string[]]$RunArgs,

    [int]$TimeoutSec = 1500,
    [int]$SampleIntervalMs = 300,
    [switch]$NoVram
)

$ErrorActionPreference = 'Stop'
$Root = if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }
$results = Join-Path $PSScriptRoot '..\results'
New-Item -ItemType Directory -Force $results | Out-Null

$outTxt  = Join-Path $results "$Name.txt"
$outJson = Join-Path $results "$Name.json"
$outErr  = Join-Path $results "$Name.err.log"
$outMeta = Join-Path $results "$Name.meta.json"

if (-not (Test-Path $Exe)) { throw "not found: $Exe" }

$mode = $PSCmdlet.ParameterSetName

# Запуск через `powershell -File ... -RunArgs -m,x,-f,y` передаёт массив одной строкой,
# склеенной запятыми. Разворачиваем такой аргумент обратно (пути запятых не содержат).
function Expand-FlattenedArgs([string[]]$a) {
    if ($a.Count -eq 1 -and $a[0] -match ',') { return @($a[0] -split ',') }
    return @($a)
}
$argList = if ($mode -eq 'Bench') { (Expand-FlattenedArgs $BenchArgs) + @('-o', 'json') } else { Expand-FlattenedArgs $RunArgs }

function Quote-Arg([string]$a) {
    if ($a -match '[\s"]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}
$argString = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '

Write-Host "Running ($mode): $(Split-Path $Exe -Leaf) $argString"
Write-Host "Timeout: $TimeoutSec s"

$utf8 = New-Object System.Text.UTF8Encoding($false)

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $Exe
$psi.Arguments = $argString
$psi.WorkingDirectory = Split-Path $Exe -Parent
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true

$proc = New-Object System.Diagnostics.Process
$proc.StartInfo = $psi
$started = Get-Date
[void]$proc.Start()
$outTask = $proc.StandardOutput.ReadToEndAsync()
$errTask = $proc.StandardError.ReadToEndAsync()

$maxDed = 0.0
$maxShared = 0.0
$timedOut = $false

while (-not $proc.HasExited) {
    if (((Get-Date) - $started).TotalSeconds -gt $TimeoutSec) {
        $timedOut = $true
        try { $proc.Kill() } catch { }
        Start-Sleep -Milliseconds 500
        break
    }
    if (-not $NoVram) {
        try {
            $ded = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -ErrorAction Stop).CounterSamples |
                Measure-Object -Property CookedValue -Sum
            $sh = (Get-Counter '\GPU Adapter Memory(*)\Shared Usage' -ErrorAction Stop).CounterSamples |
                Measure-Object -Property CookedValue -Sum
            if ($ded.Sum / 1GB -gt $maxDed) { $maxDed = $ded.Sum / 1GB }
            if ($sh.Sum / 1GB -gt $maxShared) { $maxShared = $sh.Sum / 1GB }
        } catch { }
    }
    Start-Sleep -Milliseconds $SampleIntervalMs
}

try { $proc.WaitForExit() } catch { }
$exitCode = $proc.ExitCode
$duration = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
$rawOut = $outTask.Result
$rawErr = $errTask.Result
[System.IO.File]::WriteAllText($outErr, $rawErr, $utf8)
Write-Host "Finished: exit=$exitCode duration=${duration}s timedOut=$timedOut"

# --- bench: render a readable table from the JSON, keep raw JSON in .json ---
$rendered = $false
if ($mode -eq 'Bench' -and $rawOut -and $rawOut.TrimStart().StartsWith('[')) {
    try {
        $parsed = ConvertFrom-Json -InputObject $rawOut
        $rows = @()
        foreach ($x in $parsed) { $rows += $x }
        $ci = [System.Globalization.CultureInfo]::InvariantCulture
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("# llama-bench (Vulkan baseline b13805) -- $Name")
        $lines.Add("# args: $($BenchArgs -join ' ')")
        $lines.Add("# started: $($started.ToString('yyyy-MM-dd HH:mm:ss'))  duration: ${duration}s  exit: $exitCode  timedOut: $timedOut")
        $lines.Add("# VRAM peak, all GPU adapters incl. desktop: dedicated $([math]::Round($maxDed,2)) GB, shared $([math]::Round($maxShared,2)) GB")
        $lines.Add("")
        $lines.Add("| model | backend | ngl | test | t/s | samples | test_time |")
        $lines.Add("|---|---|---:|---|---:|---|---|")
        foreach ($r in $rows) {
            $test = if ($r.n_prompt -gt 0 -and $r.n_gen -gt 0) {
                        "pp$($r.n_prompt)+tg$($r.n_gen)" + $(if ($r.n_depth -gt 0) { "@d$($r.n_depth)" })
                    } elseif ($r.n_gen -gt 0) { "tg$($r.n_gen)" + $(if ($r.n_depth -gt 0) { "@d$($r.n_depth)" }) }
                    else { "pp$($r.n_prompt)" + $(if ($r.n_depth -gt 0) { "@d$($r.n_depth)" }) }
            $samples = (($r.samples_ts | ForEach-Object { ([double]$_).ToString('F2', $ci) }) -join ', ')
            $ts = ([double]$r.avg_ts).ToString('F2', $ci) + ' ' + [char]0x00B1 + ' ' + ([double]$r.stddev_ts).ToString('F2', $ci)
            $lines.Add("| $($r.model_type) | $($r.backends) | $($r.n_gpu_layers) | $test | $ts | $samples | $($r.test_time) |")
        }
        $first = $rows[0]
        $fa = if ($first.flash_attn -eq -1) { 'auto' } elseif ($first.flash_attn -eq 1) { 'on' } else { 'off' }
        $lines.Add("")
        $lines.Add("build: $($first.build_commit) ($($first.build_number)); fa=$fa; threads=$($first.n_threads); batch=$($first.n_batch); ubatch=$($first.n_ubatch); model=$($first.model_filename)")
        [System.IO.File]::WriteAllText($outTxt, ($lines -join "`r`n") + "`r`n", $utf8)
        [System.IO.File]::WriteAllText($outJson, $rawOut, $utf8)
        $lines -join "`n" | Write-Host
        $rendered = $true
    } catch {
        Write-Warning "JSON render failed: $($_.Exception.Message)"
    }
}
if (-not $rendered) {
    if ($mode -eq 'Bench') {
        [System.IO.File]::WriteAllText($outTxt, $rawOut, $utf8)
    } else {
        # llama.cpp logs go to stderr; keep one readable evidence file + raw stderr log
        $combined = "# stdout`r`n" + $rawOut + "`r`n# stderr`r`n" + $rawErr
        [System.IO.File]::WriteAllText($outTxt, $combined, $utf8)
    }
    if ($mode -ne 'Bench') {
        $metaOnly = [ordered]@{
            name = $Name; mode = $mode; exe = $Exe; args = $argList
            started = $started.ToString('o'); duration_s = $duration
            exit_code = $exitCode; timed_out = $timedOut
            vram_dedicated_gb_max = if ($NoVram) { $null } else { [math]::Round($maxDed, 2) }
            vram_shared_gb_max = if ($NoVram) { $null } else { [math]::Round($maxShared, 2) }
            power_plan = ((powercfg /getactivescheme) -join ' ')
        }
        [System.IO.File]::WriteAllText($outJson, ($metaOnly | ConvertTo-Json), $utf8)
    }
}

$meta = [ordered]@{
    name            = $Name
    mode            = $mode
    exe             = $Exe
    args            = $argList
    arg_string      = $argString
    started         = $started.ToString('o')
    duration_s      = $duration
    exit_code       = $exitCode
    timed_out       = $timedOut
    vram_dedicated_gb_max = if ($NoVram) { $null } else { [math]::Round($maxDed, 2) }
    vram_shared_gb_max    = if ($NoVram) { $null } else { [math]::Round($maxShared, 2) }
    power_plan      = ((powercfg /getactivescheme) -join ' ')
}
[System.IO.File]::WriteAllText($outMeta, ($meta | ConvertTo-Json), $utf8)
Write-Host "Saved: $outTxt / $outJson / $outErr / $outMeta"
if ($timedOut) { Write-Host "TIMEOUT after $TimeoutSec s"; exit 3 }
exit 0
