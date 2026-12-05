#!/usr/bin/env python3
"""路径命名审计的聚合报告：冗余度分布、按目录族的共享 token、候选清单。"""
import argparse
import collections
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from path_audit import analyze  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=".")
    ap.add_argument("--min-family", type=int, default=2)
    args = ap.parse_args()
    root = Path(args.root).resolve()
    files, dirs, services = analyze(root, False)
    bands = collections.Counter()
    for f in files:
        r = f["redundancy"]
        bands["0" if r == 0 else "0<r<0.5" if r < 0.5 else "0.5<=r<1" if r < 1 else "r>=1"] += 1
    print("== BANDS ==")
    for k in ("0", "0<r<0.5", "0.5<=r<1", "r>=1"):
        print(f"  {k:>10}: {bands.get(k, 0)}")
    print(f"  total: {len(files)} files, {len(dirs)} dirs")
    fam = collections.defaultdict(list)
    for f in files:
        fam[f["path"].rsplit("/", 1)[0]].append(f)
    print("== FAMILIES (shared stem token in >=60% of files) ==")
    rows = []
    for d, fs in fam.items():
        if len(fs) < args.min_family:
            continue
        tokcount = collections.Counter()
        for f in fs:
            for t in set(f["stem_tokens"]):
                tokcount[t] += 1
        shared = sorted(t for t, c in tokcount.items() if c >= max(2, int(len(fs) * 0.6)))
        rows.append((d, len(fs), shared, sum(f["ref_sites"] for f in fs), sum(f["stem_len"] for f in fs)))
    for d, n, shared, refs, chars in sorted(rows, key=lambda r: -r[1]):
        print(f"  files={n:<3} refs={refs:<4} stemchars={chars:<5} {d}  shared={shared}")
    print("== TOP 40 REDUNDANT ==")
    for f in sorted(files, key=lambda f: (-f["redundancy"], -f["ref_sites"]))[:40]:
        print(f'  r={f["redundancy"]:<5} refs={f["ref_sites"]:<3} {f["path"]}  stem={f["stem_tokens"]} parent={f["parent_expressed"]} dup={f["dup_tokens"]}')
    print("== DIRS BY REDUNDANCY ==")
    for d in sorted(dirs, key=lambda d: (-d["redundancy"], -d["child_files"]))[:25]:
        print(f'  r={d["redundancy"]:<5} files={d["child_files"]:<3} {d["path"]}  tokens={d["tokens"]} dup={d["dup_tokens"]}')
    return 0


if __name__ == "__main__":
    sys.exit(main())
