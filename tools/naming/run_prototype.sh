#!/usr/bin/env bash
# 命名缩短原型跑批：在一个干净 worktree 上跑完一档政策，产出两次提交 + 指标 + 门禁结果。
#
# 用法：BASE=main tools/naming/run_prototype.sh <conservative|medium|aggressive> <files|files+dirs|all>
#
# 纪律：
#   - commit A 只有纯 git mv，git 必须识别为 R100；
#   - commit B 才是 require / 门禁 / 文档同步；
#   - 提交一律 --no-verify；门禁单独跑一遍留证据。
set -o pipefail
POLICY="$1"
SCOPE="$2"
[ -z "$POLICY" ] && { echo "用法: run_prototype.sh <policy> <scope>"; exit 2; }
[ -z "$SCOPE" ] && SCOPE=files
[ -z "$BASE" ] && BASE=main
[ -z "$UNIQUENESS" ] && UNIQUENESS=dir
[ -z "$MODULE_NAME" ] && MODULE_NAME=keep
# 计划文件留在本 worktree 根：rewrite_content 已把它排除在内容同步之外，
# git add 也排除了 plan-*.json。不要放到 ../ —— 三个 worktree 共用同一个父目录会互相删。
PLAN="plan-$POLICY.json"

echo "=== [1/7] 生成计划：policy=$POLICY scope=$SCOPE uniqueness=$UNIQUENESS module_name=$MODULE_NAME ==="
python tools/naming/rename_codemod.py --policy "$POLICY" --scope "$SCOPE" --uniqueness "$UNIQUENESS" --module-name "$MODULE_NAME" --plan --json "$PLAN" || exit 1

echo "=== [2/7] 纯 git mv ==="
python tools/naming/rename_codemod.py --policy "$POLICY" --scope "$SCOPE" --uniqueness "$UNIQUENESS" --module-name "$MODULE_NAME" --only-mv --json "$PLAN" || exit 1
git add -A -- ':!tools/naming' ':!plan-*.json'
echo "--- R100 改名数 / 非改名变更数："
git diff --cached --find-renames=100% --diff-filter=R --name-status | wc -l
git diff --cached --diff-filter=ACDM --name-status | wc -l
git commit -q --no-verify -m "rename: $POLICY 档纯 git mv（100% 相似度）" || exit 1

echo "=== [3/7] 内容同步（require / 门禁 / 文档 / 基线）==="
# 计划真源是 step-1 存下的 JSON：改名已落盘后再重算只会得到空计划。
python tools/naming/rename_codemod.py --only-content --json "$PLAN" || exit 1
git add -A -- ':!tools/naming' ':!plan-*.json'
git commit -q --no-verify -m "refactor(naming): $POLICY 档改名后的引用同步" || exit 1
git diff --shortstat "$BASE..HEAD" | tail -1

echo "=== [4/7] 残留旧名检查 ==="
python tools/naming/rename_codemod.py --verify --json "$PLAN" || { echo "残留旧名：非空，停止"; exit 1; }

echo "=== [5/7] 路径指标 ==="
python tools/naming/path_audit.py --metrics

echo "=== [6/7] 门禁 ==="
FAILED=0
run_gate() {
  label="$1"; shift
  out="$("$@" 2>&1)"; rc=$?
  printf '%-20s rc=%s  %s\n' "$label" "$rc" "$(printf '%s' "$out" | tail -3 | tr '\n' ' ')"
  [ "$rc" -ne 0 ] && FAILED=1
  return 0
}
run_gate "test fast" lua tools/cli.lua test fast --compact
run_gate "naming-check" lua tools/cli.lua naming --check
run_gate "size" lua tools/cli.lua size
run_gate "emmylua" lua tools/cli.lua emmylua
run_gate "acceptance" lua tools/cli.lua acceptance --check

echo "=== [7/7] 汇总 ==="
echo "policy=$POLICY scope=$SCOPE gates_failed=$FAILED"
git log --oneline "$BASE..HEAD"
exit 0
