# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# hip-llamacpp-smoke.ps1 — smoke-тест llama.cpp на драйверном HIP 5.7 через прослойку amdhip64_7.dll.
#
# Что проверяет:
#   1) устройство ROCm0 видно;
#   2) llama-bench считает (pp8/tg8);
#   3) greedy-ответ GPU СОВПАДАЕТ с эталонным ответом CPU на тот же промпт.
#      Эталон лежит в tests\expected\qwen2-0.5b-q8_0-hello.txt (сгенерирован CPU-сборкой
#      на том же промпте). Сравнивается только сам сгенерированный текст, без строк лога.
#      При расхождении скрипт завершается с exit 1 и пишет diff в results\.
#
# Предусловия:
#   * ggml-hip.dll собран с code object v4 и GGML_CUDA_FORCE_MMQ (scripts\build-gfx900-mmq.ps1);
#   * прослойка amdhip64_7.dll лежит рядом с ggml-hip.dll (build\hip\bin);
#   * DLL 7.2.1 hipblas/rocblas/rocsolver/libhipblaslt доступны (bin или PATH);
#   * модель Q8_0 0.5B и CPU-сборка baseline\cpu (для -RegenerateExpected).
#   * smoke по умолчанию гоняет -ub 8 (MMVQ-путь); default ubatch 512 проверяется
#     отдельным прогоном llama-bench/llama-cli без -ub.
#
# Пример:
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1 -RegenerateExpected
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1 -Model <путь>\model.gguf -ExpectedPath <файл>

[CmdletBinding()]
param(
    [string]$VegaRoot = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),
    [string]$Model = '',
    [string]$Prompt = 'Hello, my name is',
    [int]$Ubatch = 8,
    [int]$Threads = 2,
    [string]$ExpectedPath = '',
    [switch]$RegenerateExpected
)

$ErrorActionPreference = 'Continue'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { (Get-Location).Path }
$projectRoot = Split-Path -Parent $scriptDir
$bin        = Join-Path $VegaRoot 'build\hip\bin'
if (-not $Model) { $Model = Join-Path $VegaRoot 'models\Qwen2.5-0.5B-Instruct-Q8_0.gguf' }
if (-not (Test-Path $Model)) {
    throw "model not found: $Model (pass -Model or set `$env:VEGA_ROOT; see README Build from source)"
}
$libs       = Join-Path $VegaRoot 'rocm-7.2.1\_rocm_sdk_libraries_custom\bin'
$core       = Join-Path $VegaRoot 'rocm-7.2.1\_rocm_sdk_core\bin'
$results    = Join-Path $VegaRoot 'results'
New-Item -ItemType Directory -Force $results | Out-Null
if (-not $ExpectedPath) { $ExpectedPath = Join-Path $projectRoot 'tests\expected\qwen2-0.5b-q8_0-hello.txt' }

if (-not (Test-Path $Model)) { throw "нет модели: $Model" }
if (-not (Test-Path (Join-Path $bin 'amdhip64_7.dll'))) { throw "нет прослойки в $bin — соберите shim/build-shim.ps1 и скопируйте amdhip64_7.dll" }

$env:PATH = "$bin;$libs;$core;" + $env:PATH

function Section([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }

# Вытащить только сгенерированный текст из вывода llama-cli: строки после эха промпта
# ("> <prompt>") до первой строки лога/таймингов.
function Get-GeneratedText([string]$Raw) {
    $esc = [char]27
    $clean = $Raw -replace ($esc + '\[[0-9;]*m'), ''
    $lines = $clean -split "`r?`n"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].TrimEnd() -eq ('> ' + $Prompt)) { $start = $i; break }
    }
    if ($start -lt 0) { throw 'не найдено эхо промпта ("> ' + $Prompt + '") в выводе llama-cli' }
    $text = New-Object System.Collections.Generic.List[string]
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -match '^\s*\[' -or
            $l -match 'llama_perf|load time|print_info|sampling time|^llama :|^main:|^Exiting|^> \s*$') { break }
        if ($l.Trim().Length -eq 0) { continue }
        $text.Add($l.TrimEnd())
    }
    return ($text -join "`n").Trim()
}

Section 'Устройство'
$devLog = Join-Path $results 'hip-llamacpp-listdevices.txt'
& (Join-Path $bin 'llama-cli.exe') --list-devices 2>&1 | Tee-Object -FilePath $devLog | Out-Null
Get-Content $devLog | Where-Object { $_ -match 'ROCm|Available' } | ForEach-Object { Write-Host "    $($_.Trim())" }
if (-not (Select-String -Path $devLog -Pattern 'ROCm0:.*Vega' -Quiet)) { throw 'устройство ROCm0 не найдено — проверьте прослойку/сборку' }

Section "llama-bench: pp8/tg8, ubatch=$Ubatch"
$benchLog = Join-Path $results "hip-bench-57-ub$Ubatch.txt"
$benchOut = & (Join-Path $bin 'llama-bench.exe') -m $Model -p 8 -n 8 -r 1 -ngl 99 -t $Threads -ub $Ubatch 2>&1 | Out-String
[System.IO.File]::WriteAllText($benchLog, $benchOut, (New-Object System.Text.UTF8Encoding $false))
$benchOut.Trim() -split "`r?`n" | Where-Object { $_ -match 'ROCm|tg|pp|error|failed' } | ForEach-Object { Write-Host "    $($_.Trim())" }
if ($LASTEXITCODE -ne 0) { throw 'llama-bench завершился с ошибкой' }
Write-Host "    лог: $benchLog"

Section 'CPU-эталон'
if ($RegenerateExpected -or -not (Test-Path $ExpectedPath)) {
    $cpu = Join-Path $VegaRoot 'baseline\cpu\llama-cli.exe'
    if (-not (Test-Path $cpu)) { throw "нет CPU-сборки: $cpu (нужна только для -RegenerateExpected)" }
    Write-Host "    генерирую эталон CPU-сборкой: $cpu"
    $cpuOut = & $cpu -m $Model -ngl 0 -t $Threads -n 16 --temp 0 -p $Prompt 2>&1 | Out-String
    $cpuText = Get-GeneratedText $cpuOut
    if (-not $cpuText) { throw 'CPU-сборка не дала сгенерированного текста' }
    New-Item -ItemType Directory -Force (Split-Path $ExpectedPath) | Out-Null
    [System.IO.File]::WriteAllText($ExpectedPath, $cpuText + "`n", (New-Object System.Text.UTF8Encoding $false))
    Write-Host "    эталон сохранён: $ExpectedPath"
}
$expected = (Get-Content $ExpectedPath -Raw).Trim()
Write-Host "    эталон ($ExpectedPath): $expected"

Section "llama-cli: greedy-ответ (ubatch=$Ubatch)"
$cliLog = Join-Path $results 'hip-llamacpp-answer-57.txt'
$cliOut = & (Join-Path $bin 'llama-cli.exe') -m $Model -ngl 99 -t $Threads -ub $Ubatch -n 16 --temp 0 -p $Prompt 2>&1 | Out-String
[System.IO.File]::WriteAllText($cliLog, $cliOut, (New-Object System.Text.UTF8Encoding $false))
if ($LASTEXITCODE -ne 0) { throw "llama-cli вернул exit $LASTEXITCODE (см. $cliLog)" }
$gpuText = Get-GeneratedText $cliOut
Write-Host "    ответ GPU: $gpuText"
Write-Host "    лог: $cliLog"

Section 'Сравнение ответов GPU и CPU'
if ($gpuText -ne $expected) {
    $diffLog = Join-Path $results 'hip-llamacpp-answer-mismatch.txt'
    [System.IO.File]::WriteAllText($diffLog,
        "expected (CPU):`n$expected`n`ngot (GPU):`n$gpuText`n`nexpected file: $ExpectedPath`nGPU log: $cliLog`n",
        (New-Object System.Text.UTF8Encoding $false))
    Write-Host "    FAIL: ответ GPU не совпал с CPU-эталоном" -ForegroundColor Red
    Write-Host "    diff: $diffLog"
    exit 1
}
Write-Host '    OK: ответ GPU посимвольно совпал с CPU-эталоном' -ForegroundColor Green

Write-Host ''
Write-Host 'ГОТОВО: устройство, bench и корректность проверены; логи в results/.' -ForegroundColor Green
exit 0
