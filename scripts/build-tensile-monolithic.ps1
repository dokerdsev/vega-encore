# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
#
# Build a monolithic (non-lazy) Tensile library for gfx900 so that rocBLAS 7.2.1
# can dispatch all transpose layouts (TT/TN/NT/NN), including the f16 T,N path
# used by llama.cpp. See docs/rocblas-gfx900-fix.md.

param(
    [string]$RocmRoot      = 'N:\vega-hip\rocm-7.2.1',
    [string]$TensileVenv   = 'N:\vega-hip\tensile-gfx900\venv',
    [string]$LogicDir      = 'N:\vega-hip\tensile-gfx900\rocBLAS\library\src\blas3\Tensile\Logic\asm_full\vega10',
    [string]$OutDir        = 'N:\vega-hip\tensile-gfx900\tuned',
    [string]$MsvcDir       = $(if ($env:VEGA_MSVC_ROOT) { $env:VEGA_MSVC_ROOT } else { 'N:\toolchain\msvc\Contents\VC\Tools\MSVC\14.44.35207' }),
    [string]$WinSdkDir     = $(if ($env:VEGA_WINSDK_ROOT) { $env:VEGA_WINSDK_ROOT } else { 'N:\toolchain\winsdk\c' }),
    [string]$WinSdkVersion = $(if ($env:VEGA_WINSDK_VERSION) { $env:VEGA_WINSDK_VERSION } else { '10.0.28000.0' }),
    [string]$Architecture  = 'gfx900',
    [int]$Jobs             = 6
)

$ErrorActionPreference = 'Stop'

$core   = Join-Path $RocmRoot '_rocm_sdk_core'
$devel  = Join-Path $RocmRoot '_rocm_sdk_devel'
$custom = Join-Path $RocmRoot '_rocm_sdk_libraries_custom'
$exe    = Join-Path $TensileVenv 'Scripts\TensileCreateLibrary.exe'

foreach ($p in $core, $devel, $custom, $LogicDir) {
    if (-not (Test-Path $p)) { throw "path not found: $p" }
}
if (-not (Test-Path $exe)) { throw "TensileCreateLibrary.exe not found: $exe" }
if (-not (Test-Path $MsvcDir)) { throw "MSVC directory not found: $MsvcDir" }
$sdkInclude = Join-Path $WinSdkDir "Include\$WinSdkVersion"
if (-not (Test-Path $sdkInclude)) {
    $candidates = Get-ChildItem (Join-Path $WinSdkDir 'Include') -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending
    if (-not $candidates) { throw "Windows SDK include directory not found under $WinSdkDir" }
    $WinSdkVersion = $candidates[0].Name
    Write-Host "Windows SDK $WinSdkVersion selected from $WinSdkDir"
}

$libraryOut = Join-Path $OutDir 'library'
New-Item -ItemType Directory -Force $OutDir | Out-Null

# Toolchain: clang++ from ROCm, MSVC/Windows SDK headers and libs for the host part.
$env:PATH = "$core\bin;$core\lib\llvm\bin;$devel\bin;$custom\bin;$MsvcDir\bin\Hostx64\x64;$env:PATH"
$env:INCLUDE = "$MsvcDir\include;$WinSdkDir\Include\$WinSdkVersion\ucrt;$WinSdkDir\Include\$WinSdkVersion\um;$WinSdkDir\Include\$WinSdkVersion\shared;$WinSdkDir\Include\$WinSdkVersion\winrt"
$env:LIB = "$MsvcDir\lib\x64;$WinSdkDir\um\x64;$WinSdkDir\ucrt\x64"
$env:HIP_PLATFORM = 'amd'
$env:HIP_PATH = $core
$env:ROCM_PATH = $core
$env:TENSILE_EXTRA_HIP_FLAGS = "--rocm-path=$core --rocm-device-lib-path=$core/lib/llvm/amdgcn/bitcode -Xclang -fno-cuda-host-device-constexpr -mcode-object-version=4"

Write-Host "Building monolithic Tensile library for $Architecture"
Write-Host "  logic: $LogicDir"
Write-Host "  out:   $libraryOut"

& $exe $LogicDir $libraryOut HIP --architecture $Architecture --code-object-version V4 --no-enumerate --jobs $Jobs
if ($LASTEXITCODE -ne 0) { throw "TensileCreateLibrary failed with exit code $LASTEXITCODE" }

# Tensile 4.45 writes the catalog into a nested "library" directory.
$catalog = Get-ChildItem $libraryOut -Recurse -Filter 'TensileLibrary.dat' -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $catalog) { throw "TensileLibrary.dat not found under $libraryOut" }

Write-Host "OK: $($catalog.FullName) ($([math]::Round($catalog.Length / 1MB, 2)) MB)"
Write-Host "Use it with:"
Write-Host "  `$env:ROCBLAS_TENSILE_LIBPATH = '$($catalog.DirectoryName)'"
