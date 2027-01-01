# Development Story

How Vega Encore came to be — the short version, without the engineering minutiae.
Raw evidence and measurement logs live in `results/`; the agent reports are in
`notes/`.

## The starting point

The goal was straightforward: run **llama.cpp through its native HIP backend** on an
**AMD RX Vega 56 (gfx900)** under **Windows**, without WSL, and see whether that
path could beat the Vulkan backend. The card is old but perfectly capable, and
Vulkan already worked — the question was whether HIP could work too.

## The wall

The project began with the official AMD route: portable ROCm wheels for Windows.
They looked promising until the first call — the runtime either crashed or politely
reported that no ROCm-capable device existed. The documentation confirmed the
suspicion: gfx900 is not in AMD's Windows support matrix. Together with the fact
that rocBLAS ships no gfx900 kernels, this produced the first, reasonable-looking
conclusion: **HIP on this card under Windows is impossible.** That conclusion was
wrong, but it was only wrong by omission.

## The turn

The Windows driver that was already installed turned out to contain something the
ROCm wheels did not: a **HIP 5.7 runtime in `System32`**. A quick `ctypes` call
against `amdhip64.dll` returned a real device name — *Radeon RX Vega* — and a
simple `a + b` kernel compiled for gfx900 actually ran on the GPU and matched the
CPU result. The wall was not the hardware or the driver; it was the software stack
and its version assumptions.

## Building the bridge

Making llama.cpp use that runtime required three pieces, each discovered by
following an error message:

1. **An ABI shim.** llama.cpp and the ROCm libraries were built against HIP SDK 7.x
   and expected symbols the 5.7 runtime does not export. A small
   `amdhip64_7.dll` forwards everything to the driver runtime and implements the
   two missing entry points, including a careful translation of the device
   properties structure between versions.
2. **A compatible code object version.** The 5.7 runtime rejects newer code object
   versions for gfx900, so the GPU code is built with version 4.
3. **A different matrix-multiplication route.** rocBLAS had no usable gfx900
   kernels for the layout llama.cpp needs. Forcing ggml's own MMQ kernels made
   prefill work with the default batch size. Later the rocBLAS path itself was
   repaired with a monolithic Tensile catalog (see `docs/rocblas-gfx900-fix.md`);
   forced MMQ remains the default.

At that point llama.cpp ran on the GPU: the same prompts, the same answers as the
CPU build, and real throughput numbers.

## The detour worth telling

Considerable effort went into the "proper" path: generating Tensile kernels for
gfx900 so rocBLAS could be used. That work succeeded in an unexpected way — the
kernels were generated, rocBLAS accepted them, and one matrix layout worked — but
the layout llama.cpp actually calls failed inside rocBLAS. The detour produced a
complete, honest answer instead of a working rocBLAS path, and the forced-MMQ route
remained the default. A later pass found the real cause of the rocBLAS failure
(lazy Tensile packaging that rocBLAS 7.2.1 could not dispatch) and repaired it
with a monolithic catalog, which made rocBLAS prefill faster than Vulkan.

## The result

Vega Encore is a working HIP path for llama.cpp on RX Vega 56 under Windows:
correct answers, reproducible builds, and measured performance. It is not the
fastest path on this hardware — Vulkan wins on prefill, because gfx900 lacks the
dot-product and matrix instructions that modern GPUs use. The project documents
that outcome openly rather than promising more than the hardware can deliver.

## What was learned

- A vendor support matrix is not a proof of impossibility: check what the installed
  driver actually exposes before concluding that a GPU cannot work.
- Version mismatches are usually bridges, not walls — but each bridge has to be
  justified by evidence.
- It is worth measuring the "official" route fully, even when a workaround already
  works: the result is a documented boundary instead of an open question.
- Honest numbers and explicit limitations are part of the deliverable, not a
  weakness of it.

## Where to look next

- `README.md` — user-facing overview, requirements, build instructions, usage.
- `results/` — raw logs behind every number in the project.
- `notes/` — focused reports: forced-MMQ build, Tensile experiment, rocBLAS
  end-to-end attempt, QA and review notes.
- `patches/`, `shim/`, `scripts/`, `tests/` — the code and tooling.
