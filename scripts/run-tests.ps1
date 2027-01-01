# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
#
# Local test suite for the working (forced-MMQ) HIP stack.
# Covers: device + bench + CPU-reference answers for Q8_0 and IQ1_S,
# default ubatch 512 with FlashAttention auto, and -fa off with -ub 8.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\scripts\run-tests.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\run-tests.ps1 -VegaRoot D:\vega-hip

param(
    [string]$VegaRoot = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),
    [int]$Threads = 2
)

$ErrorActionPreference = 'Continue'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$projectRoot = Split-Path -Parent $scriptDir
$bin = Join-Path $VegaRoot 'build\hip\bin'
$results = Join-Path $projectRoot 'results'
New-Item -ItemType Directory -Force $results | Out-Null

$failed = @()

function Invoke-Script([string]$file, [string[]]$arguments) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $file @arguments 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "failed: $file $($arguments -join ' ')" }
    return $out
}

function Step([string]$name, [scriptblock]$body) {
    Write-Host ''
    Write-Host "==> $name" -ForegroundColor Cyan
    try {
        & $body
        Write-Host '    OK' -ForegroundColor Green
    } catch {
        Write-Host "    FAIL: $($_.Exception.Message)" -ForegroundColor Red
        $script:failed += $name
    }
}

$smoke = Join-Path $scriptDir 'hip-llamacpp-smoke.ps1'
$q8 = Join-Path $VegaRoot 'models\Qwen2.5-0.5B-Instruct-Q8_0.gguf'
$iq1s = Join-Path $VegaRoot 'models\qwen2-0.5b-instruct-iq1_s-imat.gguf'

Step 'smoke: Q8_0 (device, bench, CPU reference)' {
    $o = Invoke-Script $smoke @('-VegaRoot', $VegaRoot, '-Threads', $Threads)
    if ($o -notmatch 'OK:') { throw 'smoke did not report an OK line' }
}

Step 'smoke: IQ1_S (CPU reference)' {
    $exp = Join-Path $projectRoot 'tests\expected\qwen2-0.5b-iq1s-hello.txt'
    $o = Invoke-Script $smoke @('-VegaRoot', $VegaRoot, '-Threads', $Threads, '-Model', $iq1s, '-ExpectedPath', $exp)
    if ($o -notmatch 'OK:') { throw 'smoke did not report an OK line' }
}

Step 'llama-bench: ubatch 512, FA auto' {
    $log = Join-Path $results 'test-bench-ub512.txt'
    $out = & (Join-Path $bin 'llama-bench.exe') -m $q8 -p 64 -n 32 -r 1 -ngl 99 -t $Threads -ub 512 2>&1 | Out-String
    [System.IO.File]::WriteAllText($log, $out, (New-Object System.Text.UTF8Encoding($false)))
    if ($LASTEXITCODE -ne 0) { throw "llama-bench exit $LASTEXITCODE (see $log)" }
    if ($out -notmatch 'pp64' -and $out -notmatch 'pp512') { throw 'no pp row in bench output' }
}

Step 'llama-cli: -fa off -ub 8' {
    $log = Join-Path $results 'test-fa-off-ub8.txt'
    $out = & (Join-Path $bin 'llama-cli.exe') -m $q8 -p 'Hello' -n 8 -ngl 99 -t $Threads -fa off -ub 8 2>&1 | Out-String
    [System.IO.File]::WriteAllText($log, $out, (New-Object System.Text.UTF8Encoding($false)))
    if ($LASTEXITCODE -ne 0) { throw "llama-cli exit $LASTEXITCODE (see $log)" }
}

Write-Host ''
if ($failed.Count -gt 0) {
    Write-Host "FAILED: $($failed -join ', ')" -ForegroundColor Red
    exit 1
}
Write-Host 'ALL TESTS PASSED' -ForegroundColor Green
exit 0
