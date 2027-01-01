# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# fetch-deps.ps1 — скачивание всего, что нужно для проекта, без прав администратора.
#
# Что качает:
#   * ROCm/HIP SDK для Windows (wheels rocm_sdk_core / rocm_sdk_devel / rocm_sdk_libraries_custom);
#   * официальные сборки llama.cpp (Vulkan = Baseline 2, ROCm = Baseline 1);
#   * модели Qwen2.5-1.5B-Instruct Q5_K_M и Qwen2.5-0.5B-Instruct Q8_0 (smoke-тест)
#     и тестовый корпус wikitext-2.
#
# Все файлы кладутся в $VEGA_ROOT (по умолчанию N:\vega-hip) и докачиваются
# с резюмом (-C -), если загрузка была прервана.

[CmdletBinding()]
param(
    [string]$Root = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' })
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$files = @(
    @{ Url = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/rocm_sdk_core-7.2.1-py3-none-win_amd64.whl';            Out = 'downloads\rocm_sdk_core-7.2.1-py3-none-win_amd64.whl';            Size = 644793492 },
    @{ Url = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/rocm_sdk_devel-7.2.1-py3-none-win_amd64.whl';           Out = 'downloads\rocm_sdk_devel-7.2.1-py3-none-win_amd64.whl';           Size = 232840013 },
    @{ Url = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/rocm_sdk_libraries_custom-7.2.1-py3-none-win_amd64.whl'; Out = 'downloads\rocm_sdk_libraries_custom-7.2.1-py3-none-win_amd64.whl'; Size = 489964648 },
    @{ Url = 'https://github.com/ggml-org/llama.cpp/releases/download/b13805/llama-b13805-bin-win-vulkan-x64.zip';         Out = 'baseline\llama-b13805-bin-win-vulkan-x64.zip';                   Size = 31227265 },
    @{ Url = 'https://github.com/ggml-org/llama.cpp/releases/download/b13805/llama-b13805-bin-win-rocm-10.0-x64.zip';       Out = 'baseline\llama-b13805-bin-win-rocm-10.0-x64.zip';                Size = 432287303 },
    @{ Url = 'https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-1.5B-Instruct-Q5_K_M.gguf';  Out = 'models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf';                      Size = 1125050624 },
    @{ Url = 'https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q8_0.gguf'; Out = 'models\Qwen2.5-0.5B-Instruct-Q8_0.gguf'; Size = 531068480 },
    @{ Url = 'https://huggingface.co/datasets/ggml-org/ci/resolve/main/wikitext-2-raw-v1.zip';                              Out = 'models\corpus\wikitext-2-raw-v1.zip';                           Size = 4710186 }
)

$curl = 'C:\Windows\System32\curl.exe'

foreach ($f in $files) {
    $dst = Join-Path $Root $f.Out
    New-Item -ItemType Directory -Force (Split-Path $dst -Parent) | Out-Null

    if ((Test-Path $dst) -and (Get-Item $dst).Length -eq $f.Size) {
        Write-Host "[skip] $($f.Out) ($([math]::Round($f.Size / 1MB, 1)) MB)"
        continue
    }

    Write-Host "[get ] $($f.Out)"
    for ($attempt = 1; $attempt -le 8; $attempt++) {
        & $curl -sSL --retry 3 --retry-delay 5 -C - -o $dst $f.Url
        $len = if (Test-Path $dst) { (Get-Item $dst).Length } else { 0 }
        if ($len -eq $f.Size) { break }
        Write-Host "       attempt $attempt : $([math]::Round($len / 1MB, 1)) / $([math]::Round($f.Size / 1MB, 1)) MB"
        Start-Sleep -Seconds 3
    }

    $len = if (Test-Path $dst) { (Get-Item $dst).Length } else { 0 }
    if ($len -ne $f.Size) {
        throw "download failed: $($f.Out) ($len != $($f.Size))"
    }
    Write-Host "[ok  ] $($f.Out) ($([math]::Round($len / 1MB, 1)) MB)"
}

Write-Host 'All dependencies downloaded.'
