"""命名缩短原型跑批（Windows 原生 Python 版，符合 ADR-0017）：
在一个干净 worktree 上跑完一档政策，产出两次提交（Commit A R100 + Commit B）+ 指标 + 门禁结果。

用法：
  python tools/naming/run_prototype.py <conservative|medium|aggressive> [files|files+dirs|all] [--base main]
"""

import argparse
import subprocess
import sys


def run_cmd(argv, check=True):
    res = subprocess.run(
        argv,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if check and res.returncode != 0:
        sys.stderr.write(res.stdout + res.stderr)
        sys.exit(res.returncode)
    return res


def count_lines(text):
    return len([ln for ln in (text or "").splitlines() if ln.strip()])


def main():
    parser = argparse.ArgumentParser(description="命名缩短两段式原型跑批")
    parser.add_argument("policy", choices=["conservative", "medium", "aggressive"])
    parser.add_argument("scope", nargs="?", default="files", choices=["files", "files+dirs", "all"])
    parser.add_argument("--base", default="main")
    parser.add_argument("--uniqueness", default="dir", choices=["dir", "global"])
    parser.add_argument("--module-name", default="keep", choices=["keep", "follow"])
    args = parser.parse_args()

    plan_file = f"plan-{args.policy}.json"
    py = sys.executable

    print(
        f"=== [1/7] 生成计划：policy={args.policy} scope={args.scope} "
        f"uniqueness={args.uniqueness} module_name={args.module_name} ==="
    )
    run_cmd([
        py, "tools/naming/rename_codemod.py",
        "--policy", args.policy, "--scope", args.scope,
        "--uniqueness", args.uniqueness, "--module-name", args.module_name,
        "--plan", "--json", plan_file,
    ])

    print("=== [2/7] 纯 git mv (Commit A) ===")
    run_cmd([
        py, "tools/naming/rename_codemod.py",
        "--policy", args.policy, "--scope", args.scope,
        "--uniqueness", args.uniqueness, "--module-name", args.module_name,
        "--only-mv", "--json", plan_file,
    ])
    run_cmd(["git", "add", "-A", "--", ":!tools/naming", ":!plan-*.json"])
    r100 = run_cmd(["git", "diff", "--cached", "--find-renames=100%", "--diff-filter=R", "--name-status"])
    acdm = run_cmd(["git", "diff", "--cached", "--diff-filter=ACDM", "--name-status"])
    print(f"--- R100 改名数={count_lines(r100.stdout)} / 非改名变更数={count_lines(acdm.stdout)}")
    run_cmd(["git", "commit", "-q", "--no-verify", "-m", f"rename: {args.policy} 档纯 git mv（100% 相似度）"])

    print("=== [3/7] 内容同步 (Commit B) ===")
    run_cmd([py, "tools/naming/rename_codemod.py", "--only-content", "--json", plan_file])
    run_cmd(["git", "add", "-A", "--", ":!tools/naming", ":!plan-*.json"])
    run_cmd(["git", "commit", "-q", "--no-verify", "-m", f"refactor(naming): {args.policy} 档改名后的引用同步"])
    stat = run_cmd(["git", "diff", "--shortstat", f"{args.base}..HEAD"])
    print(stat.stdout.strip())

    print("=== [4/7] 残留旧名检查 ===")
    run_cmd([py, "tools/naming/rename_codemod.py", "--verify", "--json", plan_file])

    print("=== [5/7] 路径指标 ===")
    metrics = run_cmd([py, "tools/naming/path_audit.py", "--metrics"])
    print(metrics.stdout.strip())

    print("=== [6/7] 门禁 ===")
    gates = [
        ("test fast", ["lua", "tools/cli.lua", "test", "fast", "--compact"]),
        ("naming-check", ["lua", "tools/cli.lua", "naming", "--check"]),
        ("size", ["lua", "tools/cli.lua", "size"]),
        ("emmylua", ["lua", "tools/cli.lua", "emmylua"]),
        ("acceptance", ["lua", "tools/cli.lua", "acceptance", "--check"]),
    ]
    failed = 0
    for label, cmd in gates:
        res = run_cmd(cmd, check=False)
        tail = " ".join((res.stdout + res.stderr).strip().splitlines()[-3:])
        print(f"{label:<20} rc={res.returncode}  {tail}")
        if res.returncode != 0:
            failed = 1

    print("=== [7/7] 汇总 ===")
    print(f"policy={args.policy} scope={args.scope} gates_failed={failed}")
    log = run_cmd(["git", "log", "--oneline", f"{args.base}..HEAD"])
    print(log.stdout.strip())
    sys.exit(failed)


if __name__ == "__main__":
    main()
