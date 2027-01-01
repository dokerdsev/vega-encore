# CI setup

The repository has two layers of checks:

1. **`docs` workflow** (`.github/workflows/ci.yml`) — runs on GitHub-hosted Ubuntu
   runners for every push to `main` and every pull request. It executes
   `python3 scripts/check-docs.py`: English-doc hygiene (no Cyrillic), Markdown
   links, balanced code fences, no references to removed docs, SPDX headers, and
   UTF-8 BOM on PowerShell scripts. No GPU is needed.

2. **`tests` workflow** (`.github/workflows/tests.yml`) — runs the real GPU stack
   (`scripts/run-tests.ps1`: Q8_0 and IQ1_S CPU-reference smokes, ubatch 512 with
   FlashAttention auto, `-fa off -ub 8`). This needs a **self-hosted Windows
   runner** with a gfx900 GPU, the driver HIP 5.7 runtime and a prepared
   `VEGA_ROOT`; it is started manually via *Run workflow* (`workflow_dispatch`) or
   by a push with the `gpu` label on the PR.

## Self-hosted runner (one-time setup)

1. On the machine with the Vega GPU: GitHub → repository → *Settings → Actions →
   Runners → New self-hosted runner* → Windows/x64, then run the shown
   `config.cmd` with labels `self-hosted,windows,gpu` and
   `--work V:\actions-runner`.
2. Prepare the stack once (same steps as README, Build from source):
   `scripts/fetch-deps.ps1`, `shim/build-shim.ps1`,
   `scripts/build-gfx900-mmq.ps1`.
3. Make sure the runner service runs as a user that can see the GPU (the default
   service account can; a custom service account may need to be added to the
   *Performance Log Users* group).
4. Optional: set a repository variable `VEGA_ROOT` (e.g. `N:\vega-hip`) — the
   workflow passes it to the test script through the environment.

## Local equivalent

```powershell
python scripts/check-docs.py
powershell -ExecutionPolicy Bypass -File scripts/run-tests.ps1 -VegaRoot N:\vega-hip
```

Both commands return exit code 0 on success and print a summary; the GPU tests
write their raw logs to `results/`.
