# Remaining work — execution plan

Status: in progress (autonomous pass, target ~40 minutes). No release is cut in this
pass; everything lands as commits on `main`.

Rules for this pass: no new dependencies, no release/tag changes, every claim must be
backed by a committed log or a runnable check, and the working tree must stay green
(`scripts/check-docs.py` + `scripts/run-tests.ps1`).

| # | Item | Deliverable | Done when |
|---|---|---|---|
| 1 | M2 tests | `tests/expected/qwen2-0.5b-iq1s-hello.txt`, `scripts/run-tests.ps1` (Q8_0, IQ1_S, FA on/off, ubatch 512), `scripts/check-docs.py`, `.github/workflows/ci.yml` | both checks pass locally |
| 2 | M6 language | English `shim/README.md` and `patches/README.md` | no Cyrillic in either file |
| 3 | M4/M5 config | `scripts/env.ps1` accepts `VEGA_MSVC_ROOT` / `VEGA_WINSDK_ROOT`; `build-tensile-monolithic.ps1` reuses them, SDK version validated | script parses, defaults unchanged |
| 4 | M7 notes | corrupted `notes/release-qa-report.md` / `notes/release-review.md` cleaned | no "the removed engineering notes" |
| 5 | M10 deps | SHA256 pins and verification in `scripts/fetch-deps.ps1` | hashes match local downloads |
| 6 | L1/L4 cleanup | `--no-offload-compress` wording; host crash data removed from `results/hip-probe-7.2.1.txt` | no unrelated host logs |

See also: automated GPU CI is now wired (`.github/workflows/tests.yml`, self-hosted Windows runner, see `docs/ci.md`) and F16 ubatch behaviour is recorded (`results/f16-*`). Still out of scope: BF16/IQ1_M recordings (models absent), old log encodings. Original wording: automated GPU CI (needs a
self-hosted runner), F16/BF16/IQ1_M `-ub 8` recordings (models not available), and
log-encoding cleanup for old captures.
