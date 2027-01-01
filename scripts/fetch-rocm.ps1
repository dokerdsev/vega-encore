# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# fetch-rocm.ps1 — портативная (без прав администратора) установка ROCm/HIP SDK для Windows.
#
# Скачивает Python-wheels `rocm_sdk_*` с repo.radeon.com и распаковывает их как zip
# в указанный каталог. Ничего не устанавливает в систему, не трогает реестр и PATH
# текущей сессии (PATH выставляет env.ps1).
#
# Использование:
#   powershell -ExecutionPolicy Bypass -File .\scripts\fetch-rocm.ps1 -Version 7.2.1
#   powershell -ExecutionPolicy Bypass -File .\scripts\fetch-rocm.ps1 -Version 7.1.1 -Destination N:\vega-hip\rocm-7.1.1
#   powershell -ExecutionPolicy Bypass -File .\scripts\fetch-rocm.ps1 -Version 7.2.1 -Components core
#   powershell -ExecutionPolicy Bypass -File .\scripts\fetch-rocm.ps1 -Version 6.4.4 -TorchPreview
#
# Идемпотентность: если в <Destination>\_rocm_sdk_core\bin уже лежит amdhip64*.dll,
# распаковка пропускается (перезаписать — -Force). Скачанные wheels кэшируются в
# <Root>\downloads\rocm-<Version>\ и докачиваются с резюмом (-C -).
#
# ВАЖНО про 6.4.4: официальных SDK-wheels (rocm_sdk_core/devel/libraries_custom)
# для 6.4.4 на repo.radeon.com НЕТ — каталог rocm-rel-6.4.4/ содержит только
# PyTorch-preview (torch/torchaudio/torchvision). Для 6.4.4 доступен только
# `-TorchPreview`: wheel torch-2.8.0a0+gitfc14c65 (HIP 6.4.50101), из которого
# берутся rocBLAS/hipBLAS/rocSOLVER/MIOpen, но НЕ сам HIP runtime (amdhip64_*.dll
# в wheel не входит — PyTorch на Windows использует runtime из установленного HIP SDK).

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Version,

    [string]$Destination,

    [ValidateSet('core', 'devel', 'libraries_custom')]
    [string[]]$Components = @('core', 'libraries_custom'),

    [string]$Root = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),

    # Скачать PyTorch-preview wheel (единственный артефакт, доступный для 6.4.4).
    [switch]$TorchPreview,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
$tar = Join-Path $env:SystemRoot 'System32\tar.exe'

# --- Манифест известных версий -------------------------------------------------
# Size используется для проверки целостности после докачки.
$manifest = @{
    '7.2.1' = @{
        Base = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/'
        Files = @{
            core             = @{ Name = 'rocm_sdk_core-7.2.1-py3-none-win_amd64.whl';             Size = 644793492 }
            devel            = @{ Name = 'rocm_sdk_devel-7.2.1-py3-none-win_amd64.whl';            Size = 232840013 }
            libraries_custom = @{ Name = 'rocm_sdk_libraries_custom-7.2.1-py3-none-win_amd64.whl'; Size = 489964648 }
        }
    }
    '7.2' = @{
        Base = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2/'
        Files = @{
            core             = @{ Name = 'rocm_sdk_core-7.2.0.dev0-py3-none-win_amd64.whl';             Size = 636833391 }
            devel            = @{ Name = 'rocm_sdk_devel-7.2.0.dev0-py3-none-win_amd64.whl';            Size = 0 }
            libraries_custom = @{ Name = 'rocm_sdk_libraries_custom-7.2.0.dev0-py3-none-win_amd64.whl'; Size = 0 }
        }
    }
    '7.1.1' = @{
        Base = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.1.1/'
        Files = @{
            core             = @{ Name = 'rocm_sdk_core-0.1.dev0-py3-none-win_amd64.whl';             Size = 628340067 }
            devel            = @{ Name = 'rocm_sdk_devel-0.1.dev0-py3-none-win_amd64.whl';            Size = 2471548454 }
            libraries_custom = @{ Name = 'rocm_sdk_libraries_custom-0.1.dev0-py3-none-win_amd64.whl'; Size = 361039306 }
        }
    }
    '6.4.4' = @{
        Base = 'https://repo.radeon.com/rocm/windows/rocm-rel-6.4.4/'
        Files = @{}   # SDK-wheels отсутствуют, см. -TorchPreview
        Torch = @{
            Name = 'torch-2.8.0a0+gitfc14c65-cp312-cp312-win_amd64.whl'
            Size = 781653850
            Url  = 'https://repo.radeon.com/rocm/windows/rocm-rel-6.4.4/torch-2.8.0a0%2Bgitfc14c65-cp312-cp312-win_amd64.whl'
        }
    }
}

if (-not $Destination) { $Destination = Join-Path $Root "rocm-$Version" }
$Destination = [System.IO.Path]::GetFullPath($Destination)
$downloadDir = Join-Path $Root "downloads\rocm-$Version"

function Get-File([string]$Url, [string]$OutFile, [int64]$Size) {
    New-Item -ItemType Directory -Force (Split-Path $OutFile -Parent) | Out-Null
    if ((Test-Path $OutFile) -and $Size -gt 0 -and (Get-Item $OutFile).Length -eq $Size) {
        Write-Host "[skip] $(Split-Path $OutFile -Leaf) ($([math]::Round($Size / 1MB, 1)) MB)"
        return
    }
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        Write-Host "[get ] $(Split-Path $OutFile -Leaf) (attempt $attempt)"
        & $curl -sSL --retry 3 --retry-delay 5 -C - -o $OutFile $Url
        $len = if (Test-Path $OutFile) { (Get-Item $OutFile).Length } else { 0 }
        if ($Size -le 0 -or $len -eq $Size) {
            Write-Host "[ok  ] $(Split-Path $OutFile -Leaf) ($([math]::Round($len / 1MB, 1)) MB)"
            return
        }
        Write-Host "       $([math]::Round($len / 1MB, 1)) / $([math]::Round($Size / 1MB, 1)) MB"
        Start-Sleep -Seconds 3
    }
    throw "download failed: $OutFile ($len != $Size)"
}

function Expand-Wheel([string]$Wheel, [string]$Dest) {
    New-Item -ItemType Directory -Force $Dest | Out-Null
    Write-Host "[unzp] $(Split-Path $Wheel -Leaf) -> $Dest"
    if (Test-Path $tar) {
        & $tar -xf $Wheel -C $Dest
        if ($LASTEXITCODE -ne 0) { throw "tar failed for $Wheel (exit $LASTEXITCODE)" }
    } else {
        # wheel — это zip; Expand-Archive требует расширение .zip
        $tmpZip = [System.IO.Path]::ChangeExtension($Wheel, '.zip')
        Copy-Item $Wheel $tmpZip -Force
        try { Expand-Archive -Path $tmpZip -DestinationPath $Dest -Force }
        finally { Remove-Item $tmpZip -Force -ErrorAction SilentlyContinue }
    }
}

function Test-HipRuntime([string]$Dest) {
    $candidates = @(
        (Join-Path $Dest '_rocm_sdk_core\bin'),
        (Join-Path $Dest 'rocm_sdk_core\bin'),
        (Join-Path $Dest 'bin')
    )
    foreach ($c in $candidates) {
        if (-not (Test-Path $c)) { continue }
        $dll = Get-ChildItem $c -Filter 'amdhip64*.dll' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($dll) { return $dll.FullName }
    }
    return $null
}

# --- Основной сценарий --------------------------------------------------------
Write-Host "ROCm version : $Version"
Write-Host "Destination  : $Destination"
Write-Host "Downloads    : $downloadDir"
Write-Host ''

if (-not $manifest.ContainsKey($Version)) {
    throw "Неизвестная версия '$Version'. Известны: $($manifest.Keys -join ', '). " +
          "Проверить доступные версии: https://repo.radeon.com/rocm/windows/"
}

$entry = $manifest[$Version]

if ($TorchPreview) {
    if (-not $entry.Torch) { throw "Для версии $Version нет PyTorch-preview wheel в манифесте." }
    $out = Join-Path $downloadDir $entry.Torch.Name
    Get-File -Url $entry.Torch.Url -OutFile $out -Size $entry.Torch.Size
    Expand-Wheel -Wheel $out -Dest $Destination
    Write-Host ''
    Write-Host 'Готово (PyTorch-preview). В каталоге: rocBLAS/hipBLAS/rocSOLVER/MIOpen.'
    Write-Host 'ВНИМАНИЕ: amdhip64*.dll в этот wheel НЕ входит — HIP runtime для 6.4.4'
    Write-Host '          официально доступен только через установщик HIP SDK (нужны права администратора).'
    exit 0
}

$selected = $Components | Where-Object { $entry.Files.ContainsKey($_) }
if (-not $selected) {
    $msg = "Для ROCm $Version на repo.radeon.com НЕТ SDK-wheels (rocm_sdk_core/devel/libraries_custom).`n" +
           "Каталог $($entry.Base) содержит только PyTorch-preview (torch/torchaudio/torchvision).`n" +
           "Варианты:`n" +
           "  * -TorchPreview  — скачать torch-wheel (rocBLAS/hipBLAS без HIP runtime);`n" +
           "  * -Version 7.1.1 — ближайшая версия с полноценными SDK-wheels;`n" +
           "  * установщик HIP SDK для Windows — требует прав администратора."
    throw $msg
}

foreach ($c in $selected) {
    $f = $entry.Files[$c]
    $out = Join-Path $downloadDir $f.Name
    Get-File -Url ($entry.Base + $f.Name) -OutFile $out -Size $f.Size
}

$hipDll = Test-HipRuntime $Destination
if ($hipDll -and -not $Force) {
    Write-Host ''
    Write-Host "[skip] HIP runtime уже распакован: $hipDll"
} else {
    foreach ($c in $selected) {
        $f = $entry.Files[$c]
        Expand-Wheel -Wheel (Join-Path $downloadDir $f.Name) -Dest $Destination
    }
    $hipDll = Test-HipRuntime $Destination
}

Write-Host ''
if (-not $hipDll) {
    throw "После распаковки не найден amdhip64*.dll в $Destination — проверьте состав wheels."
}
$dllInfo = Get-Item $hipDll
Write-Host "OK: HIP runtime = $($dllInfo.FullName)"
Write-Host "    размер      = $([math]::Round($dllInfo.Length / 1MB, 1)) MB"
Write-Host "    file version= $($dllInfo.VersionInfo.FileVersion)"
Write-Host ''
Write-Host 'Дальше: . .\scripts\env.ps1   (подхватит самый свежий rocm-* по имени каталога)'
Write-Host '        python .\scripts\hip_probe.py <bin>'
