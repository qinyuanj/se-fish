#!/usr/bin/env python3
"""路径改名 codemod：按政策生成改名计划，执行纯 git mv，再同步 require / 门禁 / 文档。

用法（仓库根或 worktree）：
  python tools/naming/rename_codemod.py --policy conservative --plan          # 只看清单
  python tools/naming/rename_codemod.py --policy conservative --plan --json plan.json
  python tools/naming/rename_codemod.py --policy conservative --apply         # git mv + 内容同步
  python tools/naming/rename_codemod.py --verify                              # 残留旧名检查

纪律：
  - 改名一律走 git mv，且分两次提交：commit A 只有纯改名（100% 相似度），commit B 才是内容同步。
  - 只改三种路径：叶子文件、目录、一级条目；由 --scope 控制（files / files+dirs / all）。
  - 不碰 */packages/、server/_trigger/、data/、unit_scripts/；tools/naming/data/ 只追加。
"""
import argparse
import collections
import json
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from path_audit import analyze, repo_root, tokens, norm_token, REALMS, SCAN_ROOTS  # noqa: E402,F401

# 不能单独当整名的 token：单独出现时读者无法判断这是哪个模块。
WEAK_STANDALONE = {
    "client", "server", "common", "main", "core", "util", "utils", "base", "data",
    "tree", "store", "host", "view", "views", "manager", "model", "handler", "adapter",
    "sync", "test", "tests", "index", "init", "config", "cfg", "rule", "rules", "spec",
    "api", "lib", "helper", "helpers", "misc", "shared", "common",
}

# 族后缀：父目录没写这个 token，但它在这族文件里 100% 出现（P3 才允许删）。
FAMILY_SUFFIX_OK = {"view"}

# 只在 P3 生效的缩写表；键为 token，值为缩写。
ABBREV = {
    "achievement": "achv", "achievements": "achv", "integration": "it", "connection": "conn",
    "compendium": "codex", "notification": "notice", "adapter": "adpt", "runtime": "rt",
    "behavior": "behav", "controller": "ctrl", "repository": "repo", "serializer": "ser",
    "geometry": "geom", "attribute": "attr", "attributes": "attr", "scanner": "scan",
}

PROTECTED_DIRS = {"packages", "_trigger"}

# 门禁按文件名后缀识别模块角色，删掉这些 token 会让守卫静默失效：
#   _host  -> tests/native/guards/static_require_test.lua 用 "^(.+_host)%.lua$" 扫 Spoke 宿主
#   _test  -> 测试车道按 *_test.lua 收集用例
#   _spec  -> tests/native/guards/source_guard_test.lua 的 REENTRANT_ENTRIES 用 "_spec$" 判定
RESERVED_TOKEN = {"host", "test", "spec"}


def read_bytes_faithful(p: Path, errors: str = "strict") -> str:
    """按字节保真读：newline="" 关掉换行归一，避免 LF 被悄悄当成 CRLF。"""
    with open(p, "r", encoding="utf-8", newline="", errors=errors) as f:
        return f.read()


def write_bytes_faithful(p: Path, text: str) -> None:
    """按字节保真写：newline="" 不做平台换行转换。"""
    with open(p, "w", encoding="utf-8", newline="") as f:
        f.write(text)


def pascal(name: str) -> str:
    return "".join(p[:1].upper() + p[1:] for p in name.split("_") if p)


def ns_of(rel: str) -> str:
    return rel[:-4].replace("/", ".")


def analyze_scope(root: Path):
    files, dirs, services = analyze(root, False)
    existing_stems = collections.defaultdict(set)
    for f in files:
        existing_stems[f["path"].rsplit("/", 1)[0]].add(f["stem"])
    all_stems = collections.Counter(f["stem"] for f in files)
    all_namespaces = {f["ns"] for f in files}
    reserved_lower = {s.lower() for s in services}
    return files, dirs, existing_stems, all_stems, all_namespaces, reserved_lower


def raw_tokens(name: str):
    """保留原拼写的 token 列表（不做单复数归一），与 norm_token 一一对应。"""
    stem = name[:-4] if name.endswith(".lua") else name
    return [p for p in re.split(r"[_]+", stem) if p]


def pick_stem(f, policy, dir_stems, all_stems=None, reserved_lower=None, uniqueness="dir"):
    """返回 (new_stem, reason) 或 (None, reason_skip)。

    冗余判定用归一化 token，落名字用原拼写 token —— 单复数不因改名而变形。
    默认采用 U1（同目录唯一，uniqueness="dir"），允许跨端/跨层对同一概念对称同名；
    如需旧口径全仓 basename 唯一，显式传 uniqueness="global"。
    """
    parts = f["path"].split("/")
    raw = raw_tokens(parts[-1])
    norm = [norm_token(t) for t in raw]
    parent_norm = {norm_token(t) for t in raw_tokens(parts[-2])}
    ancestor_norm = set()
    for d in parts[1:-1]:
        ancestor_norm |= {norm_token(t) for t in raw_tokens(d)}
    if not raw:
        return None, "no-token"

    # 整名都被父目录表达 = 目录索引模块（player_tree/player_tree.lua）：改名只会更差，进例外名单。
    if all(n in ancestor_norm for n in norm):
        return None, "index-module"

    target = parent_norm if policy == "conservative" else ancestor_norm
    keep_raw, keep_norm, dropped = list(raw), list(norm), []
    for i in range(len(raw) - 1, -1, -1):
        if len(keep_norm) <= 1:
            break
        if keep_norm[i] in target and keep_norm[i] not in RESERVED_TOKEN:
            rest = [n for j, n in enumerate(keep_norm) if j != i]
            if all(n in WEAK_STANDALONE for n in rest):
                continue
            dropped.append(raw[i])
            del keep_raw[i]
            del keep_norm[i]

    if policy == "aggressive":
        # 族后缀：父目录已表达该族，且后缀是 view/test 这类纯族标签
        if len(keep_norm) > 1 and keep_norm[-1] in FAMILY_SUFFIX_OK and ancestor_norm:
            dropped.append(keep_raw[-1])
            keep_raw, keep_norm = keep_raw[:-1], keep_norm[:-1]
        keep_raw = [ABBREV.get(t, t) for t in keep_raw]

    if keep_raw == raw:
        return None, "no-change"
    new_stem = "_".join(keep_raw)
    if not new_stem:
        return None, "empty"
    if len(new_stem) < 3:
        return None, "too-short"
    if len(keep_raw) == 1 and keep_norm[0] in WEAK_STANDALONE:
        return None, "weak-standalone"
    if reserved_lower and new_stem.lower() in reserved_lower:
        return None, "se-reserved-name"
    if new_stem in dir_stems:
        return None, "dir-collision"
    # G1（可选严格模式）：全仓 basename 唯一性。默认 uniqueness="dir" 只守 U1（同目录唯一）。
    if uniqueness == "global" and all_stems is not None:
        if all_stems.get(new_stem, 0) > 0 or all_stems.get("~new~" + new_stem, 0) > 0:
            return None, "global-basename-collision"
        # 同一轮里两个文件改到同一个新 stem，也是碰撞。
        all_stems["~new~" + new_stem] += 1
    dir_stems.add(new_stem)
    return new_stem, "drop:" + ",".join(dropped)


def build_plan(root: Path, policy: str, scope: str, uniqueness: str = "dir", module_name: str = "keep"):
    files, dirs, existing_stems, all_stems, all_ns, reserved_lower = analyze_scope(root)
    renames = []
    skipped = collections.Counter()
    final_stems = collections.defaultdict(list)
    for f in files:
        parts = f["path"].split("/")
        if len(parts) < 2:
            final_stems[f["stem"]].append(f["path"])
            continue
        parent_dir = "/".join(parts[:-1])
        new_stem, reason = pick_stem(
            f, policy, existing_stems[parent_dir], all_stems,
            reserved_lower=reserved_lower, uniqueness=uniqueness,
        )
        if new_stem is None:
            skipped[reason] += 1
            final_stems[f["stem"]].append(f["path"])
            continue
        new_rel = "/".join(parts[:-1] + [new_stem + ".lua"])
        final_stems[new_stem].append(new_rel)
        renames.append({
            "kind": "file", "old": f["path"], "new": new_rel,
            "old_ns": f["ns"], "new_ns": ns_of(new_rel),
            "old_pascal": pascal(f["stem"]), "new_pascal": pascal(new_stem),
            "ref_sites": f["ref_sites"], "ref_files": f["ref_files"],
            "stem_chars_saved": f["stem_len"] - len(new_stem), "reason": reason,
        })

    dir_renames = []
    if scope in ("files+dirs", "all"):
        for d in dirs:
            parts = d["path"].split("/")
            if len(parts) < 2 or parts[-1] in PROTECTED_DIRS:
                continue
            if scope == "files+dirs" and len(parts) == 2:
                continue  # 一级条目只在 all 档动
            new_tokens = list(d["tokens"])
            if policy in ("medium", "aggressive"):
                dropped = [t for t in new_tokens if t in set(d["dup_tokens"])]
                rest = [t for t in new_tokens if t not in dropped]
                if rest and not all(t in WEAK_STANDALONE for t in rest):
                    new_tokens = rest
            if new_tokens == d["tokens"] or not new_tokens:
                continue
            new_leaf = "_".join(new_tokens)
            if new_leaf in WEAK_STANDALONE or len(new_leaf) < 3:
                continue
            dir_renames.append({
                "kind": "dir", "old": d["path"], "new": "/".join(parts[:-1] + [new_leaf]),
                "child_files": d["child_files"], "reason": "dedupe",
            })

    # 目录改名要连带改它下面所有文件的前缀
    dir_map = {r["old"]: r["new"] for r in dir_renames}
    def apply_dir_map(p: str) -> str:
        for old, new in sorted(dir_map.items(), key=lambda kv: -len(kv[0])):
            if p == old or p.startswith(old + "/"):
                return new + p[len(old):]
        return p

    if dir_map:
        for r in renames:
            r["new"] = apply_dir_map(r["new"])
            r["new_ns"] = ns_of(r["new"])
        for r in dir_renames:
            r["new"] = apply_dir_map(r["new"])

    cross_dir_shared = {stem: sorted(ps) for stem, ps in final_stems.items() if len(ps) > 1}
    return {
        "policy": policy, "scope": scope,
        "uniqueness": uniqueness, "module_name": module_name,
        "files": renames, "dirs": dir_renames,
        "skipped": dict(skipped),
        "cross_dir_shared": cross_dir_shared,
        "totals": {
            "files_renamed": len(renames),
            "dirs_renamed": len(dir_renames),
            "ref_sites": sum(r["ref_sites"] for r in renames),
            "ref_files": sum(r["ref_files"] for r in renames),
            "stem_chars_saved": sum(r["stem_chars_saved"] for r in renames),
            "cross_dir_shared_stems": len(cross_dir_shared),
        },
    }


def plan_from_git(root: Path, base: str):
    """从 git 的改名检测反推计划：纯 mv 提交是唯一真源，重放与回滚都靠它。"""
    res = subprocess.run(
        ["git", "-C", str(root), "diff", "--find-renames=100%", "--name-status", base, "HEAD"],
        capture_output=True, text=True, encoding="utf-8", errors="replace", check=False)
    if res.returncode != 0:
        raise SystemExit(f"git diff 失败：{res.stderr.strip()}")
    files, dirs = [], []
    for line in res.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) < 3 or parts[0] != "R100":
            continue
        status, old_p, new_p = parts[0], parts[1], parts[2]
        if not new_p.endswith(".lua"):
            continue
        entry = {
            "kind": "file", "old": old_p, "new": new_p,
            "old_ns": ns_of(old_p), "new_ns": ns_of(new_p),
            "old_pascal": pascal(old_p.rsplit("/", 1)[-1][:-4]),
            "new_pascal": pascal(new_p.rsplit("/", 1)[-1][:-4]),
            "ref_sites": 0, "ref_files": 0,
            "stem_chars_saved": len(old_p.rsplit("/", 1)[-1][:-4]) - len(new_p.rsplit("/", 1)[-1][:-4]),
            "reason": f"from-git:{status}",
        }
        files.append(entry)
    return {"policy": f"from-git:{base}", "scope": "recorded", "files": files, "dirs": dirs,
            "skipped": {}, "totals": {"files_renamed": len(files), "dirs_renamed": 0,
                                      "ref_sites": 0, "ref_files": 0,
                                      "stem_chars_saved": sum(f["stem_chars_saved"] for f in files)}}


def print_plan(plan):
    uniq = plan.get("uniqueness", "dir")
    mod = plan.get("module_name", "keep")
    print(f'== 政策 {plan["policy"]} / 范围 {plan["scope"]} / 唯一性 {uniq} / 模块表名 {mod} ==')
    print(f'文件改名 {plan["totals"]["files_renamed"]}，目录改名 {plan["totals"]["dirs_renamed"]}，'
          f'受影响引用处 {plan["totals"]["ref_sites"]}，引用文件数 {plan["totals"]["ref_files"]}，'
          f'stem 字符净减 {plan["totals"]["stem_chars_saved"]}')
    print(f'跳过原因 {plan["skipped"]}')
    shared = plan.get("cross_dir_shared") or {}
    if shared:
        print(f'跨目录对称同名 stem（共 {len(shared)} 组）：')
        for stem in sorted(shared):
            print(f'  {stem}: {", ".join(shared[stem])}')
    for r in plan["dirs"]:
        print(f'  DIR  {r["old"]}  ->  {r["new"]}  ({r["child_files"]} files)')
    for r in sorted(plan["files"], key=lambda r: (-r["ref_sites"], r["old"])):
        print(f'  {r["ref_sites"]:>3}  {r["old"]}  ->  {r["new"]}   [{r["reason"]}]')
    if plan.get("_skipped_pascal"):
        print(f'模块表名不跟随文件名（新名已被占用）：{len(plan["_skipped_pascal"])} 处')
        for s in plan["_skipped_pascal"]:
            print(f'  {s["file"]}  保留 {s["kept"]}（{s["blocked"]} 已占用）')


def git(root: Path, *args, check=True):
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True,
                          encoding="utf-8", errors="replace", check=False)


def apply_plan(root: Path, plan):
    """阶段 A：纯 git mv；阶段 B：内容同步。"""
    moves = [(r["old"], r["new"]) for r in plan["dirs"]] + [(r["old"], r["new"]) for r in plan["files"]]
    moves.sort(key=lambda m: -m[0].count("/"))
    for old, new in moves:
        target = root / new
        target.parent.mkdir(parents=True, exist_ok=True)
        res = git(root, "mv", old, new)
        if res.returncode != 0:
            print(f"FAIL git mv {old} -> {new}: {res.stderr.strip()}")
            return 1
    return 0


def _all_lua_paths(root: Path):
    out = []
    for scan_root in REALMS:
        base = root / scan_root
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os_walk(base):
            for fn in filenames:
                if fn.endswith(".lua"):
                    out.append((Path(dirpath) / fn).relative_to(root).as_posix())
    return out


def rewrite_content(root: Path, plan, module_name: str = None):
    """把旧命名空间与路径换成新值；仅在 module_name=="follow" 时连带改写模块表 Pascal 名。"""
    mode = module_name or plan.get("module_name", "keep")
    pairs = []
    for r in plan["files"]:
        if r["old_ns"] != r["new_ns"]:
            pairs.append((r["old_ns"], r["new_ns"]))
    for r in plan["dirs"]:
        pairs.append((r["old"].replace("/", "."), r["new"].replace("/", ".")))
    pairs.sort(key=lambda p: -len(p[0]))
    pas = []
    skipped_pascal = []
    if mode == "follow":
        # 仅在显式 follow 模式下才把模块表 Pascal 名跟着文件名走，且只在「新名未被占用」时替换；
        # 默认 keep 模式保留调用点原有意图/消歧别名（见 CODING_STANDARDS.md 与 ADR-0034）。
        taken = {pascal(p.rsplit("/", 1)[-1][:-4]) for p in _all_lua_paths(root)}
        for r in plan["files"]:
            if r["old_pascal"] == r["new_pascal"]:
                continue
            if r["new_pascal"] in taken - {pascal(r["new"].rsplit("/", 1)[-1][:-4])}:
                skipped_pascal.append({"file": r["new"], "kept": r["old_pascal"], "blocked": r["new_pascal"]})
                continue
            pas.append((r["old_pascal"], r["new_pascal"]))
    plan["_skipped_pascal"] = skipped_pascal

    def sub_ns(text: str) -> str:
        for old, new in pairs:
            text = re.sub(r"(?<![A-Za-z0-9_.])" + re.escape(old) + r"(?![A-Za-z0-9_])", new, text)
        return text

    def path_variants():
        """门禁基线里的路径键有四种写法：全路径 / 去端前缀 / 去扩展名 / 两者都去。"""
        out = []
        for r in plan["files"] + plan["dirs"]:
            old, new = r["old"], r["new"]
            vs = [(old, new)]
            if "/" in old:
                vs.append((old.split("/", 1)[1], new.split("/", 1)[1]))
            for o, n in list(vs):
                if o.endswith(".lua") and n.endswith(".lua"):
                    vs.append((o[:-4], n[:-4]))
            out.extend(vs)
        return sorted(set(out), key=lambda p: -len(p[0]))

    PV = path_variants()

    def sub_path(text: str) -> str:
        for old, new in PV:
            text = re.sub(re.escape(old) + r"(?![A-Za-z0-9_])", new, text)
        return text

    changed = collections.Counter()
    scan_dirs = list(SCAN_ROOTS) + ["docs", "."]
    for scan_root in scan_dirs:
        base = root / scan_root
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os_walk(base):
            for fn in filenames:
                if not fn.endswith((".lua", ".md", ".txt", ".edn", ".json", ".yml", ".yaml")):
                    continue
                p = Path(dirpath) / fn
                rel = p.relative_to(root).as_posix()
                # 计划文件自己就写着 old/new 路径，扫进来自会把 old 改写成 new。
                if rel.startswith(("tools/naming/data/", "docs/uml/")) or re.match(r"\.?plan-[^/]*\.json$", rel):
                    continue
                try:
                    text = read_bytes_faithful(p)
                except (OSError, UnicodeDecodeError):
                    continue
                new = sub_ns(sub_path(text))
                if fn.endswith(".lua"):
                    for old_p, new_p in pas:
                        new = re.sub(r"(?<![A-Za-z0-9_.])" + old_p + r"(?![A-Za-z0-9_])", new_p, new)
                if new != text:
                    write_bytes_faithful(p, new)
                    changed[rel] += 1
    if plan.get("_skipped_pascal"):
        print(f"模块表名不跟随：{len(plan['_skipped_pascal'])} 个")
        for x in plan["_skipped_pascal"]:
            print(f"  {x['file']}  保留 {x['kept']}（{x['blocked']} 已被别的模块占用）")
    return changed


def os_walk(base: Path):
    import os
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in {".git", "node_modules", "uml", ".venv"})
        yield dirpath, dirnames, filenames


def verify(root: Path, plan):
    stale = []
    for r in plan["files"] + plan["dirs"]:
        if (root / r["old"]).exists():
            stale.append({"kind": "path-still-exists", "old": r["old"]})
    old_ns = [r["old_ns"] for r in plan["files"]]
    hits = []
    for scan_root in SCAN_ROOTS:
        base = root / scan_root
        if not base.is_dir():
            continue
        for dirpath, dirnames, filenames in os_walk(base):
            for fn in filenames:
                if not fn.endswith(".lua"):
                    continue
                p = Path(dirpath) / fn
                try:
                    text = read_bytes_faithful(p, errors="replace")
                except OSError:
                    continue
                for old in old_ns:
                    if re.search(r"(?<![A-Za-z0-9_.])" + re.escape(old) + r"(?![A-Za-z0-9_])", text):
                        hits.append({"file": p.relative_to(root).as_posix(), "stale_ns": old})
    return {"stale_paths": stale, "stale_requires": hits[:50], "stale_count": len(hits)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=None)
    ap.add_argument("--policy", choices=["conservative", "medium", "aggressive"], default="conservative")
    ap.add_argument("--scope", choices=["files", "files+dirs", "all"], default="files")
    ap.add_argument("--uniqueness", choices=["dir", "global"], default="dir",
                    help="唯一性口径：dir=U1 同目录唯一（默认，允许跨端/跨层对称同名）；global=旧 G1 全仓唯一")
    ap.add_argument("--module-name", choices=["keep", "follow"], default="keep",
                    help="模块表 Pascal 名：keep=不强制跟随文件名（默认，尊重调用点别名）；follow=强制跟随新文件名")
    ap.add_argument("--plan", action="store_true")
    ap.add_argument("--json", default=None)
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--only-mv", action="store_true", help="只做纯 git mv（100% 相似度提交）")
    ap.add_argument("--only-content", action="store_true", help="只做内容同步（第二个提交）")
    ap.add_argument("--verify", action="store_true")
    ap.add_argument("--from-git", default=None, help="从 <base>..HEAD 的改名检测重建计划（配合 --only-content/--verify）")
    args = ap.parse_args()
    root = Path(args.root).resolve() if args.root else repo_root()
    if args.verify:
        plan = json.loads(Path(args.json).read_text(encoding="utf-8")) if args.json else None
        if plan is None:
            raise SystemExit("--verify 需要 --json <plan>")
        report = verify(root, plan)
        print(json.dumps(report, ensure_ascii=False, indent=1))
        # 残留非空必须让门禁失败，否则这道检查等于没有。
        return 1 if report.get("stale_count") else 0
    if args.from_git:
        plan = plan_from_git(root, args.from_git)
        if args.json:
            Path(args.json).write_text(json.dumps(plan, ensure_ascii=False, indent=1), encoding="utf-8")
        if args.plan:
            print_plan(plan)
        if args.only_content:
            changed = rewrite_content(root, plan, module_name=args.module_name)
            print(f"内容同步：{len(changed)} 个文件")
            for rel in sorted(changed):
                print(f"  {rel}")
        return 0
    if args.only_content:
        # 改名已经落盘，重跑 build_plan 只会得到空计划；必须读第一阶段存下的计划。
        if not args.json:
            raise SystemExit("--only-content 需要 --json <第一阶段计划>")
        plan = json.loads(Path(args.json).read_text(encoding="utf-8"))
    else:
        plan = build_plan(root, args.policy, args.scope, uniqueness=args.uniqueness, module_name=args.module_name)
    if args.json:
        Path(args.json).write_text(json.dumps(plan, ensure_ascii=False, indent=1), encoding="utf-8")
    if args.plan:
        print_plan(plan)
    if args.apply or args.only_mv or args.only_content:
        if not args.only_content:
            rc = apply_plan(root, plan)
            if rc:
                return rc
            print(f"纯改名完成：{len(plan['dirs'])} 目录 / {len(plan['files'])} 文件")
        if not args.only_mv:
            changed = rewrite_content(root, plan, module_name=args.module_name)
            print(f"内容同步：{len(changed)} 个文件")
            for rel in sorted(changed):
                print(f"  {rel}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
