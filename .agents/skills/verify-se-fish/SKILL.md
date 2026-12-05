---
name: verify-se-fish
description: |
  驱动《钓鱼怎么这么危险啊喂！》（se-fish，蛋仔派对 SE 地图）完成可复现的单人试玩与多人规则验证。
  当需要启动/检查试玩、按玩家路径操作钓鱼/战斗/商店/烧烤/背包/菜单/存档重进、运行多人离线多连接代码路径、单窗调试插件 AI 排障、编辑器本地多人测试（多客户端窗口）联调或共建/真实设备复验、以及留存可追溯取证产物（日志+截图）时启用。
---

# verify-se-fish — 单人试玩与多人验证指南

本技能面向冷启动接手验证任务的 agent，提供驱动《钓鱼怎么这么危险啊喂！》（SE 状态同步地图）真实试玩运行时与离线测试车道的标准流程。所有命令均来自本仓库实测（基于 Lua 5.4、`tools/cli.lua` 与 `editor-cli 0.20.20`）；多人能力边界以 [ADR-0044](../../../docs/adr/0044-editor-local-multiplayer-and-ai-playtest.md) 为准。

## Surface & Isolation（交互面与隔离边界）

| 层次 | 交互面 | 适用范围 | 证据级别（见 [evidence-levels.md](../../../docs/acceptance/evidence-levels.md)） |
|---|---|---|---|
| **单人真实试玩** | 蛋仔派对世界版（SE）PC 编辑器试玩运行时（真实 EUI + 3D 场景 + 服务端权威 Lua），`play start` 单客户端 | Solo clear 玩法闭环、手感、UI 可读性、贴地/净空、退局重进恢复 | C 级（试玩观察）与双端探针 |
| **L1 离线多连接夹具** | 仓库根 `lua tools/cli.lua test spec` 与 `tests/probes/local_link_runtime.lua`（`tests/support/local_link.lua`） | 数值、路由、原子结算、8～10 条虚拟连接的小队/PK/抢救/共享世界代码路径，全自动回归 | A 级（黑盒断言）与 B 级（时序探针） |
| **L2 单窗调试插件 AI** | 单客户端试玩中顶部 **调试插件 → AI → 添加AI / 切换AI** | 单人开发期快速排障：多人站位、角色切换、交互入口是否出现 | 仅排障；能否用于 C 级取证待 ADR-0044 首轮探针钉死 AI 的 `Player` 与网络身份语义，钉死前**不记 C 级** |
| **L3 本地多人测试（多窗口）** | 编辑器 UI **测试 → 测试页签 → 本地多人测试**（设客户端数量，如 2）→ **开始**，多个独立客户端窗口进入同一会话 | 多端 HUD 布局、2 米邀请、安全区与 PK 边界、他人抢救、双端 `RemoteEvent` 收发 | C 级（多人试玩观察，[09-multiplayer-rules.md](../../../docs/acceptance/09-multiplayer-rules.md) `9-23`～`9-25` 主路径） |
| **L4 共建多人测试 / 真实平台** | 编辑器 **共建多人测试**、真实线上房、真实多账号与真实设备 | 真实多账号存档限流、跨设备网络、8 人以上真实并发容量 | 发布前签署（[生产开关台账](../../../docs/acceptance/production-switches.md) 第 7、10 项） |

### 强制隔离与边界约定

1. **单实例互斥**：同地图同时只允许一个 agent 驱动同一个编辑器试玩实例。检测到多实例时（`editor-cli editor-instances list --json`），所有 CLI 命令必须显式带 `--editor-instance <pid|port|地图名>`，绝不盲目覆盖他人的试玩会话。
2. **存档槽隔离**：试玩前必须使用独立 QA 存档槽（`lua tools/cli.lua qa-slot new` 或指定既有 QA 存档槽）再执行 `lua tools/cli.lua deploy`，禁止在 `QaSlot == ''` 的正式存档上做破坏性试玩。
3. **多人四层边界（[ADR-0044](../../../docs/adr/0044-editor-local-multiplayer-and-ai-playtest.md)）**：
   - **CLI 启动边界**：`editor-cli 0.20.20` 的 `play start`（及 `Editor.RunGame`）只起单客户端，无人数/机器人参数；不要猜测 `--players 2` / `--bots` 等不存在的选项。L3 多窗口必须由人在编辑器 UI 点一次 **测试 → 测试页签 → 本地多人测试 → 开始**；agent 无法自行启动时，请用户点击后再接手驱动。
   - **L1 不被替代**：离线多连接夹具（`tests/native/spec/19_multiplayer_local_link_test.lua`、`09_pk_damage_filter_test.lua`、`09_rescue_test.lua`、`server_squad_314_test.lua`、`client_squad_314_test.lua` 及 `tests/probes/local_link_runtime.lua`）继续承担 8～10 连接规模的 A/B 级回归，只宣称**代码路径已验证**，**离线通过不冒充 C 级**。
   - **禁止 NPC 冒充玩家**：业务脚本 `World:CreateUnit` 生成的 `EggyUnit` NPC 不进 `Players:GetPlayers()`、没有真实 `UserId`，任何一层都不得用它充当第二玩家。
   - **C 级多人条款**（`9-23`～`9-25`）以 L3 本地多窗口取证为主路径；L3 未启动（服务端探针 `count < 2`）时如实报告 `blocked`，禁止用单客户端、L2 AI 或 NPC 充数。
   - **容量不越界**：本地双窗口 / 三窗口只证明多端交互，**不宣称 8 人以上真实容量通过**；真实容量、真实多账号与跨设备网络归 L4（生产开关第 7、10 项）。
4. **与 `eggy-se-lua-test-automation` 的深度协作与本仓覆写（[ADR-0047](../../../docs/adr/0047-adopt-studio-runtime-test-framework.md)）**：
   - **双轨互补与测试分层映射**：
     - `UNIT`（纯规则单元测试与守卫）↔ `lua tools/cli.lua test fast` / `test spec`（A 级，宿主机 `busted`；不建 Studio `UNIT` 业务入口，`common/test/framework_test.lua` 仅作底座自测）；
     - `INTEGRATION`（单端/仿真集成）↔ 离线 `local_link` 多连接夹具（B 级）、Studio 运行时单端集成测试（`server/test/integration_test.lua`、`client/test/integration_test.lua`，经 `playtest_ctl.lua studio-test server-int|client-int` 触发）以及试玩内按需探针 `tests/probes/*_runtime.lua`（直调单端模块绕过了客户端 UI 与 `RemoteEvent:FireServer`，只证明单端运行时行为，**不得冒充正式跨端 E2E 或 C 级**）；
     - `E2E`（正式跨端闭环 + 视觉截图）↔ Studio 运行时跨端 E2E 套件（`server/test/e2e_test.lua` + `client/test/e2e_client.lua`，经 `playtest_ctl.lua studio-test e2e` 触发，走真实 `RemoteEvent` 与 `ClientStore` 联动并自动逆序还原基线）与真实客户端输入/视觉取证（`input`、EUI 按钮、双端探针 + `lua tools/cli.lua screenshot`，C 级）。**自动化协议断言不替代真实触控点击、构图/贴地/遮挡审图与截图取证**。
   - **物理同树、门禁隔离红线（原 ADR-0046「严禁将外部测试框架拷入三端部署树」旧覆写已被 [ADR-0047](../../../docs/adr/0047-adopt-studio-runtime-test-framework.md) 取代）**：
     - `common/test/{framework,fixtures,runner,framework_test}.lua` 原样零改动拷贝，`server/test/` 与 `client/test/` 承载本仓 `INTEGRATION` / `E2E` 套件，由 `tools/deploy_plan.lua`、`tools/arch_policy.lua`（Rank 7 L0 + `no_studio_test_imports`）、`uml-quality.json`、`tools/repo_budget.lua`（`dev-studio-tests` 256 KiB）与命名/源码/EmmyLua 精准豁免五项门禁隔离；
     - 服务端零侵入；客户端仅在 `RunService:IsStudio() == true` 时于 `_G.ClientSpoke` 暴露只读 `services`；所有运行时测试模块均具双层 `RunService:IsStudio()` 守卫与 QA 存档槽硬前提，严禁正式业务反向 `require` 测试层，严禁就地修改 `common/test/` 上游底座。
   - **SE 运行时沙箱与日志轮询纪律**：
     - 试玩沙箱内 `io`、`os`、`package`、`loadfile`、`dofile` 均为 `nil`（仅 `require`、`math/string/table`、`pcall/print`、`game:GetService` 可用）；任何仅限编辑器试玩的诊断逻辑须先校验 `game:GetService('RunService'):IsStudio()` 为 `true`；客户端/服务端探针全文不含双引号字符（统一单引号，转义双引号用 `\034`）；
     - `exec` 返回 `lua command submitted` 仅代表异步入队（**提交成功 ≠ 执行完成 ≠ 通过**）；探针须输出配对的 `<TAG> SUMMARY ...` 与 `<TAG> END ...`（字段值做百分号编码并剥除 SE 日志行外层包裹双引号），外层按 `play_session + realm + nonce` **有界轮询（Bounded Predicate Polling）** 等待 `END` 行，未见 `END` 一律判 `UNOBSERVED` / 未完成，严禁盲睡固定毫秒或凭半截日志判通过；涉及状态复位的闭环建议在同一 `play_session` 连续跑两轮确认无残留连接或脏状态。
   - **工具链强制覆写**：
     - 截图**一律用 `lua tools/cli.lua screenshot`**，不用 `editor-cli screenshot`（虚拟屏下会产出黑帧或旧帧，见 [editor-cli.md](../../../docs/agents/editor-cli.md)）；
     - `editor-cli code diff` 必须显式传 `--workspace <宿主目录>`，日常同步统一走 `lua tools/cli.lua deploy`；
     - 证明玩家行为优先走真实玩家路径，**禁止**调用内部 setter 或通过 `GameCfg.Debug` / GM 跳过步骤却宣称玩家路径通过。

---

## Launch（启动与就绪判据）

先设定 CLI 变量（Git Bash 示例；多实例时所有 `$CLI` 命令加 `--editor-instance <pid|port>`）：

```bash
CLI="$USERPROFILE/.eggitor/cli/editor-cli.exe"
```

### 路径 A：单人真实试玩启动（从干净 QA 存档槽到可用态）

```bash
# 1. 记录当前存档槽，便于 Cleanup 时原样恢复
lua tools/cli.lua qa-slot status

# 2. 创建隔离 QA 存档槽（复测同槽重进时改用 qa-slot set <槽名>）
lua tools/cli.lua qa-slot new

# 3. 镜像三端源码到宿主目录并推送至编辑器（含 validate -> code push -> code diff）
lua tools/cli.lua deploy

# 4. 确保编辑器已打开本图（若已在试玩态请直接看 Doctor）
lua tools/cli.lua editor open

# 5. 启动试玩并等待真正就绪（必须带 --wait-ready）
"$CLI" play start --wait-ready --wait-timeout 60 --json
```

**就绪判据（Ready ≠ 进程活着）**：
- `play start --wait-ready --json` 返回成功（SE 校验探针 `ready_probe=player_state_rpc+se_loading_complete_log`），记下输出的 `play_session`。
- 切勿等待 `status.ready == true`——在试玩中 `status.ready` 永远为 `false`（它代表「编辑态可编辑」）。
- 试玩就绪的真实判据是：**`status.in_game_runtime == true` 且 `status.editor_state == "playing"`**，且 `"$CLI" input state --json` 返回 `success: true` 与合法 `position`，且服务端只读探针 [probe_online_players.lua](scripts/probe_online_players.lua) 输出配对的 `SUMMARY ... runtime=true`、`save=ready` 与 `END`。
- **新档首入必经状态**：全新 QA 存档槽首次进入试玩时，`active_modal` 会自动打开无关闭键的开场剧情 `ScreenStory`（锁住主 HUD），须点击底部 `BtnStoryConfirm`（「下一段」→「已读，开始钓鱼」）完成 `StoryRead` 后才进入常规主 HUD。

### 路径 B：离线单人/多人代码路径启动

无需编辑器即可运行（要求 `lua -v` 为 `Lua 5.4`，且 `busted` 在 PATH 上）：

```bash
lua -v
lua tools/cli.lua test spec --jobs 4
lua tests/probes/local_link_runtime.lua
```

> Windows PowerShell 下运行带 `--jobs` 的并发测试时直接重定向到日志文件（`> out.log`），不要接 `Tee-Object` 管道，以免子进程句柄继承导致挂起。

### 路径 C：L3 本地多人测试（多客户端窗口）启动

`play start` 只能起单客户端；多窗口须在编辑器 UI 手动启动（ADR-0044）：

1. 完成路径 A 的第 1～4 步（隔离 QA 存档槽 + `deploy` + 编辑器已开图），确认编辑器处于编辑态（`doctor.lua` 显示 `edit_ready`）。
2. 在编辑器顶部工具栏点 **测试** 下拉 → **测试** 页签 → **本地多人测试**，设客户端数量（双端设 `2`，三人小队上限设 `3`）→ **开始**。agent 无法点击 UI 时请用户代点，再接手驱动。
3. 就绪判据：`"$CLI" status --json` 为 `in_game_runtime=true` 且 `editor_state="playing"`；服务端探针 [probe_online_players.lua](scripts/probe_online_players.lua) 出现 `SUMMARY count>=2 mode=multiplayer` 及末尾 `END`；`lua tools/cli.lua screenshot --list` 能列出与客户端数量一致的游戏窗口。
4. 首轮必须先跑一次语义探针，钉死 ADR-0044 待测语义（唯一 `UserId`、独立 `LocalPlayer` 与存档键、`--player` 路由命中）：

```bash
lua .agents/skills/verify-se-fish/scripts/probe_local_mp_run.lua --mode local-mp --instance <id> --out tmp/verify-se-fish/<run-id>/adr0044-local-mp.md
```

L2 单窗调试插件 AI 不需要额外启动：单客户端试玩中点 **调试插件 → AI → 添加AI / 切换AI** 即可，语义核查用 `probe_local_mp_run.lua --mode debug-ai`。

### Teardown（停止试玩，返回编辑态）

```bash
"$CLI" input stop --json || true
"$CLI" play stop --json
# 有界轮询确认已回到空闲编辑态（edit_mode=true, in_game_runtime=false, editor_state="idle"）
"$CLI" status --json
```

---

## Doctor（一键只读体检）

在开始驱动或发现任何异常时，**先运行只读体检脚本**：

```bash
lua .agents/skills/verify-se-fish/scripts/doctor.lua
# 需要机器可读 JSON 或指定多实例时：
lua .agents/skills/verify-se-fish/scripts/doctor.lua --instance 28500 --json
```

该脚本严格只读，不修改地图、存档或游戏状态，一次性核对：
1. `Lua 5.4` 与 `busted` 可用性（离线测试车道）；
2. `editor-cli.exe` 路径与版本（对比 ADR-0044 钉子版本 `0.20.20`；版本变化时提示复核 `play start --help` 是否开放了多窗口 / AI 自动化参数）；
3. `GameCfg.Save.QaSlot` 当前槽名（若为空则告警正使用正式存档）；
4. `editor-cli status --json`（正确区分 `edit_ready` / `playing` / `transitioning` / `not_running`）；
5. 试玩态下的 `input state --json` 玩家坐标与运动状态；
6. 在仓库根带 `--workspace <宿主目录>` 执行 `editor-cli code diff`（豁免 `unit_scripts/` 与 `.agents/`）；
7. `lua tools/cli.lua screenshot --info` 窗口可见性与显示路径。

**退出码**：`0` 表示当前实例可驱动；`1` 表示存在 `[BLOCKER]`，须先按提示处理后再驱动。

---

## Drive（驱动配方：单人 + 多人）

### 1. 玩家输入与客户端 UI 驱动

```bash
# 读取玩家当前坐标与运动状态（Moving / Idle）
"$CLI" input state --json

# 寻路移动到世界坐标（推荐不带 --joystick，走 path 模式并有界轮询距离到点后 input stop）
"$CLI" input move-to <x> <y> <z> --json
"$CLI" input stop --json

# 按键与触屏点击（touch 吃游戏画面像素坐标，非窗口坐标、非 EUI 设计坐标）
"$CLI" input key <key> --json
"$CLI" input touch <x_画面> <y_画面> --json
```

- **移动模式实测避坑**：`editor-cli 0.20.20` 下不带 `--joystick` 的 `input move-to <x> <y> <z>` 走真实物理寻路（`mode: "path"`，`input state` 显示 `Moving` 并在到点后切回 `Idle`），角色朝向自然对准行进方向；带 `--joystick` 的模拟摇杆未补偿相机偏航角且不会自动停步，镜头转过角度后极易往错误方向跑偏。
- **客户端 UI 树与点击硬边界**：
  - `PlayerGui` 无 `:GetDescendants()` 方法；查询 2D EUI 树一律用 `local GameUI = require('client.host.game_ui'); local root = GameUI:get_ui_root()` 配合子节点 `:GetChildren()` 递归按 `Name` 查找。
  - `CreateSceneNodeAtPosition` 创建的 3D 场景气泡（如 `BtnShopEnter_*`、`BtnFishermanFeed*`、`BtnGrill*`、`BtnPickup_*`、`BtnPartyInvite*`）不在 `get_ui_root()` 2D 树下；且 `data/UINodes.lua` 静态隐藏节点（如 `ScreenShop`）与运行时动态容器（如 `PanelShop`）存在同名子节点（`BtnShopPage1..4`、`BtnShopBuyDetail`），查找前必须先定位动态容器再搜子树。
  - 原生 C++ `EUIButton.OnClicked:Fire()` 在真实 SE 运行时是静默 no-op（仅离线 `eui_double` 测试替身有效）；真实 UI 点击须走 `"$CLI" input touch <x_画面> <y_画面> --json`（按当前窗口实际画面分辨率换算，切勿死套固定分辨率常数），且 `input touch` 点空也返回 `success: true`，**必须以点击后的 `ClientStore` 状态/日志/截图变化反证命中**。

### 2. 运行时只读观测与定向驱动（`exec` + 有界轮询 `log grep`）

- 服务端/客户端 `exec` 为异步入队；编辑器 `exec` 同步返回约 5KB 静默截断且有 5 秒硬预算。
- **一律打印唯一标记并按 `play_session` 有界轮询 `END` 行**（多实例必传 `--editor-instance`）：

```bash
# 枚举当前在线真实 Player、存档排空态与手持/库存摘要
"$CLI" --editor-instance <id> exec --platform server --file D:/dev/github/se-fish/.agents/skills/verify-se-fish/scripts/probe_online_players.lua --json
"$CLI" --editor-instance <id> log grep "VERIFY_PLAYERS" --play-session <play_session> --max-matches 100

# 客户端定向只读观测（全文单引号；严禁使用 io/os/package/loadfile/dofile）
"$CLI" --editor-instance <id> exec --platform client --player <UserId|Name> "local s = _G.ClientSpoke and _G.ClientSpoke.Store; print('VERIFY_CLI modal=' .. tostring(s and s.active_modal:now()))" --json
```

### 2.1 Studio 运行时测试一键调度（`playtest_ctl.lua studio-test`）

在隔离 QA 存档槽下完成 `lua tools/cli.lua deploy` 且试玩就绪后，可经 [scripts/playtest_ctl.lua](scripts/playtest_ctl.lua) 直接驱动官方 Studio 运行时测试框架（[ADR-0047](../../../docs/adr/0047-adopt-studio-runtime-test-framework.md)）：

```bash
# 底座自测（双端 / 仅服务端 / 仅客户端）
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test framework
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test framework-server
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test framework-client

# 服务端 / 客户端运行时 INTEGRATION 套件（可选指定 suite 与超时秒数，默认 25s）
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test server-int [suite] [--timeout 30]
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test client-int [suite] [--timeout 30]

# 跨端 E2E（e2e 会先幂等启动客户端监听再触发服务端 E2E 编排；也可手动起停/诊断监听）
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test e2e [suite] [--timeout 30]
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test e2e-start
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test e2e-diag
lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua studio-test e2e-stop
```

**结构化日志 `[TEST][...]` 判据**（由 `scripts/studio_test_log.lua` 按当前 `play_session` 有界轮询并聚合解析）：
- 单行协议格式为 `[TEST][UNIT|INTEGRATION|E2E] <EVENT> key=value ...`（字段值经百分号解码，支持 `BEGIN` / `CASE` / `ASSERT` / `DETAIL` / `CLEANUP` / `RESULT`）；
- 只有捕获到对应新 `run` 的 `RESULT` 行、且 `status=PASS`、`cleanup` 与 `restore` 均为 `PASS` 或 `NOT_REQUIRED` 时才判通过；未见 `RESULT` 行一律判 `INCOMPLETE`（`MISSING_RESULT` / `NO_TEST_LOG_RECEIVED`）；
- 跨端 `E2E`（`kind=E2E realm=SERVER`）额外要求成对存在 `parent=<server_run>` 的客户端子 run（`realm=CLIENT`），子 run 须 `status=PASS`、子 `cleanup`/`restore` 清洁且客户端 `RESULT` 行号早于服务端根 `RESULT`；若客户端子清理或基线还原失败，服务端将触发 `CHILD_EVIDENCE_LEFTOVER` 阻断后续 run；
- **证据边界**：`studio-test` 用于自动化验证真实 SE 运行时与跨端协议状态同步，**不替代** `busted` 离线车道，亦**不替代**真实玩家触控、构图/贴地/遮挡检查与 `lua tools/cli.lua screenshot` 截图取证。

### 3. 多人四层驱动入口

1. **L1 离线多连接代码路径（随时可跑，无编辑器要求，每次改动必跑）**：
   ```bash
   lua tools/cli.lua test spec -- tests/native/spec/server_squad_314_test.lua tests/native/spec/client_squad_314_test.lua tests/native/spec/09_invite_in_party_test.lua tests/native/spec/client_squad_invite_pk_hud_test.lua tests/native/spec/09_pk_damage_filter_test.lua tests/native/spec/09_rescue_test.lua tests/native/spec/19_multiplayer_local_link_test.lua tests/native/spec/01_capacity_local_link_test.lua tests/native/spec/server_weapon_pk_300_test.lua
   lua tests/probes/local_link_runtime.lua
   ```
2. **L2 单窗调试插件 AI（快速排障，不记 C 级）**：单客户端试玩中 **调试插件 → AI → 添加AI**，再用 **切换AI** 切换操控角色；跑 `probe_local_mp_run.lua --mode debug-ai --instance <id>` 记录 AI 是否进入 `Players:GetPlayers()`、切换后 `LocalPlayer` / `ClientStore` 是否随之变化。注意地图预置的钓鱼佬 NPC 本身也是非玩家 `EggyUnit`，对比添加 AI 前后的 `eggy_non_player` 增量判别。
3. **L3 本地多人测试（多窗口，C 级主路径）**：按 Launch 路径 C 启动后：
   - 先执行 `probe_online_players.lua`，要求日志出现 `SUMMARY count>=2 mode=multiplayer` 与末尾 `END`；`count < 2` 时**相关 C 级条目记为 `blocked`**，不得用单客户端或 AI 充数；
   - 跑 `probe_local_mp_run.lua --mode local-mp --instance <id>` 核对 `--player` 路由命中率；**路由确认命中前**，在对应窗口直接操作并用 `screenshot --hwnd` 按窗口取证；
   - 按 [features/multiplayer-squad-pk-rescue.md](features/multiplayer-squad-pk-rescue.md) 逐项验证并记录。
4. **L4 共建多人测试 / 真实平台（发布前签署）**：真实多账号、跨设备网络与 8 人以上真实容量只在 **共建多人测试** 或真实线上房复验，结论记入 [生产开关台账](../../../docs/acceptance/production-switches.md) 第 7、10 项，不由 L1～L3 代替。

### 4. 画面抓屏（强制走工具链）

```bash
# 1. 先检查目标窗口（需在交互桌面会话下且编辑器窗口未最小化 Iconic=False）
lua tools/cli.lua screenshot --info

# 2. 后台 PrintWindow 抓取（无需置前），连拍两张比哈希防旧帧
lua tools/cli.lua screenshot --out tmp/verify-se-fish/<run-id>/step1-a.png
lua tools/cli.lua screenshot --out tmp/verify-se-fish/<run-id>/step1-b.png

# 3. L3 多窗口：先列窗口拿 hwnd/pid，再一次抓全部或按句柄抓指定窗口
lua tools/cli.lua screenshot --list
lua tools/cli.lua screenshot --all --out tmp/verify-se-fish/<run-id>/step1.png   # 落盘 step1-1.png、step1-2.png …
lua tools/cli.lua screenshot --hwnd <hwnd> --out tmp/verify-se-fish/<run-id>/step1-A.png
```

多窗口取证时在 `summary.md` 记录 `hwnd` → 玩家（`uid` / `name`）的对应关系；若当前终端处于无交互桌面句柄的后台会话或虚拟屏导致 `screenshot --info` 枚举窗口为 0（如 `diag=VIRTUAL_DISPLAY_NO_SURFACE` / `diag=CROSS_DESKTOP_UNREACHABLE`），如实记录该外部前提缺失，**禁止**用 `editor-cli screenshot` 冒充有效截图，并立即转入下方「虚拟屏无画面时的替代遥测必采清单」。

### 5. 虚拟屏无画面时的替代遥测必采清单

当 `lua tools/cli.lua screenshot --info` 确认处于纯虚拟屏（如 `GameViewer Virtual Display Adapter`，`显卡 非PCI pci=0 non_pci=1`、`判定 虚拟屏`）或输出 `VIRTUAL_DISPLAY_NO_SURFACE` 无法抓帧时，视觉与交互类验收必须采集以下**最小遥测矩阵**，并在 `tmp/verify-se-fish/<run-id>/summary.md` 中附上 `screenshot --info` 原文与探针日志：

| 维度 | 必采指标 | 观测方式与通过口径 |
|---|---|---|
| **空间位姿** | 双端（`server` + `client`）位置轨迹 `(x, y, z)` 序列、双端同步偏差（`dx/dy/dz` 或欧氏距离）、地面射线高度（`ground_y` 与贴地净空 `y - ground_y`） | 动作触发前后按帧/定频同步采样双端坐标与向下射线高度，确认无穿地、浮空或客户端与服务端位置长期漂移 |
| **视觉表现** | 模型朝向（`Yaw` / `Rotation` 或四元数）、材质颜色 RGB 变更与复原耗时（如 `ModelColor1` 的变前值、峰值、复原值与耗时 `ms`）、骨骼/姿态或动画状态切换记录 | 触发外观/受击/动作变化后记录属性变更前后的精确值与时间戳，确认预期变色/姿态切换发生且在设定时限内复原 |
| **UI 交互** | 关键节点 `Visible` / `TouchEnabled` / 文案（`Text`）/ 屏幕坐标或布局位置轨迹，以及提示/气泡/弹窗的自动消隐时序 | 经 `GameUI:get_ui_root()` 配合子树 `:GetChildren()` 递归采样目标节点状态迁移，确认显隐、可点状态、文案内容与自动消隐时长符合设计 |
| **复用入口** | 双端联合遥测模板：`tests/probes/fish_drop_dual_probe.lua` | 优先复用或仿照 `tests/probes/fish_drop_dual_probe.lua` 编写双端探针（遵守 SE 沙箱单引号与 `SUMMARY ... END` 配对输出纪律），经 `editor-cli exec --file` 投递并用有界轮询回收日志 |

> **诚实分层约定**：无画面替代遥测用于客观证明空间位姿、渲染属性、动画/材质状态与 UI 节点属性的运行时行为，**不得冒充肉眼审图或像素级画面验收**；涉及纯审美/构图/遮挡检查的条目仍须在报告中注明「无画面（虚拟屏），待物理屏或交互桌面复验」。

---

## Evidence（取证与证明标准）

### 证据落盘位置（Cleanup 严禁删除）

- **日常验证证据**：`tmp/verify-se-fish/<run-id>/`（目录内含 `summary.md`、命令输出/日志节选 `*.log`、双帧截图 `*.png`）。
- **本地 C 级试玩会话记录**：`evidence/<session-name>/session.md`（本地开发期目录，已由 `.gitignore` 忽略、不入版本库；正式验收结论归档至对应 Issue/PR）。

### 证明标准

1. **真实路径优先**：C 级证明必须走真实跨端闭环（客户端输入/正式请求 → 服务端权威结算 → 正式状态事件下发 → 客户端消费）；单端直调服务端方法的探针（`tests/probes/*_runtime.lua`）只算服务端集成证据，不冒充玩家路径或 C 级通过。若前置布景使用了 GM 或服务端定位，必须在证据中明示「前置布景方式」与「被测动作走真实路径」。
2. **动作与结果成对记录**：每步同时保留「执行的命令/操作」与「操作后的状态变化」（坐标/属性/库存/完整 `SUMMARY ... END` 日志行/截图），不只贴一张终态截图。
3. **验证副作用与存档排空**：界面变化之外，必须从服务端只读状态（`probe_online_players.lua` 的 `save_paused=false`、`save_rev` 与 `[SaveHost] 落账` 日志，或退局同槽重进）验证持久化、扣费、库存、世界对象归属等真实副作用。
4. **帧新校验**：单张截图不能证明帧已刷新；截图证据须确认窗口尺寸未突变，并对关键操作前后连拍比哈希或直接用 `read_file` 审图确认画面内容。
5. **诚实分层**：离线 A/B 级（L1）通过不能冒充 C 级试玩通过；单客户端试玩或 L2 调试插件 AI 通过不能冒充多端多人通过；L3 本地多窗口通过不能冒充 8 人以上真实容量或真实多账号/跨设备结论（L4）；未满足前置条件的入口记为 `blocked` 并附上命令与缺失前提。

---

## Cleanup（清理与保底恢复）

无论验证成功还是中途失败，**每次迭代结束都必须执行清理**：

1. **释放持续输入**：`"$CLI" --editor-instance <id> input stop --json || true`。
2. **只停自己启动的会话/实例**：
   - 若本轮新启动了试玩：执行 `"$CLI" --editor-instance <id> play stop --json`，并有界轮询 `"$CLI" --editor-instance <id> status --json` 到 `edit_mode=true, in_game_runtime=false, editor_state="idle"`；
   - 若本轮额外拉起了编辑器进程：仅按本轮记录的 PID/端口执行 `lua tools/cli.lua editor stop <pid|port>`。**严禁**按 `client.exe` 进程名批量强杀，也禁止停掉用户原本正在使用的编辑器窗口。
3. **还原 `qa-slot` 并同步宿主**：
   - 若开跑前记录的槽名非空，用 `lua tools/cli.lua qa-slot set <原槽名>` 还原；若原本为空且仅本次开启了临时槽，用 `lua tools/cli.lua qa-slot off` 还原，再执行 `lua tools/cli.lua deploy` 使宿主目录同步恢复（切勿用 `git checkout` 误清用户对 `common/rules/game_cfg.lua` 的其他未提交改动）。
4. **确认证据完好**：清理完成后显式检查 `tmp/verify-se-fish/<run-id>/`（或本地 `evidence/<session-name>/session.md`）依然存在且非空——**任何删除证据的清理都是失败的清理**。

---

## Helpers（附带可执行脚本）

| 脚本 | 职责 | 调用方式 |
|---|---|---|
| [scripts/doctor.lua](scripts/doctor.lua) | 一键只读环境与实例体检（Lua/busted/CLI/宿主 diff/qa-slot/试玩态/截图通道） | `lua .agents/skills/verify-se-fish/scripts/doctor.lua [--instance <id>] [--json]` |
| [scripts/playtest_ctl.lua](scripts/playtest_ctl.lua) | 试玩控制、UI 精准触控、截图新鲜帧校验与 `studio-test` 一键调度（支持 `framework` / `framework-server` / `framework-client` / `server-int` / `client-int` / `e2e` / `e2e-start` / `e2e-stop` / `e2e-diag`） | `lua .agents/skills/verify-se-fish/scripts/playtest_ctl.lua [--instance <id>] studio-test <mode> [suite] [--timeout <sec>]` |
| `scripts/studio_test_log.lua` | Studio 运行时测试单行结构化日志 `[TEST][...]` 解析器（百分号解码、父子 `run` 聚合与终态判定，供 `playtest_ctl.lua` 调用） | `require('studio_test_log')` |
| [scripts/probe_online_players.lua](scripts/probe_online_players.lua) | 试玩服务端只读探针：枚举真实 `Players:GetPlayers()`、坐标、血量/饥饿、存档排空态、手持/库存摘要与小队，输出配对 `SUMMARY ... END` | `"$CLI" --editor-instance <id> exec --platform server --file D:/dev/github/se-fish/.agents/skills/verify-se-fish/scripts/probe_online_players.lua --json` |
| [scripts/probe_local_mp_run.lua](scripts/probe_local_mp_run.lua) | ADR-0044 语义一键核查（宿主机有界轮询调度 `probe_local_mp_server.lua` / `probe_local_mp_client.lua`）：唯一 `UserId`、独立存档键、`Players` 与 `ServerRuntime` 一致性、`UnitId` 级角色匹配、`--player` 路由命中，未见 `END` 行不判通过 | `lua .agents/skills/verify-se-fish/scripts/probe_local_mp_run.lua --mode <local-mp\|debug-ai> [--instance <id>] [--out <report.md>] [--json]` |

## Feature Map（功能验证地图）

验证具体玩法前先读索引 [features/README.md](features/README.md)，按功能进入对应配方（覆盖单人核心循环、库存菜单引导与多人规则四层测试）。随玩法演进更新本图时，使用 `/maintain-verification-skill`。
