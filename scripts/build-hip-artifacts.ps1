# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# build-hip-artifacts.ps1 -- reproducible HIP (gfx900) build of llama.cpp + runtime smoke tests.
#
# What it does (idempotent, safe to re-run):
#   1. loads scripts\env.ps1 (portable MSVC + Windows SDK + ROCm/HIP SDK);
#   2. checks out branch $Branch (created from $BaseTag if missing) in $Source;
#   3. applies patches\0001-hip-gfx900-diagnostics.patch if it is not applied yet;
#   4. repairs the split ROCm wheel layout so the hip*.cmake configs resolve
#      (hardlinks only, no admin rights needed, no files copied);
#   5. configures CMake (GGML_HIP=ON, --offload-arch=$Targets, C=clang, CXX=hipcc)
#      and builds $BuildTargets with -j $Jobs;
#   6. verifies the expected artifacts in <build>\bin;
#   7. runs smoke tests against BOTH HIP runtimes found under $VegaRoot
#      (7.2.1 is the build runtime, 7.1.1 is used by prepending its bin to PATH)
#      and writes raw logs to $ResultsDir\hip-*.txt;
#   8. exports `git diff $BaseTag..$Branch` to <Source>-gfx900.diff and checks the
#      Windows event log for WHEA 18 / Kernel-Power 41 during the build.
#
# Example:
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-hip-artifacts.ps1 -Jobs 2
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-hip-artifacts.ps1 -SkipBuild -SkipSmoke
#
# Notes:
#   * -Jobs > 3 is not recommended: this machine throws Machine Check Exceptions
#     (WHEA 18) under heavy all-core load and the compiler ICEs.
#   * ASCII only on purpose: Windows PowerShell 5.1 mis-parses Cyrillic in
#     BOM-less .ps1 files.

[CmdletBinding()]
param(
    [string]$VegaRoot    = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),
    [string]$Source      = '',
    [string]$BuildDir    = '',
    [string]$ResultsDir  = '',
    [string]$Branch      = 'vega-gfx900',
    [string]$BaseTag     = 'v1.2.0',
    [string]$Targets     = 'gfx900',
    [string[]]$BuildTargets = @('llama-cli', 'llama-bench', 'llama-server'),
    [string]$Model       = '',
    [int]$Jobs           = 2,
    [switch]$Clean,
    [switch]$ForceReconfigure,
    [switch]$SkipBuild,
    [switch]$SkipSmoke,
    [switch]$SkipDiff
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ---------------------------------------------------------------- constants ---
$ProjectRoot = Split-Path $PSScriptRoot -Parent
$PatchFile   = Join-Path $ProjectRoot 'patches\0001-hip-gfx900-diagnostics.patch'
$PatchMarker = 'HIP runtime reported 0 devices'

if (-not $Source)     { $Source     = Join-Path $VegaRoot 'src\llama.cpp' }
if (-not $BuildDir)   { $BuildDir   = Join-Path $VegaRoot 'build\hip' }
if (-not $ResultsDir) { $ResultsDir = Join-Path $ProjectRoot 'results' }
if (-not $Model)      { $Model      = Join-Path $VegaRoot 'models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf' }

$BinDir = Join-Path $BuildDir 'bin'
$DiffOut = Join-Path $VegaRoot 'src\llama.cpp-gfx900.diff'

$script:StepNo = 0
function Step([string]$msg) {
    $script:StepNo++
    Write-Host ''
    Write-Host ("[{0}] {1}" -f $script:StepNo, $msg) -ForegroundColor Cyan
}
function Ok([string]$msg)   { Write-Host "    OK   $msg" -ForegroundColor Green }
function Info([string]$msg) { Write-Host "    ..   $msg" }
function Fail([string]$msg) { throw $msg }

function Invoke-Native([string]$exe, [string[]]$argList, [string]$what) {
    $out = & $exe @argList 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        ($out | Out-String) | Write-Host
        Fail "$what failed (exit $code): $exe $($argList -join ' ')"
    }
    return ($out | Out-String)
}

# ------------------------------------------------------------------- env -----
Step "Environment (env.ps1)"
if (-not (Test-Path (Join-Path $PSScriptRoot 'env.ps1'))) { Fail "scripts\env.ps1 not found next to this script" }
$env:VEGA_ROOT = $VegaRoot
. (Join-Path $PSScriptRoot 'env.ps1')
# hip-config.cmake runs `hipconfig --platform` which fails in the portable layout,
# so the platform has to be supplied explicitly.
$env:HIP_PLATFORM = 'amd'

foreach ($tool in 'git', 'cmake', 'ninja') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Fail "$tool not found in PATH" }
}
if (-not $env:ROCM_PATH) { Fail "ROCm/HIP SDK not found under $VegaRoot\rocm-* (env.ps1 did not set ROCM_PATH)" }

# Resolve the split wheel directories of the newest ROCm 7.2.1 install.
$rocmRoot = Split-Path $env:ROCM_PATH -Parent
if ((Split-Path $env:ROCM_PATH -Leaf) -ne '_rocm_sdk_core') { Fail "unexpected ROCM_PATH layout: $env:ROCM_PATH" }
$CoreDir   = Join-Path $rocmRoot '_rocm_sdk_core'
$DevelDir  = Join-Path $rocmRoot '_rocm_sdk_devel'
$CustomDir = Join-Path $rocmRoot '_rocm_sdk_libraries_custom'
foreach ($d in $CoreDir, $DevelDir, $CustomDir) {
    if (-not (Test-Path $d)) { Fail "missing $d -- ROCm wheel extraction incomplete (see scripts/fetch-rocm.ps1)" }
}
$ClangPp = Join-Path $CoreDir 'lib\llvm\bin\clang++.exe'
$Clang = Join-Path $CoreDir 'lib\llvm\bin\clang.exe'
foreach ($f in $ClangPp, $Clang) { if (-not (Test-Path $f)) { Fail "missing $f" } }
Ok "ROCM_PATH = $env:ROCM_PATH"
Ok "clang     = $Clang"
Ok "clang++   = $ClangPp"
# hipcc.exe is NOT used as the C++ compiler: on Windows the wrapper re-serialises
# the command line and drops escaped quotes, so -DGGML_CUDA_FA_QUANTS=\"...\" turns
# into tokens and ggml-cuda.cu fails with "use of undeclared identifier 'q4_0'".
# clang++.exe from the same SDK compiles the identical .cu file correctly (--hip-path
# has to be passed explicitly because the portable install is not /opt/rocm).

# ------------------------------------------------------------------- git -----
Step "Source / branch / patch ($Source)"
if (-not (Test-Path (Join-Path $Source '.git'))) { Fail "$Source is not a git repository" }
Push-Location $Source
try {
    $head = (& git rev-parse --abbrev-ref HEAD 2>&1 | Out-String).Trim()
    $hasBranch = $false
    & git rev-parse --verify --quiet "refs/heads/$Branch" *> $null
    if ($LASTEXITCODE -eq 0) { $hasBranch = $true }

    if (-not $hasBranch) {
        Info "creating branch $Branch from $BaseTag"
        Invoke-Native 'git' @('branch', $Branch, $BaseTag) "git branch $Branch" | Out-Null
    }
    if ($head -ne $Branch) {
        Info "switching to $Branch"
        Invoke-Native 'git' @('switch', $Branch) "git switch $Branch" | Out-Null
    }
    Ok "on branch $(& git rev-parse --abbrev-ref HEAD)"

    $srcFile = Join-Path $Source 'ggml\src\ggml-cuda\ggml-cuda.cu'
    if (-not (Test-Path $srcFile)) { Fail "unexpected source layout: $srcFile not found" }
    if (-not (Select-String -Path $srcFile -Pattern $PatchMarker -Quiet)) {
        if (-not (Test-Path $PatchFile)) { Fail "diagnostics patch not found: $PatchFile" }
        Info "applying $(Split-Path $PatchFile -Leaf)"
        $check = & git apply --check $PatchFile 2>&1
        if ($LASTEXITCODE -ne 0) { ($check | Out-String) | Write-Host; Fail "git apply --check failed (branch already patched differently?)" }
        Invoke-Native 'git' @('apply', $PatchFile) 'git apply diagnostics patch' | Out-Null
        Ok "patch applied"
    } else {
        Ok "patch already present (marker '$PatchMarker' found)"
    }
    $stat = (& git diff $BaseTag --stat 2>&1 | Out-String).Trim()
    if (-not $stat) { Fail "no changes against $BaseTag -- the diagnostics patch is not in the tree" }
    Info "git diff $BaseTag --stat:`n$stat"
}
finally { Pop-Location }

# ------------------------------------------------ ROCm wheel layout repair ---
Step "Repair split ROCm wheel layout (hardlinks, idempotent)"
# The pip wheels ship a single-prefix ROCm layout split in three: the HIP runtime
# libs are in _rocm_sdk_core, the cmake configs/headers/import libs in
# _rocm_sdk_devel, and rocblas/hipblas DLLs in _rocm_sdk_libraries_custom.
# hip-targets.cmake / hipblas-targets.cmake compute their prefix as
# "<dir of config>/../../.." and therefore look for amdhip64.lib + *.dll inside
# _rocm_sdk_devel. We satisfy them with hardlinks (same volume, no admin, no copy).
$links = @(
    @{ Path = Join-Path $DevelDir 'lib\amdhip64.lib';   Target = Join-Path $CoreDir 'lib\amdhip64.lib' },
    @{ Path = Join-Path $DevelDir 'bin\amdhip64_7.dll'; Target = Join-Path $CoreDir 'bin\amdhip64_7.dll' }
)
Get-ChildItem (Join-Path $CustomDir 'bin') -Filter '*.dll' -ErrorAction SilentlyContinue | ForEach-Object {
    $links += @{ Path = Join-Path $DevelDir ('bin\' + $_.Name); Target = $_.FullName }
}
$created = 0
foreach ($l in $links) {
    if (Test-Path $l.Path) { continue }
    if (-not (Test-Path $l.Target)) { Fail "hardlink source missing: $($l.Target)" }
    New-Item -ItemType HardLink -Path $l.Path -Target $l.Target | Out-Null
    $created++
}
Ok "hardlinks created: $created (already present: $($links.Count - $created))"

# ------------------------------------------------------------------ cmake ----
Step "CMake configure ($BuildDir)"
$ExpectedArtifacts = @('ggml-hip.dll', 'llama-cli.exe', 'llama-bench.exe', 'llama-server.exe')
$needConfigure = $ForceReconfigure -or $Clean -or -not (Test-Path (Join-Path $BuildDir 'build.ninja'))
if ($Clean -and (Test-Path $BuildDir)) {
    Info "removing $BuildDir"
    Remove-Item -Recurse -Force $BuildDir
}
$cmakeArgs = @(
    '-S', $Source, '-B', $BuildDir, '-G', 'Ninja',
    '-DCMAKE_BUILD_TYPE=Release',
    "-DCMAKE_C_COMPILER=$Clang",
    "-DCMAKE_CXX_COMPILER=$ClangPp",
    "-DCMAKE_PREFIX_PATH=$DevelDir",
    "-DCMAKE_CXX_FLAGS=--offload-arch=$Targets --hip-path=$($CoreDir -replace '\\', '/') -I$($CoreDir -replace '\\', '/')/include",
    '-DGGML_HIP=ON',
    "-DGPU_TARGETS=$Targets",
    "-DAMDGPU_TARGETS=$Targets",
    "-DCMAKE_HIP_ARCHITECTURES=$Targets",
    '-DLLAMA_CURL=OFF',
    '-DLLAMA_BUILD_TESTS=OFF',
    '-DGGML_HIP_GRAPHS=OFF',
    '-DGGML_HIP_NO_VMM=ON',
    # no MFMA on gfx900 (GCN has no matrix cores); also reduces build time
    '-DGGML_HIP_MMQ_MFMA=OFF',
    '-DGGML_CCACHE=OFF'
)
$configureLog = Join-Path $ResultsDir 'hip-configure.log'
if ($needConfigure) {
    New-Item -ItemType Directory -Force -Path $ResultsDir | Out-Null
    $q = ($cmakeArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    cmd /c "cmake $q > `"$configureLog`" 2>&1"
    if ($LASTEXITCODE -ne 0) {
        Get-Content $configureLog -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 40 | Write-Host
        Fail "cmake configure failed (exit $LASTEXITCODE), full log: $configureLog"
    }
    Ok "configured; log: $configureLog"
} else {
    Ok "reusing existing configuration (use -ForceReconfigure to redo)"
}
# --offload-arch is passed through CMAKE_CXX_FLAGS because GGML on WIN32 forces
# CXX_IS_HIPCC and never forwards GPU_TARGETS to CMAKE_HIP_ARCHITECTURES; without
# it hipcc silently builds device code for gfx906 (the SDK default).
$ninja = Get-Content (Join-Path $BuildDir 'build.ninja') -Raw
if ($ninja -notmatch "--offload-arch=$Targets") { Fail "build.ninja has no --offload-arch=$Targets -- configure is stale" }
Ok "verified --offload-arch=$Targets in build.ninja"

# ------------------------------------------------------------------ build ----
if (-not $SkipBuild) {
    Step "Build (-j $Jobs): $($BuildTargets -join ', ')"
    $buildLog = Join-Path $ResultsDir 'hip-build.log'
    New-Item -ItemType Directory -Force -Path $ResultsDir | Out-Null
    $t0 = Get-Date
    $bt = ($BuildTargets -join ' ')
    cmd /c "cmake --build `"$BuildDir`" --config Release -j $Jobs --target $bt > `"$buildLog`" 2>&1"
    $code = $LASTEXITCODE
    $dt = [int]((Get-Date) - $t0).TotalSeconds
    if ($code -ne 0) {
        Get-Content $buildLog -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 60 | Write-Host
        Fail "build failed (exit $code) after ${dt}s, full log: $buildLog"
    }
    Ok "build finished in ${dt}s; log: $buildLog"
    # Guard against the known trap: device code silently built for the wrong arch.
    if ((Get-Content $buildLog -Raw) -match 'compiling for gfx906') {
        Fail "build log shows 'compiling for gfx906' -- offload arch is wrong, check CMAKE_CXX_FLAGS"
    }
} else {
    Step "Build skipped (-SkipBuild)"
}

# -------------------------------------------------------------- artifacts ----
Step "Verify artifacts ($BinDir)"
$missing = @()
foreach ($a in $ExpectedArtifacts) {
    $p = Join-Path $BinDir $a
    if (Test-Path $p) {
        $sz = [math]::Round((Get-Item $p).Length / 1MB, 2)
        Ok ("{0,-18} {1,8} MB" -f $a, $sz)
    } else { $missing += $a; Write-Host "    MISS $a" -ForegroundColor Yellow }
}
if ($missing.Count -gt 0) { Fail "missing artifacts: $($missing -join ', ') (run without -SkipBuild)" }

# The device code object must be gfx900: scan the DLL bytes for the arch string.
# (llvm-objdump on Windows cannot list the bundled code objects of a DLL, findstr can.)
$hipDll = Join-Path $BinDir 'ggml-hip.dll'
cmd /c "findstr /C:gfx900 `"$hipDll`" > nul 2>&1"
if ($LASTEXITCODE -eq 0) { Ok "ggml-hip.dll contains the gfx900 marker" }
else { Info "gfx900 marker not found in ggml-hip.dll (not fatal, but verify --offload-arch)" }

# --------------------------------------------------------------- smokes ------
function Invoke-Smoke([string]$exe, [string[]]$args_, [string]$outFile, [string]$errFile, [string]$extraPath) {
    $oldPath = $env:PATH
    try {
        if ($extraPath) { $env:PATH = $extraPath + ';' + $env:PATH }
        $p = Start-Process -FilePath $exe -ArgumentList $args_ -NoNewWindow -Wait -PassThru `
            -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        return $p.ExitCode
    }
    finally { $env:PATH = $oldPath }
}

function Describe-Exit([int]$code) {
    if ($code -eq 0) { return '0 (success)' }
    $u = if ($code -lt 0) { [int64]$code + 4294967296 } else { [int64]$code }
    $hex = ('0x{0:X8}' -f $u)
    if ($code -eq -1073741819) { return "$code ($hex, access violation == HIP runtime crash)" }
    if ($code -eq -1073741515) { return "$code ($hex, DLL not found -- check the runtime PATH)" }
    return "$code ($hex)"
}

if (-not $SkipSmoke) {
    New-Item -ItemType Directory -Force -Path $ResultsDir | Out-Null
    # Runtime DLL search paths: HIP runtime + rocblas/hipblas (+ MSVC CRT redist,
    # because clang links the dynamic CRT but the machine may have no VC redist).
    $crtDir = $null
    $crtCand = Get-ChildItem 'N:\toolchain\msvc\Contents\VC\Redist\MSVC' -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if ($crtCand) {
        $c = Join-Path $crtCand.FullName 'x64\Microsoft.VC143.CRT'
        if (Test-Path (Join-Path $c 'vcruntime140.dll')) { $crtDir = $c }
    }
    $ompDir = $null
    $ompCand = Get-ChildItem 'N:\toolchain\msvc\Contents\VC\Redist\MSVC' -Recurse -Filter 'libomp140.x86_64.dll' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($ompCand) { $ompDir = $ompCand.DirectoryName }

    # NB: keep the parentheses -- `@($a + '\bin', $b + '\bin')` is parsed by PowerShell
    # as one string concatenation chain, not as a two-element array.
    $basePath = @()
    foreach ($dir in @($CoreDir, $DevelDir, $CustomDir)) { $basePath += (Join-Path $dir 'bin') }
    if ($crtDir) { $basePath += $crtDir }
    if ($ompDir) { $basePath += $ompDir }
    $basePath = ($basePath | Where-Object { Test-Path $_ }) -join ';'

    $runtimes = @()
    $runtimes += @{ Tag = '721'; Path = $basePath; Note = 'build-time runtime (ROCm 7.2.1)' }
    $alt = Get-ChildItem $VegaRoot -Directory -Filter 'rocm-7.1.1' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($alt) {
        $altBin = Join-Path $alt.FullName '_rocm_sdk_core\bin'
        $altCustom = Join-Path $alt.FullName '_rocm_sdk_libraries_custom\bin'
        if (Test-Path $altBin) {
            $p711 = @($altBin)
            if (Test-Path $altCustom) {
                # ROCm 7.1.1 calls the library libhipblas.dll, 7.2.1 calls it
                # hipblas.dll. The import table of ggml-hip.dll (built against 7.2.1)
                # wants hipblas.dll, so alias it inside the 7.1.1 tree (hardlink).
                $hb = Join-Path $altCustom 'hipblas.dll'
                $hbSrc = Join-Path $altCustom 'libhipblas.dll'
                if (-not (Test-Path $hb) -and (Test-Path $hbSrc)) {
                    New-Item -ItemType HardLink -Path $hb -Target $hbSrc | Out-Null
                    Info "aliased libhipblas.dll -> hipblas.dll in $altCustom"
                }
                $p711 += $altCustom
            }
            if ($crtDir) { $p711 += $crtDir }
            if ($ompDir) { $p711 += $ompDir }
            # 7.1.1 first in PATH so its amdhip64_7.dll shadows the 7.2.1 one
            $runtimes += @{ Tag = '711'; Path = (($p711 | Where-Object { Test-Path $_ }) -join ';') + ';' + $basePath; Note = 'alternate runtime (ROCm 7.1.1)' }
        }
    } else {
        Info "rocm-7.1.1 not found -- only the 7.2.1 runtime is smoke-tested"
    }

    foreach ($rt in $runtimes) {
        Step "Smoke: llama-cli --list-devices on runtime $($rt.Tag) [$($rt.Note)]"
        $out = Join-Path $ResultsDir ("hip-runtime-{0}-listdevices.txt" -f $rt.Tag)
        $err = Join-Path $ResultsDir ("hip-runtime-{0}-listdevices.err.txt" -f $rt.Tag)
        $code = Invoke-Smoke (Join-Path $BinDir 'llama-cli.exe') @('--list-devices') $out $err $rt.Path
        Ok ("exit {0}; log: {1}" -f (Describe-Exit $code), $out)
        # PowerShell 5.1: casting an empty pipeline with [string] yields $null, so read
        # into a variable first and default to an empty string explicitly.
        $stdoutText = ''
        $stderrText = ''
        if (Test-Path $out) { $t = Get-Content $out -Raw -ErrorAction SilentlyContinue; if ($null -ne $t) { $stdoutText = [string]$t } }
        if (Test-Path $err) { $t = Get-Content $err -Raw -ErrorAction SilentlyContinue; if ($null -ne $t) { $stderrText = [string]$t } }
        Get-Content $out -ErrorAction SilentlyContinue | Select-Object -Last 12 | ForEach-Object { Write-Host "      $_" }
        if ($stderrText.Trim()) { Write-Host "      [stderr] $($stderrText.Trim())" -ForegroundColor DarkGray }
        # The diagnostics patch must fire when the runtime reports no device. Check both
        # streams: the hint is emitted via the ggml logger (stderr).
        $combined = @($stdoutText, $stderrText) -join "`n"
        if ($combined -match 'gfx900') { Ok 'gfx900 diagnostics hint present in the output' }
        elseif ($code -eq 0) { Info 'no diagnostics warning in output (runtime may have found a device)' }
        else { Info 'warning not reached (process died before backend init)' }
    }

    if ((Test-Path $Model)) {
        foreach ($rt in $runtimes) {
            Step "Smoke: llama-bench -ngl 99 on runtime $($rt.Tag)"
            $out = Join-Path $ResultsDir ("hip-bench-{0}.txt" -f $rt.Tag)
            $err = Join-Path $ResultsDir ("hip-bench-{0}.err.txt" -f $rt.Tag)
            $bargs = @('-m', $Model, '-p', '32', '-n', '8', '-r', '1', '-ngl', '99', '-t', '2')
            $code = Invoke-Smoke (Join-Path $BinDir 'llama-bench.exe') $bargs $out $err $rt.Path
            Ok ("exit {0}; log: {1}" -f (Describe-Exit $code), $out)
            Get-Content $out -ErrorAction SilentlyContinue | Select-Object -Last 14 | ForEach-Object { Write-Host "      $_" }
        }
    } else {
        Info "model not found, llama-bench smoke skipped: $Model"
    }
} else {
    Step "Smoke tests skipped (-SkipSmoke)"
}

# ------------------------------------------------------------------- diff ----
if (-not $SkipDiff) {
    Step "Export source diff"
    Push-Location $Source
    try {
        $diff = (& git diff "$BaseTag" 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) { Fail "git diff $BaseTag failed" }
        # UTF-8 without BOM: PowerShell 5.1 `Set-Content -Encoding UTF8` writes a BOM,
        # and a BOM makes the .diff file unusable by `git apply`.
        [System.IO.File]::WriteAllText($DiffOut, $diff, (New-Object System.Text.UTF8Encoding($false)))
        Ok "diff written: $DiffOut ($([math]::Round((Get-Item $DiffOut).Length / 1KB, 1)) KB)"
    }
    finally { Pop-Location }
}

# ------------------------------------------------------------ reliability ----
Step "Platform reliability check (WHEA 18 / Kernel-Power 41, last hour)"
try {
    # Id 18 alone is not enough: the TPM and Kernel-Boot providers use it too.
    $ev = @()
    $ev += Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; Id = 18; StartTime = (Get-Date).AddHours(-1) } -ErrorAction SilentlyContinue
    $ev += Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = (Get-Date).AddHours(-1) } -ErrorAction SilentlyContinue
    $rl = Join-Path $ResultsDir 'hip-reliability-check.txt'
    if ($ev) {
        $text = ($ev | ForEach-Object { "{0} Id={1} {2}: {3}" -f $_.TimeCreated, $_.Id, $_.ProviderName, ($_.Message -split "`n")[0] }) -join "`r`n"
        Set-Content -Path $rl -Value $text -Encoding UTF8
        Write-Host "    WARN hardware events in the last hour:" -ForegroundColor Yellow
        ($ev | Select-Object TimeCreated, Id, ProviderName | Format-Table -AutoSize | Out-String) | Write-Host
        Info "details: $rl"
    } else {
        Set-Content -Path $rl -Value 'no WHEA 18 / Kernel-Power 41 events in the last hour' -Encoding UTF8
        Ok 'no hardware events in the last hour'
    }
}
catch { Info "event log query failed: $($_.Exception.Message)" }

Write-Host ''
Write-Host "=== DONE: artifacts in $BinDir ===" -ForegroundColor Green
(Get-ChildItem $BinDir -Filter '*.exe' -ErrorAction SilentlyContinue |
    Select-Object Name, @{ n = 'MB'; e = { [math]::Round($_.Length / 1MB, 2) } } |
    Sort-Object Name | Format-Table -AutoSize | Out-String) | Write-Host
