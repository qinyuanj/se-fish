#!/usr/bin/env python3
"""路径命名审计：三端目录与 lua 文件的 token 冗余度量、引用计数、历史改名清单。

用法（仓库根或任一 worktree）：
  python tools/naming/path_audit.py --json out.json
  python tools/naming/path_audit.py --table          # 打印冗余度降序表
  python tools/naming/path_audit.py --metrics        # 只打 U1/G1/E1/P1 指标

口径：
  - 作用域：client/ common/ server/ 下的 *.lua；--include-packages 才把 */packages/ 计入。
    server/_trigger/ 恒排除（门禁与命名口径一致）。
  - token：目录名与 stem 按 _ 切分、小写；粗略单复数归一（尾部 s/es 归并，fish/fishes 归 fish）。
  - 父目录已表达 token 数：stem 的 token 里，在本文件所有祖先目录名 token 集合中出现过的个数。
  - 路径内重复 token 数：整条路径（目录 + stem）的 token 里，出现次数 > 1 的 token 种数。
  - 引用计数：把 realm 相对路径转成 require 命名空间（. 连接），统计全仓 .lua 里的出现处数与被引用的文件数。
"""
import argparse
import collections
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REALMS = ("client", "common", "server")
SKIP_DIR_NAMES = {"packages", "_trigger"}
SCAN_ROOTS = ("client", "common", "server", "tests", "tools")
# ADR-0033 点名的内置全局名。新增保留名之前先在编辑器里实测重名告警。
SE_RESERVED_CORE = {"World", "MapData", "Game", "Camps"}

def repo_root() -> Path:
    here = Path(__file__).resolve()
    for parent in here.parents:
        if (parent / "tools" / "deploy_plan.lua").is_file():
            return parent
    return Path.cwd()


def norm_token(tok: str) -> str:
    t = tok.lower()
    if len(t) > 3 and t.endswith("ies"):
        return t[:-3] + "y"
    if len(t) > 3 and t.endswith("es") and not t.endswith("ses"):
        return t[:-2]
    if len(t) > 2 and t.endswith("s") and not t.endswith("ss"):
        return t[:-1]
    return t


def tokens(name: str):
    stem = name[:-4] if name.endswith(".lua") else name
    return [norm_token(p) for p in re.split(r"[_]+", stem) if p]


def iter_sources(root: Path, include_packages: bool):
    """产出 (relpath, realm) —— 三端作用域内的 lua 文件。"""
    for realm in REALMS:
        base = root / realm
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if not (d in SKIP_DIR_NAMES and not include_packages))
            for fn in sorted(filenames):
                if not fn.endswith(".lua"):
                    continue
                p = Path(dirpath) / fn
                yield p.relative_to(root).as_posix(), realm


def iter_dirs(root: Path, include_packages: bool):
    for realm in REALMS:
        base = root / realm
        if not base.is_dir():
            continue
        for dirpath, dirnames, _ in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if not (d in SKIP_DIR_NAMES and not include_packages))
            for d in dirnames:
                yield (Path(dirpath) / d).relative_to(root).as_posix(), realm


def build_require_index(root: Path):
    """全仓 .lua 里出现过的 require 命名空间 -> [文件...]。"""
    idx = collections.defaultdict(list)
    occ = collections.Counter()
    for scan_root in SCAN_ROOTS:
        base = root / scan_root
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if d not in {".git", "node_modules", ".venv"})
            for fn in sorted(filenames):
                if not fn.endswith(".lua"):
                    continue
                p = Path(dirpath) / fn
                rel = p.relative_to(root).as_posix()
                try:
                    text = p.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                for m in re.finditer(r'require\s*\(?\s*"([A-Za-z0-9_.]+)"', text):
                    ns = m.group(1)
                    idx[ns].append(rel)
                    occ[ns] += 1
    return idx, occ


def se_service_names(root: Path):
    """保留名集合：编辑器按内置服务名索引 Lua 工程，同名目录/脚本会被整棵跳过（ADR-0033）。

    口径（保守且可复核）：
      - ADR-0033 点名的内置全局名 World / MapData / Game / Camps；
      - EggyAPI.lua 里声明的全部 *Service 类名；
      - 本仓库实际 game:GetService("X") 用到的名字。
    不做近似匹配：编辑器是否把 player_tree 判成与 Player 重名，没有实测依据，不写进门禁。
    """
    names = set(SE_RESERVED_CORE)
    eggy = root / "EggyAPI.lua"
    if eggy.is_file():
        text = eggy.read_text(encoding="utf-8", errors="replace")
        names |= set(re.findall(r"^---@class\s+([A-Za-z0-9_]*Service)\b", text, re.M))
    for scan_root in SCAN_ROOTS:
        base = root / scan_root
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if d not in {".git", "node_modules", ".venv"})
            for fn in filenames:
                if not fn.endswith(".lua"):
                    continue
                try:
                    text = (Path(dirpath) / fn).read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                names |= set(re.findall(r'GetService\("([A-Za-z0-9_]+)"\)', text))
    return names


def analyze(root: Path, include_packages: bool):
    req_idx, req_occ = build_require_index(root)
    services = se_service_names(root)
    files = []
    for rel, realm in iter_sources(root, include_packages):
        parts = rel.split("/")
        stem = parts[-1]
        stem_tokens = tokens(stem)
        dir_tokens = []
        for d in parts[1:-1]:
            dir_tokens.extend(tokens(d))
        dir_set = set(dir_tokens)
        parent_expressed = [t for t in stem_tokens if t in dir_set]
        whole = dir_tokens + stem_tokens
        counts = collections.Counter(whole)
        dup_tokens = [t for t, c in counts.items() if c > 1]
        ns = ".".join(parts[:-1] + [stem[:-4]])
        files.append({
            "path": rel,
            "realm": realm,
            "depth": len(parts) - 1,
            "stem": stem[:-4],
            "stem_tokens": stem_tokens,
            "parent_expressed": parent_expressed,
            "dup_tokens": dup_tokens,
            "stem_token_count": len(stem_tokens),
            "parent_expressed_count": len(parent_expressed),
            "dup_token_count": len(dup_tokens),
            "redundancy": round((len(parent_expressed) + len(dup_tokens)) / max(1, len(stem_tokens)), 3),
            "path_chars": len(rel),
            "path_tokens": len(whole),
            "ns": ns,
            "ref_files": len(set(req_idx.get(ns, []))),
            "ref_sites": req_occ.get(ns, 0),
            "stem_len": len(stem) - 4,
        })
    dirs = []
    for rel, realm in iter_dirs(root, include_packages):
        parts = rel.split("/")
        name_tokens = tokens(parts[-1])
        ancestor = []
        for d in parts[1:-1]:
            ancestor.extend(tokens(d))
        aset = set(ancestor)
        pe = [t for t in name_tokens if t in aset]
        whole = ancestor + name_tokens
        counts = collections.Counter(whole)
        dup = [t for t, c in counts.items() if c > 1]
        dirs.append({
            "path": rel,
            "realm": realm,
            "tokens": name_tokens,
            "parent_expressed": pe,
            "dup_tokens": dup,
            "redundancy": round((len(pe) + len(dup)) / max(1, len(name_tokens)), 3),
            "path_chars": len(rel),
            "child_files": sum(1 for f in files if f["path"].startswith(rel + "/")),
        })
    return files, dirs, services


def metrics(files, dirs, services, root: Path):
    out = {}
    # U1 同目录 stem 唯一
    by_dir = collections.defaultdict(list)
    for f in files:
        by_dir[f["path"].rsplit("/", 1)[0]].append(f["stem"])
    u1 = {d: sorted(s) for d, s in by_dir.items() if len(s) != len(set(s))}
    out["U1"] = {"violations": u1, "count": len(u1)}
    # G1 全仓 basename 碰撞
    by_base = collections.defaultdict(list)
    for f in files:
        by_base[f["stem"]].append(f["path"])
    g1 = {b: ps for b, ps in by_base.items() if len(ps) > 1}
    out["G1"] = {"collisions": len(g1), "top": sorted(((b, len(p)) for b, p in g1.items()), key=lambda x: -x[1])[:20]}
    # E1 撞 SE 保留名：整名（目录名或 stem）不区分大小写等于保留名才算，token 近似不算
    hits = []
    svc_lower = {s.lower(): s for s in services}
    for f in files:
        if f["stem"].lower() in svc_lower:
            hits.append({"path": f["path"], "name": f["stem"], "reserved": svc_lower[f["stem"].lower()], "kind": "file"})
    for d in dirs:
        leaf = d["path"].rsplit("/", 1)[-1]
        if leaf.lower() in svc_lower:
            hits.append({"path": d["path"], "name": leaf, "reserved": svc_lower[leaf.lower()], "kind": "dir"})
    out["E1"] = {"hits": hits, "count": len(hits), "reserved_names": len(services), "reserved_sample": sorted(services)[:24]}
    # P1 路径长度与 token 数
    lens = sorted((f["path_chars"] for f in files))
    out["P1"] = {
        "files": len(files),
        "max_path_chars": lens[-1] if lens else 0,
        "p95_path_chars": lens[int(len(lens) * 0.95)] if lens else 0,
        "mean_path_chars": round(sum(lens) / max(1, len(lens)), 1),
        "mean_stem_tokens": round(sum(f["stem_token_count"] for f in files) / max(1, len(files)), 2),
        "mean_path_tokens": round(sum(f["path_tokens"] for f in files) / max(1, len(files)), 2),
        "total_stem_chars": sum(f["stem_len"] for f in files),
        "total_path_chars": sum(f["path_chars"] for f in files),
    }
    return out


def git_rename_history(root: Path):
    try:
        raw = subprocess.run(
            ["git", "-C", str(root), "log", "--diff-filter=R", "-M", "--name-status", "--format=__C__%H|%ad|%s", "--date=short"],
            capture_output=True, text=True, encoding="utf-8", errors="replace", check=False,
        ).stdout
    except OSError as exc:
        return {"error": str(exc)}
    commits, cur = [], None
    renames = []
    for line in raw.splitlines():
        if line.startswith("__C__"):
            sha, date, subj = line[5:].split("|", 2)
            cur = {"sha": sha, "date": date, "subject": subj, "renames": []}
            commits.append(cur)
        elif line.startswith("R"):
            parts = line.split("\t")
            if len(parts) >= 3:
                sim = parts[0][1:]
                item = {"from": parts[1], "to": parts[2], "similarity": int(sim or 0)}
                renames.append(item)
                if cur is not None:
                    cur["renames"].append(item)
    per_dir = collections.Counter()
    per_dir_out = collections.Counter()
    for r in renames:
        per_dir[r["from"].rsplit("/", 1)[0]] += 1
        per_dir_out[r["to"].rsplit("/", 1)[0]] += 1
    return {
        "commits_with_renames": len([c for c in commits if c["renames"]]),
        "rename_events": len(renames),
        "low_similarity": [r for r in renames if r["similarity"] < 100][:50],
        "dirs_touched_most": per_dir.most_common(25),
        "dirs_target_most": per_dir_out.most_common(25),
        "recent": [{"date": c["date"], "sha": c["sha"][:8], "subject": c["subject"], "n": len(c["renames"])} for c in commits if c["renames"]][:30],
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=None)
    ap.add_argument("--json", default=None)
    ap.add_argument("--table", action="store_true")
    ap.add_argument("--metrics", action="store_true")
    ap.add_argument("--history", action="store_true")
    ap.add_argument("--include-packages", action="store_true")
    ap.add_argument("--top", type=int, default=40)
    args = ap.parse_args()
    root = Path(args.root).resolve() if args.root else repo_root()
    files, dirs, services = analyze(root, args.include_packages)
    met = metrics(files, dirs, services, root)
    hist = git_rename_history(root) if args.history else None
    if args.json:
        Path(args.json).write_text(json.dumps({"files": files, "dirs": dirs, "metrics": met, "history": hist}, ensure_ascii=False, indent=1), encoding="utf-8")
    if args.metrics:
        print(json.dumps({k: (v if k != "E1" else {"count": v["count"], "sample": v["hits"][:10]}) for k, v in met.items()}, ensure_ascii=False, indent=1))
    if args.table:
        rows = sorted(files, key=lambda f: (-f["redundancy"], -f["ref_sites"], f["path"]))
        print("redundancy  parent_expr  dup  refs  path")
        for f in rows[: args.top]:
            print(f'{f["redundancy"]:>10}  {f["parent_expressed_count"]:>10}  {f["dup_token_count"]:>3}  {f["ref_sites"]:>4}  {f["path"]}')
    if args.history and hist:
        print(json.dumps(hist, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
