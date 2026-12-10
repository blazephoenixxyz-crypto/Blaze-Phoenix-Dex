#!/usr/bin/env python3
"""Static check: every mutant in mutants.py must still have EXACTLY ONE target.

WHY THIS EXISTS. On 2026-09-03 a rename inside `_assembleRouteMulti`
(`totalImpactBps` -> `gateImpactBps`) silently orphaned two pre-existing mutants.
Nothing noticed, because the session that made the rename ran only the SUBSET of
mutants it had just added. A subset run cannot see a lost target in an entry it
does not run, and a lost target is not a failing test - it is a guard that
stopped being watched, reported as `TARGET LOST` only when the full list runs.

This check costs a second, needs no compiler and no CI box, and is the thing to
run after ANY edit to src/. It answers one question: does every mutant still
point at a line that exists, exactly once?
"""
import os, sys
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
ns = {}
exec(open(".github/scripts/mutants.py").read().split("def run(")[0], ns)
# EVERY list of mutants in mutants.py, found by shape and not by name (2026-12-10): until then
# this read M only, and an entry of M_FORK that lost its line at daea9b8 was reported nowhere
# ("2178/2178"). A list added tomorrow is read the day it is added.
LISTS = {k: v for k, v in ns.items()
         if isinstance(v, list) and v and all(isinstance(m, dict) and "old" in m and "f" in m for m in v)}
assert "M" in LISTS, "mutants.py no longer defines M"
total = sum(len(v) for v in LISTS.values())
bad = []
for name, L in LISTS.items():
    for i, m in enumerate(L, 1):
        n = open(m["f"]).read().count(m["old"])
        if n != 1:
            bad.append((name, i, n, m["nome"], m["f"]))
            print(f"  {name}[{i}] {'LOST' if n == 0 else 'AMBIGUOUS (%d matches)' % n}  {m['nome']}  in {m['f']}")
lost = sum(1 for b in bad if b[2] == 0)
print(f"{total} targets in {len(LISTS)} lists ({', '.join('%s %d' % (k, len(v)) for k, v in LISTS.items())}): "
      f"{total - len(bad)} unique, {lost} lost, {len(bad) - lost} ambiguous.")
if bad:
    print(f"\n{len(bad)} of {total} mutants no longer point at a unique line.")
    print("A mutant with no target is a guard nobody is watching. Update the entry to the new text.")
    sys.exit(1)
print(f"{total}/{total} mutants still point at exactly one line.")
