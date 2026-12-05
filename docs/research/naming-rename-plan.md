# 三端目录与文件名改名方案（度量驱动 · 可回滚）

> 一句话结论（2026-12-04 松选择修订）：**面向 `deepfuture` / `skynet` 风格演进——只改叶子文件名（不改目录、不改一级条目），松开 G1（改用 U1 同目录唯一）并解绑模块表名强跟随文件名；保守政策从 54 条解放为 66 个文件（−403 stem 字符，跨端 9 组核心概念全部对称同名）；SE 实机探针确认支持 `foo.lua` + `foo/*.lua` 门面展开，禁用 `foo/init.lua` 与斜杠 `require`。**
> 目录档与一级条目档的实测收益是 0（不是"收益小"，是 0 条候选），不建议做。

本文原基线数字来自三个独立 worktree 的原型实测（54 条，旧严格口径 G1 + 跟随表名）；2026-12-04 经 SE 实机布局探针与风格重构后，已将 `tools/naming/rename_codemod.py` 与 `run_prototype.sh` 默认参数松绑为 `--uniqueness dir --module-name keep`（对应 66 条），旧口径可通过 `--uniqueness global --module-name follow` 完整复现。
复现命令见第 9 节。度量脚本是本次新增的 `tools/naming/path_audit.py` / `path_report.py` / `rename_codemod.py` / `run_prototype.sh`（未提交，见第 7 节 PR-0）。

---

## 0. 结论摘要

| 项 | 推荐值（松选择默认口径） | 旧严格口径对比 / 依据 |
|---|---|---|
| 改哪一档 | **叶子文件档** | 目录档候选 0 条（27 个目录冗余度全 0）；一级条目档候选 0 条 |
| 用哪档政策 | **保守**（只删"直接父目录已表达"的 token） | 中度政策实测产出与保守一致，多出来的判定未换来额外改名 |
| 唯一性口径 | **U1 同目录唯一**（`--uniqueness dir`） | 放宽旧 G1 全仓唯一：解放 12 条被挡文件，9 组业务概念三端对称同名（如 `shop` / `blindbox` / `lottery`） |
| 模块表名口径 | **Import Aliasing（`--module-name keep`）** | 不强制模块表名逐字等于文件名 Pascal 化；保留调用点 PascalCase 语义/消歧别名，兼容现行 L2 守卫且省去 4–5× 标识符重写 diff |
| 改名数 | **66 个文件 / 0 个目录**（旧 G1 为 54） | 跳过原因：`no-change` 177、`too-short` 2、`index-module` 1；E1 保留名命中 0 |
| 受影响引用 | **280 处 / 275 个文件**（旧 G1 为 241 / 236） | 平均每个改名 4.2 处引用 |
| 收益（可测） | stem 字符 **−403**（旧 G1 为 −327，−11.9%） | `rename_codemod.py --policy conservative --plan` 实测 |
| 包展开布局 | **`foo.lua` + `foo/*.lua`（Skynet 门面模式）** | 2026-12-04 SE 实机探针（`sdk 9.0.315` / `play_session=053414e`）实证通过；禁用 `foo/init.lua` 与斜杠 `require`（详见 ADR-0045） |
| 回滚粒度 | 每个 PR 一个 `git revert` 即可 | 见 7.3 |

**不做的事**：目录改名、一级条目改名、`foo/init.lua` 目录入口、缩写（`adpt`/`behav`/`rt`）、换词（`compendium`→`codex`）。

---

## 1. 盘点（只报数）

口径：三端 `client/` `common/` `server/` 下的 `*.lua`，排除 `*/packages/`、`server/_trigger/`。
排除区合计 143 文件 / 833,495 B（`server/packages` 45、`client/packages` 34、`common/packages` 62、`server/_trigger` 2）。

### 1.1 规模

| 端 | 文件 | 目录 | stem 字符 | 路径字符 | 引用处 |
|---|---:|---:|---:|---:|---:|
| client | 70 | 9 | 1080 | 2282 | 608 |
| common | 53 | 4 | 592 | 1456 | 515 |
| server | 123 | 14 | 1702 | 4892 | 305 |
| **合计** | **246** | **27** | **3374** | **8630** | **1428** |

### 1.2 冗余度分布（r = 路径内重复 token 数 / stem token 数）

| 档 | 文件数 | 占比 |
|---|---:|---:|
| r = 0（文件名没有重复任何祖先目录的 token） | 155 | 63.0% |
| 0 < r < 0.5 | 2 | 0.8% |
| 0.5 ≤ r < 1 | 43 | 17.5% |
| r ≥ 1（全部 stem token 都被父目录说过） | 46 | 18.7% |

### 1.3 目录侧：27 个目录，冗余度**全部为 0**

没有任何一段目录名重复了它的祖先 token（`parent_expressed` 与 `dup_tokens` 全为空）。
全仓唯一有目录级祖先重复的是 `.agents/`、`docs/design/design` 这类非源码目录，不在三端口径内。
**这是"目录档收益为 0"的直接原因**，也在原型里被验证：激进政策 + `--scope all` 跑出来的 `dirs` 数组仍然是 `[]`。

### 1.4 家族（≥60% 的文件共享同一 token）

| 目录 | 文件 | 共享 token | 引用处 |
|---|---:|---|---:|
| `client/views` | 49 | `view` | 311 |
| `server/gameplay/player_tree` | 40 | `player` | 89 |
| `common/rules` | 31 | —（无共享 token） | 408 |
| `server/host` | 28 | `host` | 101 |
| `common/cfg` | 15 | — | 17 |
| `server/gameplay/shared` | 12 | `shared` | 25 |
| `client/store` | 4 | `client`/`store` | 56 |
| `common/host` | 3 | `host` | 57 |

13/28 个目录族有 ≥60% 的文件共享同一 token。收益集中在最大的两族：`client/views`（`_view`）与 `server/gameplay/player_tree`（`player_`）。

### 1.5 改名史（`git log --diff-filter=R`，2026-09-18 → 2026-12-04）

| 项 | 数 |
|---|---:|
| 提交数 | 22 |
| 改名条数 | 399 |
| 其中 100% 相似度（纯改名） | 175 |
| 其中 <100%（改名同时改内容） | 224 |
| 只换目录、basename 不变 | 249 |
| basename 也变 | 150 |

被反复改名的目录：`server/World`（35 次）、`server/WorldHost`（35 次）、`server/world_host`（35 次）、`server/Mgr`（15 次）、`client/Views`（32 次）——都是 2026-12 那轮 PascalCase→snake_case 与架构分层的搬迁，现在三端已无大写目录段。
单提交最大 124 条（`3dc0a3ef`，架构分层）。**这条历史说明：本仓已经能承受百条级改名，54 条不构成规模风险。**

### 1.6 冗余度最高的路径（前 10）

| 路径 | r | 引用处 |
|---|---:|---:|
| `server/gameplay/player_tree/player_tree.lua` | 2.0 | 13 |
| `server/gameplay/player_tree/player_tree_sync.lua` | 1.33 | 2 |
| `server/gameplay/player_tree/player_tree_stages.lua` | 1.33 | 1 |
| `client/store/client_store.lua` | 1.0 | 51 |
| `client/views/root_view.lua` | 1.0 | 46 |
| `server/runtime/server_runtime.lua` | 1.0 | 36 |
| `client/views/view_util.lua` | 1.0 | 40 |
| `client/host/host_adapter.lua` | 1.0 | 19 |
| `server/gameplay/shared/shared_world_tree.lua` | 1.0 | 5 |
| `server/gameplay/fish/fish_tree.lua` | 1.0 | 5 |

---

## 2. 机器可校验的约束（脚本，不是散文）

全部实现在 `tools/naming/path_audit.py --metrics`（只读，不写仓）。基线值如下。

| 编号 | 约束 | 定义 | 基线值 |
|---|---|---|---|
| **U1** | 同目录 basename 唯一 | 同一目录下不允许两个文件 stem 相同 | **0 违例** |
| **G1** | 全仓 basename 唯一 | 新 stem 不得与任何现存 stem 相同（含同一轮内两个文件改成同名） | **4 处**：`main`×2、`integration_test`×2、`reconnect_shop_seq_test`×2、`shop_purchase_test`×2（全是 client/server 同名入口与测试，属既有状态） |
| **S1** | 可检索性 | 新 stem 作为整词在 `client/ common/ server/` 里命中的**文件数** ÷ 旧 stem 命中文件数 | 见 3.3，中位数 **1.0**，17/54 条 ≥3× |
| **E1** | 不撞 SE 内建服务名 | 目录名或 stem 与 `{World, MapData, Game, Camps}` ∪ `EggyAPI.lua` 的 33 个 `---@class *Service` ∪ `game:GetService(...)` 里出现的名字做**整名**（忽略大小写）比较 | **0 命中** |
| **P1** | 路径长度与 token 数 | 路径字符数、stem token 数、路径 token 数 | max **57** / p95 **51** / mean **35.1**；mean stem token **2.29**；mean path token **3.87** |
| **D1** | 改动面 | 改名数、引用文件数、diff 行数、需要同步的门禁/文档文件数 | 54 / 236 / 1560 行 / 门禁 0 + 文档 5 |

E1 的口径说明：只做整名相等，不做 token 级近似（`gameplay` 含 `game` 但整名不等于 `Game`，不算命中）。token 级近似没有实验证据，本文不据此下结论。

---

## 3. 三档政策的原型实测

### 3.1 方法

三个独立 worktree（`D:/dev/github/se-fish-wt/{conservative,medium,aggressive}`），各自从 `main`=`3dc0a3ef` 拉分支，跑同一条流水线：

1. 生成计划（`--policy X --scope Y --plan --json plan-X.json`）
2. **纯 `git mv`**，按路径深度从深到浅；提交 A 用 `--no-verify` 绕开钩子
3. 内容同步（require / 命名空间 / 路径字面量 / 模块表 Pascal 名 / 门禁内联基线 / 文档）；提交 B
4. 残留旧名检查（`--verify`，stale 非空返回 1）
5. `path_audit --metrics`
6. 五道门禁
7. 汇总

三档政策语义：

- **保守**：只删"与**直接父目录**同名"的 token。
- **中度**：删"与**任意祖先目录**同名"的 token。
- **激进**：中度 + 删族后缀（`_view`）+ 缩写表（`achievements→achv`、`adapter→adpt`、`runtime→rt`…）+ `--scope all`。

三档共用的硬守卫（缺一条就会出事，都是实测撞出来的）：

| 守卫 | 为什么必须有 |
|---|---|
| 不能删到 0 token / 不能只剩弱词单飞 | `WEAK_STANDALONE` 34 个词（`adapter`/`store`/`tree`/`sync`/`server`/`util`/`view`…）。删到只剩角色词，读者无法判断这是哪个模块 |
| 不删 `_host` / `_test` / `_spec` | `static_require_test.lua` 用 `^(.+_host)%.lua$` 扫 Spoke 宿主；测试车道按 `*_test.lua` 收用例；`source_guard_test.lua` 用 `_spec$` 判重入。删掉守卫静默失效 |
| 新 stem 全仓唯一（含同轮内） | 实测踩过：`server/host/player_data_host.lua` 删前缀后与 `server/rules/player_data.lua` 同名，两个模块的 `PlayerData` 合并，`test fast` 报 `attempt to call a nil value (field 'new')` |
| 聚合根不删 | `player_tree/player_tree.lua` 删完 stem 变空 |
| 模块表名跟随文件名 | ADR-0034 规定表名 = 文件名 camel 形式的 Pascal 化。只改文件不改表名 = 违反标准（见 5.6） |

### 3.2 对比表

| 指标 | main 基线 | 保守 | 中度 | 激进 |
|---|---:|---:|---:|---:|
| 文件改名 | 0 | **54** | **54** | 69 |
| 目录改名 | 0 | 0 | 0 | **0** |
| 受影响引用处 | — | 241 | 241 | 313 |
| 引用文件数 | — | 236 | 236 | 304 |
| stem 字符合计 | 3374 | **3047**（−327） | 3047（−327） | 2953（−421） |
| 平均 stem token | 2.29 | 2.07 | 2.07 | 2.07 |
| 平均路径字符 | 35.1 | 33.8 | 33.8 | 33.4 |
| 最长路径字符 | 57 | 53 | 53 | 53 |
| p95 路径字符 | 51 | 49 | 49 | 48 |
| G1 全仓撞名 | 4 | 4 | 4 | 3 |
| U1 / E1 违例 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| 提交 B 文件数 | — | 169 | 169 | 259 |
| diff 行数（增/删） | — | 1560 | 1560 | 2006 |
| 需同步门禁文件（tests/ tools/） | — | 72 | 72 | 135 |
| 需同步文档（.md） | — | 5 | 5 | 12 |
| 出货产品字节 | 3136534 | **3131281**（−5253） | 3131281 | 3130684（−5850） |
| test fast | 1294 / 0 | **1294 / 0** | 1294 / 0 | **1293 / 1** |
| naming --check | — | 通过 | 通过 | 通过 |
| size | — | 通过 | 通过 | 通过 |
| emmylua | — | 通过 | 通过 | 通过 |
| acceptance --check | — | 通过 | 通过 | 通过 |
| S1 中位数（新/旧 stem 命中文件数） | — | 1.0 | 1.0 | ≈1.0（8 条抽样 6 条持平） |
| **结论** | | **推荐** | 与保守等价 | 不推荐 |

### 3.3 三条反直觉结论（每条都有证据）

**① 保守与中度完全等价。**
两档跑出来的计划**逐条相同**：文件改名 54、引用处 241、引用文件 236、stem 字符净减 327、跳过原因分布 `{no-change:177, global-basename-collision:12, too-short:2, index-module:1}` 一模一样。
原因：本仓所有冗余 token 都由**直接父目录**表达，不存在"祖父目录说过、父目录没说"的跨层冗余。
**结论：没有理由为中度政策单开一档，也不该把它写成"更激进一点的选择"。**

**② 目录档收益是 0，不是"收益小"。**
27 个目录的冗余度全部为 0（1.3）。激进政策加 `--scope all` 跑完，`plan["dirs"] == []`，step-2 打印"纯改名完成：0 目录 / 69 文件"。
一级条目（三端 21 个：`client` 8、`common` 5、`server` 8）在激进档下 19 个目录条目 + 两个 `main.lua` 全部零改动（`git ls-tree` 前后 diff 为空）。
**结论：目录档与一级条目档只付成本、没有收益。**它们的成本见 4.2、4.3。

**③ 激进档多改 15 个文件、多省 94 个字符，换来 8 类新问题。**
激进档 69 个改名 vs 保守 54 个，stem 字符 −421 vs −327（多省 94 字符，即 2.8%），但：

| # | 问题 | 证据 |
|---|---|---|
| 1 | 缩写不在通行词表 | `adpt`（adapter）、`behav`（behavior）、`rt`（runtime）、`achv`（achievements）、`it`（integration） |
| 2 | 换词而非缩短 | `compendium_view` → `codex`（7 引用处），`codex` 还撞 Codex 工具语境 |
| 3 | 双缩写叠加 | `server/test/utility/runtime_adapter.lua` → `rt_adpt.lua` |
| 4 | 与所在目录前缀重复 | `server/runtime/server_runtime.lua` → `server_rt.lua`（36 引用处） |
| 5 | 同族规则反转 | `player_tree` 里 27 个文件去 `player`，唯独 `player_tree_sync.lua` → `player_sync.lua` 保留 `player`（因为全删只剩 `sync` 弱词） |
| 6 | `it_test.lua` 与编程语境 `it()` 混淆 | `client/test/integration_test.lua` |
| 7 | 通用词检索面变宽 | S1 抽样：`platform_shop` 7→23、`weapon` 10→120、`growth` 7→61、`message` 6→86 |
| 8 | 引用面最大的单点更泛 | `client/views/root_view.lua` → `root.lua`（46 引用处），`root` 在 SE 里还指节点根 |

**而且激进档在"模块表名跟随"打开之后直接挂门禁**：`test fast` = 1293 / **1**，失败在 `tests/native/studio_test_framework_test.lua:388`（"Studio 运行时测试框架与协议契约 runtime_ports_stop"）——该守卫硬编码了用例名 `runtime_ports_stop`，激进档把文件缩成 `rt_ports_stop_test.lua`，断言拿不到。这不是脚本 bug，是"缩写会撞上硬编码用例名"这一类风险的具体实例。

**结论：激进档不推荐整批采用。**它的唯一亮点（`player_tree` 族去 `player_`）保守档已经全部包含。

---

## 4. 分级清单

### 4.1 叶子文件档 —— 推荐

**54 个文件 / 0 个目录 / 241 处引用 / 236 个引用文件。**

分布：`client/views` 26 条（删 `view`）、`server/gameplay/player_tree` 21 条（删 `player`）、`client/store` 3 条（删 `client_store`）、`server/gameplay/shared` 2 条、`server/runtime` 1 条、`client/views` 之外 1 条。

| # | 旧路径 | 新路径 | 引用处 | 删掉的 token |
|---|---|---|---:|---|
| 1 | `client/views/root_view.lua` | `client/views/root.lua` | 46 | view |
| 2 | `client/views/unified_menu_view.lua` | `client/views/unified_menu.lua` | 14 | view |
| 3 | `client/views/fisherman_view.lua` | `client/views/fisherman.lua` | 9 | view |
| 4 | `client/views/reel_overlay_view.lua` | `client/views/reel_overlay.lua` | 9 | view |
| 5 | `client/views/main_hud_action_buttons_view.lua` | `client/views/main_hud_action_buttons.lua` | 8 | view |
| 6 | `client/views/story_view.lua` | `client/views/story.lua` | 8 | view |
| 7 | `server/gameplay/player_tree/player_life_vitals.lua` | `server/gameplay/player_tree/life_vitals.lua` | 8 | player |
| 8 | `client/views/compendium_view.lua` | `client/views/compendium.lua` | 7 | view |
| 9 | `client/views/main_hud_item_bar_view.lua` | `client/views/main_hud_item_bar.lua` | 7 | view |
| 10 | `client/views/squad_view.lua` | `client/views/squad.lua` | 7 | view |
| 11 | `client/views/guide_view.lua` | `client/views/guide.lua` | 6 | view |
| 12 | `client/views/hud_menu_view.lua` | `client/views/hud_menu.lua` | 6 | view |
| 13 | `client/views/main_hud_vitals_view.lua` | `client/views/main_hud_vitals.lua` | 6 | view |
| 14 | `client/views/message_view.lua` | `client/views/message.lua` | 6 | view |
| 15 | `client/views/platform_shop_view.lua` | `client/views/platform_shop.lua` | 6 | view |
| 16 | `client/views/ferry_view.lua` | `client/views/ferry.lua` | 5 | view |
| 17 | `client/views/survival_overlay_view.lua` | `client/views/survival_overlay.lua` | 5 | view |
| 18 | `server/gameplay/shared/shared_world_tree.lua` | `server/gameplay/shared/world_tree.lua` | 5 | shared |
| 19 | `client/views/attack_view.lua` | `client/views/attack.lua` | 4 | view |
| 20 | `client/views/grill_view.lua` | `client/views/grill.lua` | 4 | view |
| 21 | `client/views/loot_feed_view.lua` | `client/views/loot_feed.lua` | 4 | view |
| 22 | `server/gameplay/player_tree/player_behavior_kit.lua` | `server/gameplay/player_tree/behavior_kit.lua` | 4 | player |
| 23 | `server/gameplay/player_tree/player_inventory_ops.lua` | `server/gameplay/player_tree/inventory_ops.lua` | 4 | player |
| 24 | `client/store/client_store_sanitize.lua` | `client/store/client_sanitize.lua` | 3 | store |
| 25 | `client/views/cast_source_view.lua` | `client/views/cast_source.lua` | 3 | view |
| 26 | `client/views/dialogue_box_view.lua` | `client/views/dialogue_box.lua` | 3 | view |
| 27 | `client/views/fish_combat_view.lua` | `client/views/fish_combat.lua` | 3 | view |
| 28 | `server/gameplay/player_tree/player_effects.lua` | `server/gameplay/player_tree/effects.lua` | 3 | player |
| 29 | `server/gameplay/player_tree/player_inventory_actions.lua` | `server/gameplay/player_tree/inventory_actions.lua` | 3 | player |
| 30 | `server/gameplay/player_tree/player_projection.lua` | `server/gameplay/player_tree/projection.lua` | 3 | player |
| 31 | `server/gameplay/player_tree/player_weapon.lua` | `server/gameplay/player_tree/weapon.lua` | 3 | player |
| 32 | `server/gameplay/player_tree/player_weapon_shared.lua` | `server/gameplay/player_tree/weapon_shared.lua` | 3 | player |
| 33 | `client/views/camera_zoom_view.lua` | `client/views/camera_zoom.lua` | 2 | view |
| 34 | `client/views/rescue_view.lua` | `client/views/rescue.lua` | 2 | view |
| 35 | `server/gameplay/player_tree/player_growth.lua` | `server/gameplay/player_tree/growth.lua` | 2 | player |
| 36 | `server/gameplay/player_tree/player_life_combat.lua` | `server/gameplay/player_tree/life_combat.lua` | 2 | player |
| 37 | `server/gameplay/player_tree/player_tree_sync.lua` | `server/gameplay/player_tree/player_sync.lua` | 2 | tree |
| 38 | `server/gameplay/player_tree/player_weapon_combat.lua` | `server/gameplay/player_tree/weapon_combat.lua` | 2 | player |
| 39 | `client/store/client_store_binding.lua` | `client/store/client_binding.lua` | 1 | store |
| 40 | `client/store/client_store_inbound.lua` | `client/store/client_inbound.lua` | 1 | store |
| 41 | `client/views/gm_drawer_view.lua` | `client/views/gm_drawer.lua` | 1 | view |
| 42 | `server/gameplay/player_tree/player_achievements.lua` | `server/gameplay/player_tree/achievements.lua` | 1 | player |
| 43 | `server/gameplay/player_tree/player_inventory_extended.lua` | `server/gameplay/player_tree/inventory_extended.lua` | 1 | player |
| 44 | `server/gameplay/player_tree/player_inventory_operate.lua` | `server/gameplay/player_tree/inventory_operate.lua` | 1 | player |
| 45 | `server/gameplay/player_tree/player_inventory_world.lua` | `server/gameplay/player_tree/inventory_world.lua` | 1 | player |
| 46 | `server/gameplay/player_tree/player_life.lua` | `server/gameplay/player_tree/life.lua` | 1 | player |
| 47 | `server/gameplay/player_tree/player_life_actions.lua` | `server/gameplay/player_tree/life_actions.lua` | 1 | player |
| 48 | `server/gameplay/player_tree/player_life_controller.lua` | `server/gameplay/player_tree/life_controller.lua` | 1 | player |
| 49 | `server/gameplay/player_tree/player_quest.lua` | `server/gameplay/player_tree/quest.lua` | 1 | player |
| 50 | `server/gameplay/player_tree/player_tree_stages.lua` | `server/gameplay/player_tree/stages.lua` | 1 | tree,player |
| 51 | `server/gameplay/player_tree/player_weapon_throw.lua` | `server/gameplay/player_tree/weapon_throw.lua` | 1 | player |
| 52 | `server/runtime/runtime_ports.lua` | `server/runtime/ports.lua` | 1 | runtime |
| 53 | `server/gameplay/fish/fish_tree_lifecycle.lua` | `server/gameplay/fish/tree_lifecycle.lua` | 0 | fish |
| 54 | `server/gameplay/player_tree/player_gm_ops.lua` | `server/gameplay/player_tree/gm_ops.lua` | 0 | player |
| | **合计 54 条** | | **241** | |

收益：stem 字符 −327（−9.7%），平均 stem token 2.29→2.07，最长路径 57→53，p95 51→49，出货产品 −5253 B。
成本：diff 169 个文件 / 1560 行（54 改名 + 115 引用同步）；5 篇文档；门禁代码 0 处需要改（因为 `arch_policy.lua` 的分层绑定是**目录粒度**的，叶子文件改名不触发分层规则）。

**净收益判断：值得做。**理由是收益与成本都可测，且门禁侧零改造——这是三档里唯一做到"改 54 个文件、门禁一行不用改"的路径。

### 4.2 目录档 —— 不推荐

| 项 | 值 |
|---|---|
| 候选目录 | **0**（27 个目录冗余度全 0） |
| 激进政策下的目录改名数 | **0** |
| 若强行改，需要动的门禁 | `tools/arch_policy.lua` 的 `M.policy.levels` 目录 id 与 `forbidden` 前缀正则、`tests/native/guards/arch_policy_test.lua` 的命名空间夹具、`tools/size_baseline.txt`/`emmylua_baseline.txt`/`pcall_baseline.txt` 三份路径键基线、`source_guard_test.lua` 内联基线 |
| 一级条目若改，额外要动 | `tools/deploy_plan.lua` 的 `M.REALMS`/`M.MANIFEST`、`ship_manifest_guard_test`、**编辑器侧宿主目录** |

收益 0、成本最高。**不推荐。**

### 4.3 一级条目档 —— 不推荐

同上，且激进档实测 21 个一级条目**零改动**（`git ls-tree -d -r` 前后 diff 为空，19 个目录条目 + 两个 `main.lua` 只改了内容）。
这条已经是既有架构决策（ADR-0012 七层单向分层）的落点，再动会把 `ship_manifest_guard_test` 与编辑器同步一起拖进来。

---

## 5. 例外清单（明确不改 / 改了更差）

### 5.1 你举的两个例子：实测都没被改，原因是"弱词单飞"守卫

| 文件 | 删掉父目录 token 后剩什么 | 结果 |
|---|---|---|
| `server/runtime/server_runtime.lua`（36 引用处） | `server`（弱词） | **不改名** |
| `client/host/host_adapter.lua`（19 引用处） | `adapter`（弱词） | **不改名** |

这条规则写死在 `WEAK_STANDALONE` 里（34 个词），不是你和我谁的口味——是"删到只剩角色词，读者无法判断这是哪个模块"这一条可机器判定的判据。

### 5.2 同类被弱词守卫保住的另外 4 条（共 6 条，153 处引用）

| 文件 | 剩什么 | 引用处 |
|---|---|---:|
| `client/store/client_store.lua` | `client` | 51 |
| `client/views/view_util.lua` | `util` | 40 |
| `server/gameplay/fish/fish_tree.lua` | `tree` | 5 |
| `server/gameplay/player_tree/player_tree_sync.lua` | `sync` | 2 |

注意 `player_tree_sync.lua`：因为"全删只剩 `sync`"被拒，它退而只删 `tree`，变成 `player_sync.lua`——**同族 27 个文件去 `player`、唯独它保留 `player`**。这是一致性缺口，但改法只有两个：要么连 `sync` 一起接受（不好读），要么这条也不改（保留 `player_tree_sync.lua`）。我倾向后者，见 5.3。

### 5.3 建议从 54 条里人工剔除的 3 条

| 文件 | 现方案 | 剔除理由 |
|---|---|---|
| `server/gameplay/player_tree/player_tree_sync.lua` | → `player_sync.lua` | 同族规则反转，见上 |
| `server/runtime/runtime_ports.lua` | → `ports.lua` | `ports` 是通用词，S1 命中面 2→17（8.5×），检索精度明显下降 |
| `client/views/root.lua`（原 `root_view.lua`） | → `root.lua` | `root` 在 SE 语境里同时指节点根/仓库根，46 处引用是最大单点。若你更看重可读性，这一条最值得留 `root_view` |

剔除后 **51 个文件 / 225 处引用**，stem 字符 −309。这三条都是"实验能测出代价、但代价值不值得付要你定"的情况，所以我列在这里而不是自己拍。

### 5.4 原被 G1 撞名挡住的 12 条 → 松绑为 U1 后已全部解放

原严格口径（G1 全仓 basename 唯一）挡住了 12 条跨端成对概念：
`client/views/shop_view.lua`(9) / `blindbox_view.lua`(8) / `lottery_view.lua`(5) / `ground_loot_view.lua`(4) 与
`player_tree/player_platform_shop.lua`(2) / `player_lottery.lua`(2) / `player_grill.lua`(2) / `player_fisherman.lua`(2) / `player_blindbox.lua`(2) / `player_story.lua`(1) / `player_shop.lua`(1) / `player_compendium.lua`(1)。

2026-12-04 改采 **U1（同目录唯一）** 作为默认口径后，这 12 条全部放行，三端核心业务概念恢复对称：
- 三端对称：`shop`、`blindbox`、`lottery`（`client/views/*`、`common/cfg/*`、`server/gameplay/player_tree/*`）
- 双端对称：`compendium`、`fisherman`、`grill`、`ground_loot`、`platform_shop`、`story`

`rename_codemod.py` 仍保留 `--uniqueness global` 参数用于旧口径对照，并在每次 `--plan` 输出跨目录对称同名汇总清单（当前共 13 组：上述 9 组业务 + 4 组既有入口/测试）。

### 5.5 门禁后缀：4 条被反向保护

`server/host/save_host.lua`、`client/test/integration_test.lua`、`server/test/e2e_test.lua`、`server/test/integration_test.lua` —— 名字里带 `_host`/`_test`，删掉会让守卫静默失效，在对应门禁解绑前一律保留。

### 5.6 模块表名解绑文件名：允许调用点短别名（Import Aliasing）

原方案假设“模块表名必须逐字等于文件名 Pascal 化”，导致改文件名时 diff 从 319 行暴涨至 1560 行（5 倍），且一旦两端出现同名文件（如 `client/views/shop.lua` 与 `common/cfg/shop.lua`）必然强制撞名。

核查既有门禁 `tests/native/guards/naming_guard_test.lua`（L2 守卫）后确认：**门禁实际只要求 `local <Name> = require(...)` 的绑定名为 `PascalCase`，并未要求 `<Name>` 逐字等于文件名 Pascal 化。**
因此 2026-12-04 同步修订 `CODING_STANDARDS.md` 与 ADR-0034：
- 保持 `local <PascalCase> = require(...)` 区分模块/类型与 `snake_case` 局部变量；
- **允许调用点自定语义/消歧短别名**（如 `local ShopView = require("client.views.shop")`、`local ShopCfg = require("common.cfg.shop")`、`local Shop = require("server.gameplay.player_tree.shop")`）；
- `rename_codemod.py` 默认改为 `--module-name keep`（只同步 `require` 路径与字面量，不强制全局盲替换标识符），旧行为保留为 `--module-name follow`。

---

## 6. 「新增模块自动合规」规则与 SE 布局实测结论（已落定至 `CODING_STANDARDS.md`）

> **规则：新文件的 basename 只写"目录没说过的那一段"，用包路径限定语义，用门面展开子模块。**

### 6.1 SE 布局实机探针结论（2026-12-04，`sdk 9.0.315`，`play_session=053414e`）

在《钓鱼怎么这么危险啊喂！》编辑器与试玩服务端用临时探针实测（完整证据回填于 `docs/adr/0045-engine-undocumented-limits-and-self-managed-guards.md`）：
1. **Skynet 门面 + 同名子目录（`foo.lua` + `foo/sub.lua`）全链路通过**：`code validate --strict` 与 `code push` 无告警，`require("...foo")` 与 `require("...foo.sub")` 各自返回独立模块表且同键缓存稳定。
2. **`foo/init.lua` 与斜杠路径存在双实例化陷阱**：SE 沙盒移除全局 `package` 表，自定义 `require` 按**传入字符串字面量**做缓存，实测 `require("...probe_init") ~= require("...probe_init.init")`、`require("a.b") ~= require("a/b")`（同一文件被执行两次、状态分裂）。
3. **落定规则**：模块由单文件演进为多文件包时，统一采用 **`foo.lua`（公共门面）+ `foo/*.lua`（私有实现）**；**禁止**使用 `foo/init.lua` 作为业务包入口，全仓 `require` 一律使用点分路径。

### 6.2 四条可执行子句（松选择修订版）

| 子句 | 检查名 | 判据 | 示例 |
|---|---|---|---|
| ① 目录已表达的 token 不得再出现在文件名里 | `dir-token-redundancy` | stem 的 token 与直接父目录 token 相同（忽略单复数）则冗余 | `client/views/shop_view.lua` → `shop.lua` |
| ② 删到只剩角色词时保留原样 | `weak-standalone` | 删完后剩余 token ⊆ `WEAK_STANDALONE`(34 词) 则**不删** | `server/runtime/server_runtime.lua` 保持原样 |
| ③ 门禁识别后缀与 SE 保留名保护 | `reserved-suffix` + `E1` | `_host` / `_test` / `_spec` 在门禁解绑前保留；整名严禁撞 SE 内置服务名（ADR-0033） | `server/host/save_host.lua` 暂保留 |
| ④ 同目录唯一 + 调用点 PascalCase 别名 | `U1` + `L2` | basename 只需**同目录唯一**（允许跨端/跨层对称同名）；`require` 绑定保持 `PascalCase` 且允许语义短别名 | `local ShopView = require("client.views.shop")` |

规则的作用是**让存量不再增长**：现已先写入 `CODING_STANDARDS.md` 与 ADR-0034 约束新增代码，后续再视需要把前三项接入 `lua tools/cli.lua naming --check` 并分批拉平存量。

---

## 7. 执行方案

### 7.1 PR 拆分（3 个 PR）

| PR | 内容 | 文件数 | 门禁 | 回滚 |
|---|---|---:|---|---|
| **PR-0** | 工具：`tools/naming/path_audit.py`、`path_report.py`、`rename_codemod.py`、`run_prototype.sh` + `naming --check` 四条新检查（第 6 节） | 4 + 2 | 全绿 | 独立 revert，不影响源码 |
| **PR-1** | `client/` 侧 29 条改名（`views` 26 + `store` 3）+ 引用同步 | 约 90 | 全绿 | 独立 revert |
| **PR-2** | `server/` 侧 22 条改名（`player_tree` 21 + `runtime` 1）+ `shared` 2 条 + 引用同步 | 约 80 | 全绿 | 独立 revert |

顺序：**PR-0 → PR-1 → PR-2**。PR-0 先落地，后面的 PR 才有机器检查兜底；PR-1 与 PR-2 之间无依赖，可以并行评审。

### 7.2 每个 PR 内部必须是两个提交

1. **提交 A**：纯 `git mv`，`--no-verify`，`git diff --diff-filter=ACDM` 必须为 0 行（100% 相似度，`R100`）。
2. **提交 B**：内容同步（require / 命名空间 / 路径字面量 / 模块表 Pascal 名 / 门禁内联基线 / 文档）。

这样才能保证每个改名都是 100% 相似度的 `git mv`，`git blame` 与 `git log --follow` 不断链。

### 7.3 回滚

- 单个 PR：`git revert <PR-merge>` 一次回到改名前（提交 A 是纯改名，revert 即反向 `git mv`）。
- 单个改名：在提交 A 上 `git revert -n` 那一条路径，再跑一遍 `rename_codemod.py --verify` 确认残留为 0。
- 全量：`git revert` PR-2、PR-1，源码回到 `main`；PR-0 的工具可保留（只读度量，无害）。

### 7.4 落地时必须一起改的门禁/文档（已实测，共 5 篇文档 + 0 处门禁代码）

文档 5 篇：`.agents/skills/verify-se-fish/features/combat-and-survival.md`、`DESIGN.md`、`docs/adr/0045-…`、`docs/architecture.md`、`docs/research/SPOKE_ARCHITECTURE_REPORT.md`。
门禁内联基线（脚本自动改写，但要在 PR 里肉眼确认）：`tests/native/guards/source_guard_test.lua` 的 `RAW_WRITE_BASELINE` 7 条路径键、`tests/native/guards/arch_policy_test.lua` 的命名空间夹具、`tools/{size,emmylua,pcall}_baseline.txt`。

---

## 8. 决策状态（2026-12-04 更新）

| # | 问题 | 当前状态与依据 |
|---|---|---|
| ① | 唯一性口径：G1 全仓唯一 vs U1 同目录唯一 | **已定：U1 同目录唯一**。允许跨端/跨层对称同名，搭配调用点 PascalCase 语义别名消歧，已写入 `CODING_STANDARDS.md` 与 ADR-0034 |
| ② | 目录与一级条目要不要也改？ | **已定：不改**（目录侧冗余度全 0，一级条目受 `deploy_plan.lua` 与 `ship_manifest_guard_test` 锁定） |
| ③ | 模块长成多文件包怎么展开？ | **已定：`foo.lua` + `foo/*.lua`（Skynet 门面模式）**，禁用 `foo/init.lua` 与斜杠 `require`（SE 实机探针实证，见 ADR-0045） |
| ④ | 存量 66 条是立刻拉平，还是新代码先执行、存量按 PR-1/PR-2 分批迁？ | **已完成（#467）**：存量平铺去冗余与 9 对 Skynet 门面簇均已按两段式 `R100` 迁移落定；原 5.3 节争议项与不对称搭档最终定名为 `client/views/root.lua`、`server/runtime/ports.lua`、`server/gameplay/player_tree/{gm.lua,gm/ops.lua}`、`server/gameplay/player_tree/{tree_stages.lua,tree_sync.lua}` |

---

## 9. 附录：可复现

```bash
# 度量（只读，不写仓）
python tools/naming/path_audit.py --metrics
python tools/naming/path_audit.py --table --top 40
python tools/naming/path_report.py
python tools/naming/path_audit.py --history

# 原型（在独立 worktree 里跑）
git worktree add ../se-fish-wt/conservative -b naming/p-conservative main
cp tools/naming/{path_audit,path_report,rename_codemod}.py tools/naming/run_prototype.sh ../se-fish-wt/conservative/tools/naming/
cd ../se-fish-wt/conservative && bash tools/naming/run_prototype.sh conservative files

# 三档
BASE=main tools/naming/run_prototype.sh conservative files
BASE=main tools/naming/run_prototype.sh medium       files
BASE=main tools/naming/run_prototype.sh aggressive   all
```

原型产物（日志、计划 JSON、度量快照）在 `D:/dev/naming-audit/{conservative,medium,aggressive,inventory}/`。
