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
# Каждый файл проверяется по SHA256 (значения зафиксированы в таблице ниже).
# Все файлы кладутся в $VEGA_ROOT (по умолчанию N:\vega-hip) и докачиваются
# с резюмом (-C -), если загрузка была прервана.

[CmdletBinding()]
param(
    [string]$Root = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' })
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$files = @(
    @{ Url = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/rocm_sdk_core-7.2.1-py3-none-win_amd64.whl';            Out = 'downloads\rocm_sdk_core-7.2.1-py3-none-win_amd64.whl';            Size = 644793492;  Hash = 'F68989D48DF71CBFC3CB68BF705DC37C0F56E9666FEDDB59A1A0F5FF7539FE1C' },
    @{ Url = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/rocm_sdk_devel-7.2.1-py3-none-win_amd64.whl';           Out = 'downloads\rocm_sdk_devel-7.2.1-py3-none-win_amd64.whl';           Size = 232840013;  Hash = '19E6EE67E13432B7C1E8A4077DF795DCB1239546AE314700C4B4D97E5B4B8F63' },
    @{ Url = 'https://repo.radeon.com/rocm/windows/rocm-rel-7.2.1/rocm_sdk_libraries_custom-7.2.1-py3-none-win_amd64.whl'; Out = 'downloads\rocm_sdk_libraries_custom-7.2.1-py3-none-win_amd64.whl'; Size = 489964648;  Hash = 'C7FE0B0731AF8896093FF69E11496830D3CB6A4AED73E895C60B7CBDC200BE92' },
    @{ Url = 'https://github.com/ggml-org/llama.cpp/releases/download/b13805/llama-b13805-bin-win-vulkan-x64.zip';         Out = 'baseline\llama-b13805-bin-win-vulkan-x64.zip';                   Size = 31227265;   Hash = 'E1A5108F431C6AA7547F0B26A6470044854F774DBB8FC7F61AE4B87241736241' },
    @{ Url = 'https://github.com/ggml-org/llama.cpp/releases/download/b13805/llama-b13805-bin-win-rocm-10.0-x64.zip';       Out = 'baseline\llama-b13805-bin-win-rocm-10.0-x64.zip';                Size = 432287303;  Hash = '3BEBC474A5EB1004E23029D578C9B210776FF7F4C1C4D5F771879C38E148D374' },
    @{ Url = 'https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-1.5B-Instruct-Q5_K_M.gguf';  Out = 'models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf';                      Size = 1125050624; Hash = 'CF240ADC57E126E86102335F6565FB23E523B28D287C75BDB0759F064E8BB572' },
    @{ Url = 'https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q8_0.gguf'; Out = 'models\Qwen2.5-0.5B-Instruct-Q8_0.gguf'; Size = 531068480; Hash = '25130A98AA782284A7DABEA0C23245B2FD371ED47244E79D78B8EC23245FDF96' },
    @{ Url = 'https://huggingface.co/datasets/ggml-org/ci/resolve/main/wikitext-2-raw-v1.zip';                              Out = 'models\corpus\wikitext-2-raw-v1.zip';                           Size = 4710186;    Hash = 'EF7EDB566E3E2B2D31B29C1FDB0C89A4CC683597484C3DC2517919C615435A11' }
)

$curl = 'C:\Windows\System32\curl.exe'

function Test-Hash([string]$path, [string]$expected) {
    if (-not (Test-Path $path)) { return $false }
    $actual = (Get-FileHash $path -Algorithm SHA256).Hash
    return ($actual -eq $expected)
}

foreach ($f in $files) {
    $dst = Join-Path $Root $f.Out
    New-Item -ItemType Directory -Force (Split-Path $dst -Parent) | Out-Null

    if ((Test-Path $dst) -and (Get-Item $dst).Length -eq $f.Size) {
        if (Test-Hash $dst $f.Hash) {
            Write-Host "[skip] $($f.Out) ($([math]::Round($f.Size / 1MB, 1)) MB, sha256 ok)"
            continue
        }
        Write-Host "[warn] checksum mismatch, re-downloading: $($f.Out)"
        Remove-Item $dst -Force
    }

    Write-Host "[get ] $($f.Out)"
    $ok = $false
    for ($attempt = 1; $attempt -le 8; $attempt++) {
        & $curl -sSL --retry 3 --retry-delay 5 -C - -o $dst $f.Url
        $len = if (Test-Path $dst) { (Get-Item $dst).Length } else { 0 }
        if ($len -ne $f.Size) {
            Write-Host "       attempt $attempt : $([math]::Round($len / 1MB, 1)) / $([math]::Round($f.Size / 1MB, 1)) MB"
            Start-Sleep -Seconds 3
            continue
        }
        if (Test-Hash $dst $f.Hash) { $ok = $true; break }
        Write-Host "       attempt $attempt : sha256 mismatch, restarting download"
        Remove-Item $dst -Force
    }

    if (-not $ok) {
        throw "download failed or checksum mismatch: $($f.Out) (expected $($f.Size) bytes, sha256 $($f.Hash))"
    }
    Write-Host "[ok  ] $($f.Out) ($([math]::Round($f.Size / 1MB, 1)) MB, sha256 ok)"
}

Write-Host 'All dependencies downloaded and sha256-verified.'
