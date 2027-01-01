// SPDX-License-Identifier: MIT
// Copyright (c) 2027 Vega Encore contributors
// add_arrays.hip — простейшее ядро для проверки bring-up: c = a + b.
//
// Компиляция (driver HIP 5.7 runtime + HIP SDK 7.2.1 clang, gfx900):
//   . scripts\env.ps1
//   clang++ -x hip --offload-arch=gfx900 --hip-path=$env:ROCM_PATH -I"$env:ROCM_PATH\include" `
//           tests\add_arrays.hip -o add_arrays.exe -L<dir-with-sys-import-lib> -lamdhip64
// где <dir-with-sys-import-lib> содержит amdhip64.lib, сгенерированный из
// C:\Windows\System32\amdhip64.dll (см. docs/11-diary.md, запись 6). Без него линковка
// с 7.x-заголовками требует символов R0600, которых в driver-рантайме 5.7 нет.
//
// ВАЖНО: hipGetDeviceProperties не вызываем — в заголовках 7.x он маппится на
// hipGetDevicePropertiesR0600, отсутствующий в 5.7-рантайме. Используем
// hipDeviceGetName (экспортируется в 5.7 как есть).
#include <hip/hip_runtime.h>
#include <cstdio>
#include <cstdlib>
#include <cmath>

__global__ void add_kernel(const float* a, const float* b, float* c, int n) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) c[i] = a[i] + b[i];
}

#define HIP_CHECK(call) do { \
    hipError_t e = (call); \
    if (e != hipSuccess) { \
        printf("HIP ERROR %s:%d: %s (%d)\n", __FILE__, __LINE__, hipGetErrorString(e), (int)e); \
        return 1; \
    } \
} while (0)

int main() {
    const int n = 1024;
    const size_t bytes = n * sizeof(float);

    int devCount = 0;
    HIP_CHECK(hipGetDeviceCount(&devCount));
    printf("hipGetDeviceCount -> %d\n", devCount);
    if (devCount == 0) { printf("RESULT: FAIL (0 devices)\n"); return 1; }
    HIP_CHECK(hipSetDevice(0));

    char name[256] = {0};
    HIP_CHECK(hipDeviceGetName(name, sizeof(name), 0));
    printf("device: %s\n", name);

    float* a = (float*)malloc(bytes);
    float* b = (float*)malloc(bytes);
    float* c = (float*)malloc(bytes);
    float* got = (float*)malloc(bytes);
    for (int i = 0; i < n; ++i) { a[i] = (float)i * 0.5f; b[i] = (float)(n - i) * 0.25f; }

    float *da = nullptr, *db = nullptr, *dc = nullptr;
    HIP_CHECK(hipMalloc(&da, bytes));
    HIP_CHECK(hipMalloc(&db, bytes));
    HIP_CHECK(hipMalloc(&dc, bytes));
    HIP_CHECK(hipMemcpy(da, a, bytes, hipMemcpyHostToDevice));
    HIP_CHECK(hipMemcpy(db, b, bytes, hipMemcpyHostToDevice));

    add_kernel<<<(n + 255) / 256, 256>>>(da, db, dc, n);
    HIP_CHECK(hipGetLastError());
    HIP_CHECK(hipDeviceSynchronize());
    HIP_CHECK(hipMemcpy(got, dc, bytes, hipMemcpyDeviceToHost));

    int bad = 0;
    for (int i = 0; i < n; ++i) {
        float want = a[i] + b[i];
        if (std::fabs(got[i] - want) > 1e-6f) { if (bad < 3) printf("mismatch i=%d got=%f want=%f\n", i, got[i], want); ++bad; }
    }
    printf("RESULT: %s (%d/%d mismatches)\n", bad == 0 ? "OK" : "FAIL", bad, n);

    hipFree(da); hipFree(db); hipFree(dc);
    free(a); free(b); free(c); free(got);
    return bad == 0 ? 0 : 2;
}
