# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
"""hip_probe.py — минимальная проверка HIP runtime без компилятора.

Загружает amdhip64_7.dll из портативного ROCm SDK и отвечает на вопросы:
  * инициализируется ли runtime на этой машине;
  * сколько устройств видит;
  * какое у устройства имя и gcnArchName (ожидается gfx900).

Не требует MSVC/hipcc. Запуск:
    python scripts/hip_probe.py [<путь к bin ROCm>]
"""
import ctypes
import os
import sys

DEFAULT_BIN = r"N:\vega-hip\rocm-7.2.1\_rocm_sdk_core\bin"


def main() -> int:
    bin_dir = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_BIN
    if not os.path.isdir(bin_dir):
        print(f"FAIL: no such dir: {bin_dir}")
        return 2
    os.add_dll_directory(bin_dir)
    os.environ["PATH"] = bin_dir + os.pathsep + os.environ.get("PATH", "")

    for name in ("amdhip64_7.dll", "amdhip64.dll"):
        try:
            hip = ctypes.CDLL(os.path.join(bin_dir, name))
            print(f"loaded: {name}")
            break
        except OSError as exc:
            print(f"cannot load {name}: {exc}")
    else:
        return 2

    hip.hipInit.argtypes = [ctypes.c_uint]
    hip.hipInit.restype = ctypes.c_int
    hip.hipGetDeviceCount.argtypes = [ctypes.POINTER(ctypes.c_int)]
    hip.hipGetDeviceCount.restype = ctypes.c_int
    hip.hipGetErrorString.argtypes = [ctypes.c_int]
    hip.hipGetErrorString.restype = ctypes.c_char_p

    err = hip.hipInit(0)
    print(f"hipInit(0) -> {err} {hip.hipGetErrorString(err).decode() if err else 'hipSuccess'}")
    if err != 0:
        return 1

    count = ctypes.c_int(0)
    err = hip.hipGetDeviceCount(ctypes.byref(count))
    print(f"hipGetDeviceCount -> {err} {hip.hipGetErrorString(err).decode() if err else 'hipSuccess'}, count={count.value}")
    if err != 0 or count.value == 0:
        return 1

    hip.hipGetDeviceProperties.argtypes = [ctypes.c_void_p, ctypes.c_int]
    hip.hipGetDeviceProperties.restype = ctypes.c_int
    buf = ctypes.create_string_buffer(4096)
    err = hip.hipGetDeviceProperties(buf, 0)
    print(f"hipGetDeviceProperties(0) -> {err} {hip.hipGetErrorString(err).decode() if err else 'hipSuccess'}")
    if err != 0:
        return 1

    raw = bytes(buf)
    name = raw[:256].split(b"\x00", 1)[0].decode(errors="replace")
    print(f"device name: {name!r}")
    idx = raw.find(b"gfx")
    arch = raw[idx:raw.find(b"\x00", idx)].decode(errors="replace") if idx >= 0 else "<not found>"
    print(f"gcnArchName: {arch!r}")

    # totalGlobalMem: ищем в сыром буфере не будем — печатаем attribute 0x1f? нет,
    # надёжнее через hipDeviceGetAttribute(hipDeviceAttributeGcnArchName) не портируемо;
    # достаточно gcnArchName.
    return 0 if arch.startswith("gfx900") else 3


if __name__ == "__main__":
    sys.exit(main())
