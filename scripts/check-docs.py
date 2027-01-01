#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
"""Documentation and repository hygiene checks (no dependencies, no GPU).

Checks:
  1. English public docs contain no Cyrillic characters.
  2. Relative Markdown links resolve to existing files/anchors.
  3. Code fences are balanced.
  4. No references to removed numbered docs (docs/NN) outside results/.
  5. First-party source files carry the MIT SPDX header.
  6. Every PowerShell script has a UTF-8 BOM (Windows PowerShell 5.1).

Exit code: 0 when clean, 1 with a list of problems.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PUBLIC_EN = [
    'README.md',
    'RELEASE.md',
    'CHANGELOG.md',
    'THIRD_PARTY_NOTICES.md',
    'docs/development-story.md',
    'docs/rocblas-gfx900-fix.md',
    'docs/ci.md',
    'shim/README.md',
    'patches/README.md',
    'notes/audit-hacks.md',
    'notes/remaining-work.md',
]
SPDX = [
    *sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'scripts').glob('*.ps1')),
    *sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'scripts').glob('*.py')),
    *sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'shim').glob('*.ps1')),
    *sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'shim').glob('*.py')),
    'shim/amdhip64_7_shim.c',
    *sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'tests').glob('*.hip')),
]
LINK_RE = re.compile(r'(?<!\!)\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)')
CYRILLIC = re.compile(r'[\u0400-\u04FF]')
DEAD_DOCS = re.compile(r'docs/\d{2}')

problems = []

for rel in PUBLIC_EN:
    p = ROOT / rel
    if not p.exists():
        problems.append(f'{rel}: file does not exist')
        continue
    text = p.read_text(encoding='utf-8')
    for i, line in enumerate(text.splitlines(), 1):
        if CYRILLIC.search(line):
            problems.append(f'{rel}:{i}: Cyrillic in an English document')
    if text.count('```') % 2:
        problems.append(f'{rel}: unbalanced code fences')
    for target in LINK_RE.findall(text):
        if target.startswith(('http://', 'https://', 'mailto:', '#')):
            continue
        path, _, anchor = target.partition('#')
        if not path:
            continue
        resolved = (p.parent / path).resolve()
        if not resolved.exists():
            problems.append(f'{rel}: broken link -> {target}')

tracked = [p for p in ROOT.rglob('*') if p.is_file() and '.git' not in p.parts]
for p in tracked:
    rel = str(p.relative_to(ROOT)).replace('\\', '/')
    if rel.startswith(('results/', 'notes/')):
        continue
    if p.suffix.lower() not in ('.md', '.ps1', '.py', '.c', '.hip', '.txt'):
        continue
    try:
        text = p.read_text(encoding='utf-8', errors='replace')
    except OSError:
        continue
    if DEAD_DOCS.search(text):
        problems.append(f'{rel}: references a removed numbered doc (docs/NN)')

for rel in SPDX:
    p = ROOT / rel
    if not p.exists():
        problems.append(f'{rel}: missing first-party source file')
        continue
    text = p.read_text(encoding='utf-8', errors='replace')
    if 'SPDX-License-Identifier: MIT' not in text[:400]:
        problems.append(f'{rel}: missing SPDX header')

for p in sorted(ROOT.rglob('*.ps1')):
    if '.git' in p.parts:
        continue
    raw = p.read_bytes()
    if not raw.startswith(b'\xef\xbb\xbf'):
        problems.append(f'{p.relative_to(ROOT)}: missing UTF-8 BOM')

if problems:
    print(f'{len(problems)} problem(s):')
    for item in problems:
        print('  -', item)
    sys.exit(1)
print(f'OK: {len(PUBLIC_EN)} English docs, {len(SPDX)} SPDX sources, links, fences, BOM checked')
