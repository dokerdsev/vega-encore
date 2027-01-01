# Release QA — v1.0.0 (historical summary)

Condensed English summary of the QA pass performed by a subagent before the release.
The original run was on the same machine and driver as development (not an
independent team, not another computer). The detailed run logs remain under
`results/`.

**Verdict at the time:** not ready to publish as-is. Functionality was confirmed
(kernel, llama.cpp, FlashAttention, VRAM, server, CPU-identical answers), but the
package had contradictory documentation and a stale release archive.

Blockers and resolution:

| # | Blocker | Status |
|---|---|---|
| B1 | Contradictory claims about HIP/gfx900 in engineering notes | Fixed before v1.0.0 (notes were later condensed into `docs/development-story.md`) |
| B2 | README quick start did not cover starting the HIP stack | Fixed: README now has Build from source and Quick start |
| B3 | Release archive built before the final commit | Fixed: archive rebuilt from the tagged commit and checked against `git ls-files` |
| B4 | Documentation rename not finished (`docs/13` vs `docs/12`) | Fixed: engineering notes were later replaced by a single development story |
| B7 | Shim README referenced files not shipped | Fixed: `gen_shim.py`, bundled HIP headers, and `shim/README.md` are in the repository |

Security/privacy: the report originally contained machine-specific paths; they are
redacted. See `notes/audit-hacks.md` for the later audit and `RELEASE.md` for the
release statement.
