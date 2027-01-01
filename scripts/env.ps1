# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# env.ps1 — единая точка настройки окружения сборки для gfx900 на этой машине.
# Использование:  powershell -ExecutionPolicy Bypass -NoProfile -Command ". .\scripts\env.ps1"
# или:            . .\scripts\env.ps1
#
# Подхватывает (ничего не устанавливая и не требуя прав администратора):
#   * портативный MSVC (N:\toolchain\msvc) либо системный Visual Studio;
#   * Windows SDK (системный или распакованный портативный);
#   * портативный ROCm/HIP SDK (wheels rocm_sdk_*, распакованные в $VEGA_ROOT\rocm-*\);
#   * выставляет HIP_PATH / ROCM_PATH / HIP_DEVICE_LIB_PATH / PATH.

$ErrorActionPreference = 'Stop'

if (-not $env:VEGA_ROOT) { $env:VEGA_ROOT = 'N:\vega-hip' }
$VegaRoot = $env:VEGA_ROOT

function Prepend-Path([string]$p) {
    if ($p -and (Test-Path $p)) { $env:PATH = $p + ';' + $env:PATH }
}

function Find-Msvc {
    $candidates = @()
    $portableRoot = if ($env:VEGA_MSVC_ROOT) { $env:VEGA_MSVC_ROOT } else { 'N:\toolchain\msvc\Contents\VC\Tools\MSVC' }
    if (Test-Path $portableRoot) {
        $candidates += Get-ChildItem $portableRoot -Directory | Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName 'bin\Hostx64\x64\cl.exe' }
    }
    $vswhere = 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($vs) {
            $candidates += Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC') -Directory |
                Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'bin\Hostx64\x64\cl.exe' }
        }
    }
    $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}

function Find-Winsdk {
    $roots = @('C:\Program Files (x86)\Windows Kits\10', $(if ($env:VEGA_WINSDK_ROOT) { $env:VEGA_WINSDK_ROOT } else { 'N:\toolchain\winsdk\c' }))
    foreach ($root in $roots) {
        $lib = Join-Path $root 'Lib'
        if (-not (Test-Path $lib)) { continue }
        $ver = Get-ChildItem $lib -Directory | Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
            Sort-Object Name -Descending | Select-Object -First 1
        if ($ver) { return [pscustomobject]@{ Root = $root; Version = $ver.Name } }
    }
    throw 'Windows SDK not found'
}

# --- MSVC ---
$cl = Find-Msvc
if (-not $cl) { throw 'MSVC cl.exe not found (expected N:\toolchain\msvc or Visual Studio)' }
$msvcDir = Split-Path (Split-Path (Split-Path (Split-Path $cl -Parent) -Parent) -Parent) -Parent

# --- Windows SDK ---
$sdk = Find-Winsdk
$sdkRoot = $sdk.Root
$sdkVer = $sdk.Version

$env:VEGA_MSVC = $msvcDir
$env:VEGA_SDK = $sdkRoot
$env:VEGA_SDK_VER = $sdkVer

$env:INCLUDE = @(
    (Join-Path $msvcDir 'include'),
    (Join-Path $sdkRoot "Include\$sdkVer\ucrt"),
    (Join-Path $sdkRoot "Include\$sdkVer\um"),
    (Join-Path $sdkRoot "Include\$sdkVer\shared"),
    (Join-Path $sdkRoot "Include\$sdkVer\winrt"),
    (Join-Path $sdkRoot "Include\$sdkVer\cppwinrt")
) -join ';'

$env:LIB = @(
    (Join-Path $msvcDir 'lib\x64'),
    (Join-Path $sdkRoot "Lib\$sdkVer\ucrt\x64"),
    (Join-Path $sdkRoot "Lib\$sdkVer\um\x64")
) -join ';'

Prepend-Path (Join-Path $msvcDir 'bin\Hostx64\x64')
Prepend-Path (Join-Path $sdkRoot "bin\$sdkVer\x64")

# --- ROCm / HIP SDK (портативная распаковка wheels) ---
$rocm = Get-ChildItem (Join-Path $VegaRoot 'rocm-*') -Directory -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending | Select-Object -First 1
if ($rocm) {
    $hipHome = $rocm.FullName
    $inner = Join-Path $hipHome '_rocm_sdk_core'
    if (Test-Path $inner) { $hipHome = $inner }

    $env:ROCM_PATH = $hipHome
    $env:HIP_PATH = $hipHome
    $env:VEGA_ROCM = $hipHome

    Prepend-Path (Join-Path $hipHome 'bin')
    Prepend-Path (Join-Path $hipHome 'lib\llvm\bin')

    $devLib = Join-Path $hipHome 'lib\llvm\amdgcn\bitcode'
    if (Test-Path $devLib) { $env:HIP_DEVICE_LIB_PATH = $devLib }
}

Write-Host "VEGA_ROOT   = $VegaRoot"
Write-Host "MSVC        = $msvcDir"
Write-Host "Windows SDK = $sdkRoot $sdkVer"
if ($env:ROCM_PATH) { Write-Host "ROCm        = $env:ROCM_PATH" } else { Write-Host "ROCm        = <not found>" }
