# Third-Party Notices — Vega Encore

This repository contains our own code (MIT, see `LICENSE`) plus material derived
from or intended for use with third-party projects. Their licenses are reproduced
below.

No binaries of AMD (ROCm/HIP/rocBLAS), llama.cpp or any other third party are
redistributed in this repository or in the release archive. The only third-party
text files bundled here are the two HIP headers used as **build inputs** for
`shim/gen_shim.py` (both MIT, see §1). Generated Tensile kernel libraries
(`N:\vega-hip\tensile-gfx900\...`) are build outputs of this project and are not
part of the release archive.

## 1. HIP headers (bundled as build inputs)

Files:
- `shim/headers/hip_runtime_api_rocm-5.7.1.h` — from ROCm/HIP, tag `rocm-5.7.1`
  (https://github.com/ROCm/HIP).
- `shim/headers/hip_runtime_api_rocm-7.2.1.h` — from ROCm/HIP, tag `rocm-7.2.1`.

`amdhip64_7_shim.c` embeds structure definitions copied verbatim from these
headers (with type names renamed to avoid collisions). Copyright and license
notice of the headers:

```
Copyright (c) 2015 - 2023 Advanced Micro Devices, Inc. All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## 2. llama.cpp (patch target)

`patches/0001-hip-gfx900-diagnostics.patch` applies to llama.cpp v1.2.0
(commit `7b923e6`, https://github.com/ggml-org/llama.cpp). The patch itself is
our work, but it modifies llama.cpp sources; llama.cpp is distributed under the
MIT License:

```
Copyright (c) 2023-2024 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## 3. ROCm / rocBLAS / Tensile (referenced, not redistributed)

The Tensile kernel-generation pipeline described in `notes/tensile-gfx900-report.md` and implemented in
`scripts/build-rocblas-gfx900.ps1` uses sources from ROCm, rocBLAS and Tensile
(https://github.com/ROCm), which are distributed under the MIT License
(Copyright (c) 2016-2025 Advanced Micro Devices, Inc.). Generated kernel
libraries produced by that pipeline are not included in this repository.

## 4. Microsoft Visual C++ / Windows SDK

Build toolchain components are not redistributed. Their use is governed by the
Microsoft license terms.
