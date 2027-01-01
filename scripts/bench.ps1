# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# bench.ps1 — замеры llama-bench / llama-perplexity с фиксацией пикового VRAM.
#
# Примеры:
#   powershell -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Backend vulkan -Mode bench
#   powershell -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Backend cpu    -Mode bench -Threads 2
#   powershell -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Backend vulkan -Mode ppl
#
# Результаты: results\<backend>-<mode>-<timestamp>.{txt,json}
# VRAM снимается счётчиками '\GPU Adapter Memory(*)\Dedicated Usage' / 'Shared Usage'
# (вся система, включая рабочий стол) во время прогона.

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('cpu', 'vulkan', 'hip', 'rocm-official')]
    [string]$Backend,

    [ValidateSet('bench', 'ppl')]
    [string]$Mode = 'bench',

    # Дефолты не зависят от того, задан ли $env:VEGA_ROOT (иначе Join-Path падает с null).
    [string]$Model = $(if ($env:VEGA_ROOT) { Join-Path $env:VEGA_ROOT 'models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf' } else { 'N:\vega-hip\models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf' }),

    [string]$Corpus = $(if ($env:VEGA_ROOT) { Join-Path $env:VEGA_ROOT 'models\corpus\wikitext-2-raw\wiki.test.raw' } else { 'N:\vega-hip\models\corpus\wikitext-2-raw\wiki.test.raw' }),

    [int]$Threads = 4,
    [int]$GpuLayers = 99,
    [int]$P = 512,
    [int]$N = 128,
    [int]$Repetitions = 3,
    [int]$Chunks = 8,

    [string]$BinDir = ''
)

$ErrorActionPreference = 'Stop'
$Root = if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }

if (-not $BinDir) {
    $BinDir = switch ($Backend) {
        'vulkan' { Join-Path $Root 'baseline\vulkan' }
        'rocm-official' { Join-Path $Root 'baseline\rocm' }
        'cpu' {
            # Своя CPU-сборка, если она есть; иначе — официальная CPU-сборка baseline.
            $own = Join-Path $Root 'build\cpu\bin'
            if (Test-Path (Join-Path $own 'llama-bench.exe')) { $own } else { Join-Path $Root 'baseline\cpu' }
        }
        'hip' {
            $own = Join-Path $Root 'build\hip\bin'
            if (Test-Path (Join-Path $own 'llama-bench.exe')) { $own } else { throw "HIP-сборка не найдена: $own (соберите scripts\build-hip-artifacts.ps1)" }
            $own
        }
    }
}
if (-not (Test-Path $BinDir)) { throw "binary dir not found: $BinDir (build it first)" }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$results = Join-Path $PSScriptRoot '..\results'
New-Item -ItemType Directory -Force $results | Out-Null
$base = Join-Path $results "$Backend-$Mode-$stamp"

$exe = if ($Mode -eq 'bench') { 'llama-bench.exe' } else { 'llama-perplexity.exe' }
$exePath = Join-Path $BinDir $exe
if (-not (Test-Path $exePath)) { throw "not found: $exePath" }

if ($Mode -eq 'bench') {
    $cliArgs = @('-m', $Model, '-p', $P, '-n', $N, '-r', $Repetitions, '-ngl', $GpuLayers, '-t', $Threads)
    if ($Backend -eq 'cpu') { $cliArgs = @('-m', $Model, '-p', $P, '-n', $N, '-r', $Repetitions, '-ngl', 0, '-t', $Threads) }
} else {
    if (-not (Test-Path $Corpus)) { throw "corpus not found: $Corpus" }
    $cliArgs = @('-m', $Model, '-f', $Corpus, '-c', 4096, '--chunks', $Chunks, '-ngl', $GpuLayers, '-t', $Threads)
    if ($Backend -eq 'cpu') { $cliArgs = @('-m', $Model, '-f', $Corpus, '-c', 4096, '--chunks', $Chunks, '-ngl', 0, '-t', $Threads) }
}

Write-Host "Running: $exe $($cliArgs -join ' ')"

$benchJob = Start-Job -ScriptBlock {
    param($exe, $a)
    & $exe @a 2>&1
} -ArgumentList $exePath, $cliArgs

$maxDed = 0.0
$maxShared = 0.0
while ($benchJob.State -eq 'Running') {
    try {
        $ded = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -ErrorAction Stop).CounterSamples |
            Measure-Object -Property CookedValue -Sum
        $sh = (Get-Counter '\GPU Adapter Memory(*)\Shared Usage' -ErrorAction Stop).CounterSamples |
            Measure-Object -Property CookedValue -Sum
        if ($ded.Sum / 1GB -gt $maxDed) { $maxDed = $ded.Sum / 1GB }
        if ($sh.Sum / 1GB -gt $maxShared) { $maxShared = $sh.Sum / 1GB }
    } catch { }
    Start-Sleep -Milliseconds 300
}

$output = Receive-Job $benchJob -Wait -AutoRemoveJob
$output | Tee-Object "$base.txt"

$summary = [ordered]@{
    backend               = $Backend
    mode                  = $Mode
    model                 = (Split-Path $Model -Leaf)
    timestamp             = $stamp
    powerplan             = ((powercfg /getactivescheme) -join ' ')
    vram_dedicated_gb_max = [math]::Round($maxDed, 2)
    vram_shared_gb_max    = [math]::Round($maxShared, 2)
}
$summary | ConvertTo-Json | Set-Content "$base.json"
Write-Host ($summary | ConvertTo-Json)
Write-Host "Saved: $base.txt / $base.json"
exit 0
