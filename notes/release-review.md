# Review of the release fixes (historical summary)

Condensed English summary of the second review pass, which checked the changes made
after the QA report. Findings were documentation-level; no functional defect was
found.

| # | Finding | Status |
|---|---|---|
| 1 | Shipped QA report still said "not ready" and called the archive stale | Fixed: QA report rewritten as a historical summary with resolutions |
| 2 | Documented `git apply` command failed (`can't open patch`) | Fixed: absolute patch path documented |
| 3 | `docs/06`, `docs/08` quoted the old diagnostics hint and "18 insertions" | Fixed before the notes were replaced (current hint: 19 insertions, shim wording) |
| 4 | Build-from-scratch steps lacked a clone destination and the smoke model | Fixed: `$VEGA_ROOT\src\llama.cpp` documented; `fetch-deps.ps1` downloads the Q8_0 0.5B model |
| 5 | `RELEASE.md` "How to verify" missed `ExecutionPolicy` and `VEGA_ROOT` | Fixed |

Checked and passing: the patch applies to a clean v1.2.0 (19 insertions), the smoke
test compares GPU text with the CPU reference and exits 1 on mismatch, `e7dc1b7` is
explained in the public docs, and the archive checksum matches.
