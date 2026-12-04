# 开发工作流

修改代码、运行测试、同步宿主、操作编辑器或整理过程产物前，读取本文。

## 工具链

### 运行前提

- **Lua 解释器。** 统一使用 Lua 5.4，命令名为 `lua`。执行前可用 `lua -v` 核对；遇到 `attempt to assign to const variable` 先检查是否误用了 Lua 5.5。
- **busted 环境。** `test` 子命令依赖 PATH 上的 `busted`。用 Git Bash 执行 `luarocks --local install busted` 安装，并将 `%APPDATA%\luarocks\bin` 加入 PATH。
- **平台基准。** Windows 原生是测试、覆盖率与 CRAP 的标准环境（CI 运行 `windows-latest`）；macOS 未做实机验证。
- **仓库与编辑器边界。** 日常操作以 `lua tools/cli.lua`（仓库侧）与 `editor-cli`（编辑器侧）为一等入口。本仓默认不做 VS Code Eggitor 插件开发，插件仅用于导出 `data/`（[ADR-0042](../adr/0042-no-plugin-dev-data-export-only-exception.md)）。
- **编辑器实测与授权。** `editor-cli` 的项目实测坑与风险步确认规则见 [编辑器 CLI 取证](editor-cli.md)，操作编辑器前先读。

### 仓库 CLI 与关键坑

完整子命令清单与参数以 `lua tools/cli.lua --help` 和 `lua tools/cli.lua <子命令> --help` 为准。下方只记工具不会主动提示的约定与坑。

- `worktree-init` / `git-hook-init`：新建 worktree 后在根目录运行一次 `lua tools/cli.lua worktree-init`，安装或升级本地 `pre-commit`（提交前按序运行 `test guards`、`size`、`emmylua`，已有非本仓 hook 不覆盖）。
- `deploy`：仓库到宿主目录的唯一同步路径（[ADR-0017](../adr/0017-windows-native-only.md)）。编辑器未打开本图或 `editor-cli` 不可用时退出码仍为 0，但这只代表磁盘已镜像，地图内存仍是旧代码。脚本与人工一律以末行 `editor_verified=true` 或 `editor_verified=false reason=<原因>` 判读；跳过时在打开编辑器后重跑 `deploy` 补推。
- `sync`：将宿主目录的 API 存根与 `data/` 回灌仓库，不回灌 `eggy.json` 与三端 `packages/`。
- `screenshot`：截图取证唯一入口（替代 `editor-cli` 原生截图，避免虚拟屏黑帧或旧帧）。取证前先执行 `--info`，详见 [编辑器 CLI 取证](editor-cli.md)。
- `docs`：`docs search <查询>` 离线检索 `.toolcache/se-manual/`。缓存为空时先执行 `docs sync`（依赖 PATH 上的 `curl`）。
- `acceptance`：验收矩阵入口见 [条款矩阵](../acceptance/README.md)，接手先读 [交接说明](../acceptance/handover.md)。
- `ability-presets` 与官方包：升级、直调接口与编辑器预设依赖见 [官方包接入参考](../packages-reference.md)。
- `naming` / `emmylua` / `size`：口径分别见 [ADR-0034](../adr/0034-self-written-code-snake-case.md)、[ADR-0038](../adr/0038-emmylua-agentic-coding-quality-gate.md) 与 [ADR-0041](../adr/0041-token-budget-gate.md)。

### 宿主目录与 eggy.json

- 宿主目录默认为 `C:/Users/<用户名>/Desktop/dev/eggy/LuaSource_钓鱼怎么这么危险啊喂！`。需要覆盖时设置环境变量 `EGGY_WORKSPACE` 为正斜杠 Windows 路径，空串视作未设置。
- 仓库检出与宿主目录分开管理，只经 `deploy` 与 `sync` 往来。
- `code init` 绑定写在宿主目录的 `eggy.json`。仓库根的 `eggy.json` 只保留 `{"isSEMap": true}`，由 `tests/native/guards/eggy_json_guard_test.lua` 守卫。
- 手动调用 `editor-cli code *` 时传 `--workspace <宿主目录>`，否则会报 `CODE_BINDING_INVALID`。

### 试玩起停

试玩起停执行 `editor-cli play start`、`editor-cli play stop` 或 `editor-cli play restart`。命令成功只表示请求已提交，必须轮询 `editor-cli status --json` 直到 `in_game_runtime` 或 `edit_mode` 符合预期后再继续。

### 测试车道

车道配置真源在根目录 `.busted`，共享初始化在 `tests/native/helper.lua`。

| 车道 | 命令 | 覆盖目录 | 用途 |
|---|---|---|---|
| `fast` | `lua tools/cli.lua test` | `tests/native/`、`tests/native/guards/` | 日常迭代默认车道 |
| `full` | `lua tools/cli.lua test full` | `fast` 加 `tests/native/slow/`、`tests/native/spec/` | 收尾全量校验 |
| `guards` | `lua tools/cli.lua test guards` | `tests/native/guards/` | 仓库不变量门禁 |
| `spec` | `lua tools/cli.lua test spec` | `tests/native/spec/` | 验收条款黑盒断言 |
| `mutate` | `lua tools/cli.lua test mutate` | `tests/native/`、`tests/native/spec/` | 变异测试专用车道（不含 `guards` 与 `slow`） |

共享夹具放在 `tests/support/`，手工探针放在 `tests/probes/`（不入任何车道）。

并行执行加 `--jobs N`（1 到 8，12 逻辑核下 8 路后收益饱和）。`tests/native/slow/` 写固定路径，并行模式下仍自动串行。开启 `--jobs` 时，`--` 之后只传 busted 选项，不传 ROOT 路径。

**Studio 运行时测试（双轨互补，[ADR-0047](../adr/0047-adopt-studio-runtime-test-framework.md)）。** 离线 `busted` 继续承担全部 `UNIT`、守卫、离线多连接与条款黑盒断言；真实 SE 试玩 VM 内的 `INTEGRATION`（`server/test/integration_test.lua`、`client/test/integration_test.lua`）与跨端 `E2E`（`server/test/e2e_test.lua`、`client/test/e2e_client.lua`）由三端 `*/test/` 承接（不建 Studio `UNIT` 业务入口，双层 `RunService:IsStudio()` 守卫与 QA 存档槽前提）。宿主机统一通过 `.agents/skills/verify-se-fish/scripts/playtest_ctl.lua` 触发并按 `play_session` 轮询解析 `[TEST][...]` 结构化日志：

```sh
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test <framework|framework-server|framework-client|server-int|client-int|e2e|e2e-start|e2e-stop|e2e-diag> [suite] [--timeout <sec>]
```

### 试玩存档隔离

试玩验收一律使用 QA 存档槽，不写入正式存档。

1. 会话开始且试玩前，执行 `lua tools/cli.lua qa-slot new`。
2. 执行 `lua tools/cli.lua deploy`，把槽位配置镜像进宿主目录并同步到编辑器。
3. 会话内保持同一槽位，同槽重进时不重新执行 `new`。
4. 切回正式存档配置时执行 `lua tools/cli.lua qa-slot off`，该命令只切配置，不删存档。

存档 key 的拼接真源在 `server/host/save_host.lua`。

## 测试纪律

- **试玩优先。** 复杂玩法改动以编辑器 E2E 试玩证明可用，操作流程见技能 `verify-se-fish`。每次试玩保留可重跑的触发步骤（`input` 命令或探针文件）与对应证据（`log grep` 命中行、截图路径）。
- **用例准入。** 测试只保留两类。第一类是行为用例，覆盖分支、边界与失败路径。第二类是跨真源守卫，校验 `data/`、`GameCfg` 与代码间的 ID 引用和表间绑定。复述实现或配置、跨文件重复覆盖、以及只测 `tests/support/` 或 `tools/` 自身而无业务用例消费的基架自测一律删除，删时记一行「原拦哪种失败 / 现由谁接手」。
- **门禁归属。** 拦截仓库不变量的测试（如 `arch_policy_test`、`eggy_json_guard_test`）一律放在 `tests/native/guards/`，不计入验收基线。
- **控制测试墙钟。** busted 单计时 tick 为 15.6 ms，减墙钟靠合并或精简测试文件、缩小循环规模，而不是删单条用例。参数矩阵采用两两覆盖替代全组合。断言消息只在失败分支拼接（`if not cond then fail(fmt, ...) end`），避免通过的断言反复调用 `string.format`。

## 按改动选测试

不跑 `full` 时，按下面五条判定式从上到下匹配，先命中先执行，判不清直接跑 `full`。原始测量数据与对拍过程见 [#395](https://github.com/qinyuanj/se-fish/issues/395)。

| 序号 | 改动范围 | 必跑 | 可跳过 | 跳过代价 | 补证责任 |
|---|---|---|---|---|---|
| 1 | 仅改 `docs/**/*.md` 或根 `README.md` / `AGENTS.md` / `GLOSSARY.md` / `CODING_STANDARDS.md` | `test guards` | `fast`、`slow`、`spec` | 零代码行为验证，仅校验文档与矩阵不变量 | PR 作者贴 `guards` 结果并确认无代码 diff，CI 走同一快速路径 |
| 2 | 仅改 `tests/` | 改动文件所属车道（`slow` 用 `busted tests/native/slow`）；改 `tests/support/` 时加跑全部消费车道 | 其余车道 | 遗漏夹具消费方时失败延后至 CI | 作者列出消费方与所跑车道，CI `full` 兜底 |
| 3 | 仅改三端单侧文件，均在 `fast` 覆盖集内，且不命中第 4 条（限本地迭代） | `test fast` | `spec`、`slow` | 不验跨端契约与工具链 transport，#395 对拍漏 42.9% 受影响用例 | 本地由作者记录；开 PR 前补 `full` 或由 reviewer 书面接受风险 |
| 4 | 触及 `common/` 共享件、`server/gameplay/`、`server/host/`、`server/rules/`、`server/runtime/`、`tools/`、`policy.edn`、`.busted`、`tests/support/`，或同时改两端以上 | `test full` | 无 | 无 | CI `full` |
| 5 | 结论冲突、选择集为空、选集耗时接近 `full` 或新目录未登记 | `test full` | 无 | 无 | CI `full` |

**不按模块维护自动选测表的原因。** #395 实测 192 个测试文件、1653 个用例（8 路并行下 `full` 13.56 s、`fast` 6.38 s、`guards` 3.50 s）。基于依赖闭包的选测原型对拍召回 85.2%，但选出用例耗时 13.57 s，与 `full` 持平。省时间只在纯文档（3.5 s）与本地迭代（6.4 s）成立。

判定式只决定当下跑哪条离线 `busted` 车道，不改变 [完成判据](#完成判据) 对 `full` 的要求。当改动触及真实引擎运行时、双端协议（`RemoteEvent` / `ClientStore` / `SaveHost` / `PlayerShop`）或三端 `*/test/` 本身时，在完成离线车道与 `lua tools/cli.lua deploy` 后，应在隔离 QA 存档槽试玩态补跑对应的 `playtest_ctl.lua studio-test`（`framework` / `server-int` / `client-int` / `e2e`）；视觉/手感/贴地类改动仍须配合 `verify-se-fish` 真实输入与 `lua tools/cli.lua screenshot` 截图取证。

### full 通过不能证明什么

- **不证明实机可玩。** 离线单测全绿后仍可能存在宿主对象判定、注入或 UI 渲染问题，必须以试玩取证。
- **不证明覆盖率或断言质量。** 覆盖率只说明代码执行过，`.metrics/mutate/` 中尚有旧路径死快照。
- **不证明 `test slow` 可经 CLI 单跑。** `tests/native/slow/` 覆盖 `tools/deploy.lua`、`tools/sync_plan.lua`、`tools/qa_slot.lua` 的真实子进程路径，但 `lua tools/cli.lua test slow` 会以未知车道退出 2，只能随 `full` 运行或直接执行 `busted tests/native/slow`。
- **不证明验收条款已取证。** 条款矩阵与证据文件是独立真源，`full` 绿不等于 `docs/acceptance/` 条款完成取证。

### 待决

以下两项由人决定，本文不代作选择。

- 允许在什么风险下跳过 `full` 直接开 PR（#395 实测除纯文档外自动选测既不省时又漏约 15%）。
- `slow` 车道的去留（修成可单跑、并入 `guards` 或删除）。

## 完成判据

代码改动按顺序完成下表全部适用项才算交付完成。

| 检查 | 通过条件 |
|---|---|
| `lua tools/cli.lua test full` | 含 `slow` 与 `spec`，退出码 0，末行匹配 `N successes / 0 failures / 0 errors / 0 pending : T seconds` |
| `lua tools/cli.lua size` | 退出码 0，无 `tools/size_baseline.txt` 外超限文件，且满足 `tools/repo_budget_baseline.txt` 三级体积预算 |
| `lua tools/cli.lua emmylua` | 退出码 0，无 `tools/emmylua_baseline.txt` 外诊断 |
| `lua tools/cli.lua deploy` | 末行 `editor_verified=true`；随行 `code validate` 返回 `ok=true`、`data.valid=true`、`data.is_se_map=true`，`data.issues` 与 `meta.warnings` 为空 |
| 试玩取证 | 运行时、界面或场景改动具备可重跑步骤、截图与日志证据；本轮 `log trace` 无错误 |
| `/code-review` | 开 PR / 合入 `main` 前必须对 `<基线>...HEAD`（未提交时用 `git diff <基线>`）完成 Standards + Spec 双轴审查，并在 PR 正文或评论留存结论，不得跳过直合；硬性违规已修复或在交付说明逐条列明 |
| 引擎边界回填 | 凡经 SE 实机探针定位的引擎未公开行为，随同一 PR 回填 [ADR-0045](../adr/0045-engine-undocumented-limits-and-self-managed-guards.md) |

### CI 与合并

- PR 与 `push(main)` 由 [test.yml](../../.github/workflows/test.yml) 的单一 `full` job 校验（PR 页面显示 `test / full`），它是 `main` 唯一的 required status check。纯文档 PR 在同一 job 内走 `guards` 快速路径。
- 开 PR / 合入 `main` 前须满足上节「完成判据」的 `/code-review` 与引擎边界回填要求，不得跳过直合，亦不留口头结论。
- 多写手并行修改代码时必须使用隔离工作区（`workspace="share"` 或独立 git worktree），避免跨切片 `emmylua` / `size` 基线与工作树状态互相干扰。
- 合并前确认 `mergeStateStatus` 为 `CLEAN`，`pending` 与 `blocked` 均不算通过。
- 叠栈 PR 合并底层分支时保留基分支，待上层 PR 改基到 `main` 或合入后再删。GitHub 删除基分支会直接关闭下游 PR，且重建同名分支无法重开（#326 实测）。

## 架构图与质量工具

架构图与质量工具共用 DSH 的 `dsh-uml-viewer` 插件面板。两者产物均属可重算的派生缓存，不作为仓库权威真源。

- **架构图。** 分层与依赖的权威真源在 `tools/arch_policy.lua` 与三端源码本身；根目录 `policy.edn` 与生成图 `docs/uml/se-fish.edn`（由插件 `uml_ir` 生成，不手编）仅作可视化投影，受三级体积预算的非知识类趋零基线约束。六层正式业务架构（含 L0 共七秩）与依赖门禁见 [架构分层与依赖门禁](../architecture.md)。
- **质量工具与发起方式。** `uml_crap`、`uml_mutate`、`uml_dry` 只出报告、不设 CI 门槛，业务范围真源在 `uml-quality.json` 与 `policy.edn`（定义见 `GLOSSARY.md`「Business scope」）。`uml_crap` 与 `uml_dry` 复核函数复杂度与重复度，agent 按需直接调用；`uml_mutate` 一轮变异测试最耗时并写入 `.metrics/mutate/` 缓存，调用前取得用户确认，未确认时在交付说明列为待人工发起项。`dsh-uml-viewer 2.0.0` 已默认采用 `target/mutation-workers` 隔离拷贝（不修改工作树），标准命令为 `uml-viewer.exe mutate --busted-task mutate --select-specs --max-workers 6 <file>`；日常复验优先附加 `--lines`、`--changed`、`--since-last-run` 或 `--reuse-coverage` 做增量验证，避免无脑对高点位模块跑全量。
- **产物目录。** `.metrics/` 仅为按需生成的非权威质量快照缓存（受 `tools/repo_budget_baseline.txt` 趋零棘轮约束，不得扩增），`target/` 放覆盖率与 mutation worker 临时文件并已忽略。无函数定义的配置或转发模块不生成 mutation 快照。

质量工具复核以当次实时运行输出及测试结果为准，不把 `.metrics/` 历史快照当作权威依据。

| 工具 | 参考标准 | 处置 |
|---|---|---|
| `uml_crap` / crapper | 单函数 CRAP 低于 10 | 拆分函数或补行为用例后重跑 |
| `uml_dry` / dryer | 重复 rank 达到 `uml-quality.json` 的 `dryerOptions` 阈值（当前 0.82） | 消除重复；调整阈值需单独决策并同步机器真源 |
| `uml_mutate` / mutator | 覆盖未测路径、杀死存活变异、删除死代码 | 只认路径仍有效的快照，忽略改名前的死路径 |

## 产物归属

- **过程产物。** 调研全文、验证台账、验收记录、开发计划与动作日志贴入对应 issue 评论或交付说明，不在仓库另建日志文件。
- **长期文档。** `docs/` 只留长期参考（术语、技术难点、ADR、跨轮调研）。放入 `docs/research/` 的文档必须在 `AGENTS.md`、`docs/agents/` 或 ADR 留一条指针，`doc_link_guard_test` 会拦截零引用调研文档。
- **临时文件。** agent 手工生成的中间文件与草稿放在仓库 `tmp/`，任务结束时删除本任务产生的文件。脚本自建的目录由脚本自行清理。
- **交接授权台账。** 交接或续接摘要必须附授权台账，逐条写明「用户授权原文 → 覆盖动作 → 已用完 / 未用」。写不出原文的动作按未授权处理，续接方须重新确认。部署、试玩、地图保存与重开免授权（见 [编辑器 CLI 取证](editor-cli.md)），不入台账。

## 工程用语

本节定义工作流专用词。玩法领域术语与 `Business scope / 业务范围` 以 `GLOSSARY.md` 为准。

| 术语 | 含义 | 禁用词 / 边界 |
|---|---|---|
| **se-fish** | 本图的 Lua 源码仓库 | 无 |
| **Checkout / 仓库检出** | 本仓 git 工作树（含 worktree），唯一运行 Lua、测试与工具链的位置；仓内用相对 `/` 路径，仓外写盘符加 `/` | 开发端、本机、repo copy |
| **Host directory / 宿主目录** | 编辑器 `code init` 绑定的本地 Lua 工程目录，根有 `eggy.json` | 部署端、本机、deploy target |
| **部署树** | 镜像进宿主目录的仓库根 `client/`、`common/`、`server/` | 源码树（指仓库全部时） |
| **Seam / 接缝** | 不改调用处源码即可切换行为的位置，声明时须配对启用点（`Enabling Point`）且至少有两个适配器；本仓工具链唯一实例为 `tools/seam.lua`（[ADR-0017](../adr/0017-windows-native-only.md)） | 勿把无外部依赖的被测入口、`ACL`、`Fake`、`Spy`、`Fixture`、`Harness`、`Probe` 统称为接缝 |
| **Test lane / 测试车道** | `.busted` 定义的五条离线测试任务（`fast` / `full` / `guards` / `spec` / `mutate`） | 验收车道、代码收尾门、lane（单独用）、test suite、test group |
| **Studio runtime test / Studio 运行时测试** | 物理位于三端 `client/test/`、`common/test/`、`server/test/`、在 SE 编辑器试玩 VM 内执行的 `INTEGRATION` 与跨端 `E2E` 测试（[ADR-0047](../adr/0047-adopt-studio-runtime-test-framework.md)），由 `playtest_ctl.lua studio-test` 调度 | 勿与离线 `busted` 测试车道混称，亦不替代真实视觉截图取证 |
| **Ratchet / 棘轮** | 单向只收紧或只抬升的门禁基线（如验收已取证数、EmmyLua 诊断、文件 token 预算） | 阈值、配额、budget、上限 |
| **Production save / 正式存档** | 线上玩家存档，QA 试玩不得写入 | 主存档、线上档、main save |
| **QA save slot / QA 存档槽** | `qa-slot` 生成的隔离试玩槽位 | 验收存档槽、acceptance-slot、沙盒存档、sandbox save、test save |
| **Save key / 存档 key** | 存档键值，拼接真源在 `server/host/save_host.lua` | 存档 ID、档位号、save id |
| **quality gate** | `dsh-uml-viewer` 质量工具的快照发布与记录规则，只出报告不设门槛 | 无 |
