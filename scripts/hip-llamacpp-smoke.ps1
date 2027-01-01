# hip-llamacpp-smoke.ps1 — запуск llama.cpp на драйверном HIP 5.7 через прослойку amdhip64_7.dll.
#
# Предусловия:
#   * ggml-hip.dll пересобран с -mcode-object-version=4 (см. docs/11-diary.md, запись 10);
#   * прослойка shim\out\amdhip64_7.dll лежит рядом с ggml-hip.dll (build\hip\bin);
#   * DLL 7.2.1 hipblas/rocblas/rocsolver/libhipblaslt доступны (build\hip\bin или PATH);
#   * рабочая сборка использует GGML_CUDA_FORCE_MMQ, поэтому default ubatch 512 тоже работает;
#     параметр -Ubatch оставлен для сравнения с MMVQ-путём (по умолчанию 8).
#
# Пример:
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1 -Model N:\vega-hip\models\Qwen2.5-0.5B-Instruct-Q8_0.gguf

[CmdletBinding()]
param(
    [string]$VegaRoot = 'N:\vega-hip',
    [string]$Model = 'N:\vega-hip\models\Qwen2.5-0.5B-Instruct-Q8_0.gguf',
    [int]$Ubatch = 8,
    [int]$Threads = 2,
    [switch]$KeepOut
)

$ErrorActionPreference = 'Continue'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { (Get-Location).Path }
$projectRoot = Split-Path -Parent $scriptDir
$bin = Join-Path $VegaRoot 'build\hip\bin'
$libs = Join-Path $VegaRoot 'rocm-7.2.1\_rocm_sdk_libraries_custom\bin'
$core = Join-Path $VegaRoot 'rocm-7.2.1\_rocm_sdk_core\bin'
$results = Join-Path $VegaRoot 'results'
New-Item -ItemType Directory -Force $results | Out-Null

if (-not (Test-Path $Model)) { throw "нет модели: $Model" }
if (-not (Test-Path (Join-Path $bin 'amdhip64_7.dll'))) { throw "нет прослойки в $bin — соберите shim/build-shim.ps1 и скопируйте amdhip64_7.dll" }

$env:PATH = "$bin;$libs;$core;" + $env:PATH

function Section([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }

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

Section "llama-cli: greedy-ответ (ubatch=$Ubatch)"
$cliLog = Join-Path $results "hip-llamacpp-answer-57.txt"
$cliOut = & (Join-Path $bin 'llama-cli.exe') -m $Model -ngl 99 -t $Threads -ub $Ubatch -n 16 --temp 0 -p 'Hello, my name is' 2>&1 | Out-String
[System.IO.File]::WriteAllText($cliLog, $cliOut, (New-Object System.Text.UTF8Encoding $false))
$answer = ($cliOut -split "`r?`n" | Where-Object { $_ -match 'Hello' } | Select-Object -Last 2) -join ' | '
Write-Host "    ответ: $answer"
Write-Host "    лог: $cliLog"

Write-Host ''
Write-Host 'ГОТОВО: см. логи в results/.' -ForegroundColor Green
