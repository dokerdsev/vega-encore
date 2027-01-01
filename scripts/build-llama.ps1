# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# build-llama.ps1 — сборка llama.cpp из исходников на этой машине (без прав администратора).
#
# Примеры:
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-llama.ps1 -Backend cpu
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-llama.ps1 -Backend hip -Targets gfx900
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-llama.ps1 -Backend vulkan   # требует glslc
#
# Требования:
#   * MSVC + Windows SDK (см. env.ps1);
#   * для -Backend hip — распакованный ROCm/HIP SDK (см. scripts/fetch-rocm.ps1).

[CmdletBinding()]
param(
    [ValidateSet('cpu', 'hip', 'vulkan')]
    [string]$Backend = 'cpu',

    [string]$Targets = 'gfx900',

    # Дефолты не зависят от того, задан ли $env:VEGA_ROOT (иначе Join-Path падает с null).
    [string]$Source = $(if ($env:VEGA_ROOT) { Join-Path $env:VEGA_ROOT 'src\llama.cpp' } else { 'N:\vega-hip\src\llama.cpp' }),

    [string]$BuildRoot = $(if ($env:VEGA_ROOT) { Join-Path $env:VEGA_ROOT 'build' } else { 'N:\vega-hip\build' }),

    [int]$Jobs = 4,

    [switch]$Clean
)

$ErrorActionPreference = 'Stop'

if (-not $env:VEGA_ROOT) { $env:VEGA_ROOT = 'N:\vega-hip' }
. (Join-Path $PSScriptRoot 'env.ps1')

$buildDir = Join-Path $BuildRoot $Backend
if ($Clean -and (Test-Path $buildDir)) { Remove-Item -Recurse -Force $buildDir }

$cmakeArgs = @(
    '-S', $Source,
    '-B', $buildDir,
    '-G', 'Ninja',
    '-DCMAKE_BUILD_TYPE=Release',
    '-DLLAMA_CURL=OFF',
    '-DLLAMA_BUILD_TESTS=OFF',
    '-DLLAMA_BUILD_EXAMPLES=ON',
    '-DLLAMA_BUILD_TOOLS=ON'
)

switch ($Backend) {
    'cpu' {
        $cmakeArgs += @(
            '-DCMAKE_C_COMPILER=cl',
            '-DCMAKE_CXX_COMPILER=cl',
            '-DGGML_NATIVE=ON'
        )
    }
    'vulkan' {
        $cmakeArgs += @(
            '-DCMAKE_C_COMPILER=cl',
            '-DCMAKE_CXX_COMPILER=cl',
            '-DGGML_VULKAN=ON'
        )
    }
    'hip' {
        $hipcc = (Get-Command hipcc.exe -ErrorAction SilentlyContinue).Source
        if (-not $hipcc) { throw 'hipcc not found in PATH — run scripts/fetch-rocm.ps1 and re-open env.ps1' }
        $cmakeArgs += @(
            '-DGGML_HIP=ON',
            "-DGPU_TARGETS=$Targets",
            "-DAMDGPU_TARGETS=$Targets",
            "-DCMAKE_HIP_ARCHITECTURES=$Targets",
            '-DCMAKE_C_COMPILER=cl',
            "-DCMAKE_CXX_COMPILER=$hipcc",
            '-DGGML_HIP_GRAPHS=OFF',
            '-DGGML_HIP_NO_VMM=ON'
        )
    }
}

Write-Host "== CMake configure ($Backend) =="
& cmake @cmakeArgs
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed: $LASTEXITCODE" }

Write-Host "== Build ($Backend, -j $Jobs) =="
& cmake --build $buildDir --config Release -j $Jobs
if ($LASTEXITCODE -ne 0) { throw "cmake build failed: $LASTEXITCODE" }

Write-Host "== Done: $buildDir =="
Get-ChildItem $buildDir -Filter '*.exe' | Select-Object Name, @{n = 'MB'; e = { [math]::Round($_.Length / 1MB, 1) } } | Format-Table -AutoSize
