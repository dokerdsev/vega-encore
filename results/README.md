# Raw measurement logs

Everything in this directory is raw output captured from the tools (llama-bench,
llama-cli, hip-probe, rocBLAS probes). Files are kept as evidence for the numbers
quoted in `README.md`, `RELEASE.md` and `docs/`.

Naming:

- `hip-*.txt` — the forced-MMQ HIP build (reference configuration).
- `hip-tuned-*.txt`, `hip-mmq-*.txt`, `vulkan-*.txt` — the three stacks in the
  benchmark tables, all captured with `-p 512 -n 128 -r 3 -ngl 99 -t 2`.
- `vulkan-*.txt` — the official Vulkan build (Baseline 2).
- `cpu-*.txt` — the CPU build (Baseline 0), used for CPU-reference answers.
- `rocblas-*.txt`, `tensile-*.txt` — rocBLAS/Tensile experiments (see
  `docs/rocblas-gfx900-fix.md`).
- `test-*.txt` — logs written by `scripts/run-tests.ps1` on the local machine.

Notes for readers:

- Older captures (`hip-bench-57-*.txt`, `hip-llamacpp-answer-57.txt`) were taken
  from Windows PowerShell 5.1 before output encoding was fixed in the capture
  helpers, so they contain mojibake and `NativeCommandError` banners. The numeric
  rows inside are still valid; the text decoration is not.
- A few historical files are intentionally empty or short: they document runs
  where the HIP runtime refused the device (for example the 7.2.1 wheel probe),
  and the failure is the result.
- Machine-specific paths in older logs are the author's layout (`N:\vega-hip`);
  on other machines the values stay the same but the paths differ.
