# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# hip-env.ps1 — окружение для запуска наших HIP-сборок llama.cpp на gfx900 (driver HIP 5.7).
#
# Dot-source перед запуском llama-cli/bench/server:
#   . .\scripts\hip-env.ps1
#   N:\vega-hip\build\hip\bin\llama-cli.exe -m <model> -ngl 99 -t 2 -p "Hello" -n 16
#
# Что делает: добавляет в PATH каталог бинарей и 7.2.1-библиотеки, ставит
# ROCBLAS_TENSILE_LIBPATH на сгенерированные gfx900-ядра, выключает hipblaslt
# (для gfx900 ядер нет) и проверяет наличие ключевых файлов.

$VegaRoot = if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }
$HipBin   = Join-Path $VegaRoot 'build\hip\bin'
$LibsBin  = Join-Path $VegaRoot 'rocm-7.2.1\_rocm_sdk_libraries_custom\bin'
$CoreBin  = Join-Path $VegaRoot 'rocm-7.2.1\_rocm_sdk_core\bin'
$TensileTuned = Join-Path $VegaRoot 'tensile-gfx900\tuned\library'
$Tensile      = Join-Path $VegaRoot 'tensile-gfx900\full-out\library'
if (Test-Path $TensileTuned) { $Tensile = $TensileTuned }

$env:PATH = "$HipBin;$LibsBin;$CoreBin;" + $env:PATH
foreach ($p in $HipBin, $LibsBin) {
    if (-not (Test-Path $p)) { throw "HIP environment incomplete: $p not found (check VEGA_ROOT)" }
}
if (Test-Path $Tensile) { $env:ROCBLAS_TENSILE_LIBPATH = $Tensile }
$env:ROCBLAS_USE_HIPBLASLT = '0'

Write-Host "HIP env for gfx900 (driver HIP 5.7):" -ForegroundColor Cyan
Write-Host "  bin     : $HipBin"
Write-Host "  libs    : $LibsBin"
Write-Host "  core    : $CoreBin"
Write-Host "  tensile : $(if ($env:ROCBLAS_TENSILE_LIBPATH) { $env:ROCBLAS_TENSILE_LIBPATH } else { '<нет — rocBLAS-путь недоступен>' })"

$shim = Join-Path $HipBin 'amdhip64_7.dll'
if (-not (Test-Path $shim)) {
    Write-Host "ВНИМАНИЕ: нет прослойки $shim — скопируйте shim\out\amdhip64_7.dll в bin" -ForegroundColor Yellow
}
$driver = 'C:\Windows\System32\amdhip64.dll'
if (Test-Path $driver) {
    Write-Host "  driver  : $driver ($((Get-Item $driver).VersionInfo.FileVersion))"
} else {
    Write-Host "ВНИМАНИЕ: драйверный HIP runtime не найден в System32 (обновление драйвера?)" -ForegroundColor Yellow
}
