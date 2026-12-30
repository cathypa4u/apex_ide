#!/usr/bin/env python3
import pathlib
import sys

src = pathlib.Path("build/apex_full_upstream_bender.flist")
dst = pathlib.Path("build/upstream_spatz_magia.flist")
if not src.exists():
    sys.exit("[WARN] build/apex_full_upstream_bender.flist not found. Run 'make flist-upstream' first.")

lines = src.read_text(encoding="utf-8").splitlines()
kept, seen = [], set()
spatz_cnt, magia_cnt = 0, 0
skip_tokens = ("/tb/", "_tb.sv", "testbench", "magia_vip.sv", "magia_fixture.sv", "cv32e40px_tracer.sv")

for line in lines:
    s = line.strip()
    if not s or s in seen:
        continue
    if s.startswith("+incdir+") or s.startswith("+define+"):
        seen.add(s)
        kept.append(s)
    elif ".bender/git/checkouts/" in s and not any(tok in s for tok in skip_tokens):
        seen.add(s)
        kept.append(s)
        if "/spatz-" in s:
            spatz_cnt += 1
        if "/magia-" in s:
            magia_cnt += 1

dst.write_text("\n".join(kept) + "\n", encoding="utf-8")
print(f"[OK] Wrote {dst}: {len(kept)} entries (spatz={spatz_cnt}, magia={magia_cnt})")
