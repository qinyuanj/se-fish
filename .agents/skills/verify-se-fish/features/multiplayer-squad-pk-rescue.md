# 多人规则：小队、PK 免伤与他人抢救（Multiplayer: Squad, PK & Rescue）

覆盖《钓鱼怎么这么危险啊喂！》的多人共享世界规则：最多 3 人小队（仅 2 米内挂载邀请气泡、10 秒超时、主动离队/离线退队、少于 2 人解散）、右上常驻区域安全/PK 徽章与跨界飘字、同队与鱼塘安全区免伤、野外钓鱼区 PK 伤害、他人 2 秒读条抢救濒死玩家（恢复 10% 血量上限，移动 >1 米或受击中断），以及多人同场共享活鱼/地面物唯一副本。

本功能按 [ADR-0044](../../../../docs/adr/0044-editor-local-multiplayer-and-ai-playtest.md) 执行**四层分离验证**，各层证明口径不混用：

| 层 | 入口 | 证明什么 | 证据级别 |
|---|---|---|---|
| L1 离线多连接夹具 | `lua tools/cli.lua test spec` + `tests/probes/local_link_runtime.lua` | 8～10 连接的规则代码路径 | A / B |
| L2 单窗调试插件 AI | 单客户端试玩中 **调试插件 → AI → 添加AI / 切换AI** | 快速排障：交互入口、站位、角色切换 | 不记 C 级（语义待钉死） |
| L3 本地多人测试多窗口 | 编辑器 UI **测试 → 测试页签 → 本地多人测试 → 开始** | 多端 HUD、2 米邀请、安全区与 PK 边界、2 秒读条抢救、双端 `RemoteEvent` 收发 | C（`9-23`～`9-25` 主路径） |
| L4 共建多人测试 / 真实平台 | 编辑器 **共建多人测试**、真实线上房、多账号与真实设备 | 真实多账号、跨设备网络、8 人以上真实容量 | 发布前签署（生产开关 #7、#10） |

## Sub-features

- `mp-offline-squad-rules` — L1 离线多连接断言：3 人上限、2 米距离校验、队内成员可继续邀请第 3 人、10 秒邀请超时、主动离队/离线退队与少于 2 人解散（条款 `9-02`、`9-06`～`9-11`、`9-19`～`9-22`）。
- `mp-offline-pk-and-safezone` — L1 离线多连接断言：统一伤害入口、同队免伤、Z1 鱼塘安全区全员免伤、野外非同队 PK 伤害、安全区不阻挡鱼伤玩家（条款 `9-01`、`9-12`～`9-16`）。
- `mp-offline-rescue-and-shared-world` — L1 离线多连接断言：他人 2 秒读条抢救恢复 10% 上限、移动 >1 米/受击/断线中止救援、重连不重复结算、8～10 连接共享地面物唯一副本竞抢只结算一次（条款 `9-03`～`9-05`、`9-17`、`9-18`、`19-12`）。
- `mp-solo-backbone-sanity` — 单客户端试玩校验：真实服务端 `SharedWorldTree` / `SquadDock` 运行正常，右上角常驻 `ZonePvpBadge` / `ZonePvpBadgeText`（鱼塘显示 `"鱼塘 · 安全免伤区"`），单人运行在唯一多人骨架上（[ADR-0028](../../../../docs/adr/0028-solo-clear-on-shared-world.md)）。
- `mp-debug-ai-triage` — L2 单窗调试插件 AI：添加 AI 角色后检查邀请气泡、抢救气泡等交互是否出现，切换 AI 后检查操控与界面是否跟随；只做排障。
- `mp-local-multiwindow-e2e` — L3 本地多人测试（2～3 个客户端窗口）：`<=2m` 挂载 `SceneNodePartyInvite_<uid>` / `BtnPartyInvite<uid>` 发起邀请、受邀方 `PartyInviteBanner` 接受、`PartyHud` 名字与实时血条及 `BtnPartyLeave` 显示不重叠、鱼塘免伤 vs 野外 PK 边界与跨界飘字、濒死双预设气泡（队友 `BtnSquadRescue<uid>` / 非队友 `BtnRescue<uid>`）2 秒读条救起、双端 `RemoteEvent` 收发与关窗离场清理（条款 `9-23`～`9-25` 与生产开关 #13）。
- `mp-live-platform-signoff` — L4 共建/真实设备复验：真实多账号存档、跨设备网络重连与 8 人以上真实容量（生产开关 #7、#10）。

## How to get to it (user POV)

- **L1 离线代码路径**：在仓库根运行规格测试车道与 10 连接 B 级时序探针。
- **L2 调试插件 AI**：单人试玩进入后，点编辑器顶部 **调试插件** 下拉 → **AI** → **添加AI** 生成 AI 角色，**切换AI** 切到该角色操控。
- **L3 本地多人测试**：编辑态下点顶部 **测试** 下拉 → **测试** 页签 → **本地多人测试**，设客户端数量（双端 `2`，满编小队 `3`）→ **开始**，每个客户端一个独立窗口（窗口 A / 窗口 B）进入同一会话：
  - **组队**：A 与 B 相距 >2 米时不出现邀请气泡；走近至 2 米内 A 点击 B 身上的 `BtnPartyInvite<uid>` 发起邀请 → B 在 10 秒内点击 `PartyInviteBanner` 的 `BtnPartyAccept` 接受 → 双方右上角 `PartyHud` 显示成员名字、实时血条与下方 `BtnPartyLeave`。
  - **安全区与 PK**：观察右上角 `ZonePvpBadgeText` 在 Z1 显示 `"鱼塘 · 安全免伤区"` 且离队互打不掉血；前往 Z2+ 野外区域时收到跨界飘字且徽章切换为 `"<区名> · 野外 PK 区"`，非同队互打正常掉血，同队互打免伤；点 `BtnPartyLeave` 离队后立即恢复可互相伤害。
  - **他人抢救**：A 受致命伤害进入濒死 → B 走近 A 点击抢救气泡（同队为 `BtnSquadRescue<uid>`，路人为 `BtnRescue<uid>`）保持原地站立完成 2 秒读条 → A 解除濒死并恢复血量上限 10%。
- **L4 共建/真实设备**：编辑器 **共建多人测试** 或真实线上房，由不同真实账号/设备加入。

## Driving it with tools/cli.lua & editor-cli

Preconditions:

- **L1**：只需 `lua -v` 为 5.4 且 `busted` 在 PATH 上，无需编辑器。
- **L2**：`doctor.lua` 通过且单人试玩就绪（`play start --wait-ready`）。
- **L3**：隔离 QA 存档槽 + `lua tools/cli.lua deploy` 完成，编辑态 `edit_ready`；**多窗口只能由编辑器 UI 启动**（`editor-cli 0.20.20` 的 `play start` 只起单客户端），agent 无法点击时请用户代点 **本地多人测试 → 开始**。
- **L4**：具备共建房间或真实线上房与第二真实账号/真实设备。

```bash
CLI="$USERPROFILE/.eggitor/cli/editor-cli.exe"
```

### L1：离线多连接多人规则与 10 连接时序探针（每次改动必跑）

```bash
# 1. 小队、队内续邀、HUD 气泡/徽章、PK 免伤过滤、2 秒读条抢救、8 连接本地夹具
lua tools/cli.lua test spec -- tests/native/spec/server_squad_314_test.lua tests/native/spec/client_squad_314_test.lua tests/native/spec/09_invite_in_party_test.lua tests/native/spec/client_squad_invite_pk_hud_test.lua tests/native/spec/09_pk_damage_filter_test.lua tests/native/spec/09_rescue_test.lua tests/native/spec/19_multiplayer_local_link_test.lua tests/native/spec/01_capacity_local_link_test.lua tests/native/spec/server_weapon_pk_300_test.lua

# 2. 10 条虚拟连接全生命周期 B 级时序探针
lua tests/probes/local_link_runtime.lua
```

期望：两条命令退出码均为 `0`，`local_link_runtime.lua` 所有 `LOCALLINK264` 检查项通过。将完整输出保存至 `tmp/verify-se-fish/<run-id>/mp-offline.log`。

### 单客户端多人骨架与安全区徽章自检（L2 / L3 前置）

```bash
"$CLI" --editor-instance <id> exec --platform server --file D:/dev/github/se-fish/.agents/skills/verify-se-fish/scripts/probe_online_players.lua --json
"$CLI" --editor-instance <id> log grep "VERIFY_PLAYERS" --play-session <session> --max-matches 50
```

期望：输出配对 `SUMMARY count=1 mode=solo runtime=true`、`PLAYER ... party=none save=ready` 与 `END`；客户端 `ZonePvpBadgeText` 文本为 `"鱼塘 · 安全免伤区"`。

### L2：单窗调试插件 AI 快速排障

1. 单人试玩中先跑一次基线探针记录地图预置 NPC 的 `eggy_non_player` 基数，再点 **调试插件 → AI → 添加AI** 与 **切换AI**。
2. 跑有界轮询语义核查并留档：
   ```bash
   lua .agents/skills/verify-se-fish/scripts/probe_local_mp_run.lua --mode debug-ai --instance <id> --out tmp/verify-se-fish/<run-id>/adr0044-debug-ai.md
   ```
   核查表按 `UnitId` 排除玩家自身角色后统计 `Players` 人数与非玩家 `EggyUnit` 变化，并对比切换前后 `LocalPlayer` 与 `ClientStore` 快照。**结论只写进排障记录，不写进 C 级 `session.md`**。

### L3：本地多人测试多窗口（C 级主路径）

1. **启动**：编辑器 UI **测试 → 测试页签 → 本地多人测试**，客户端数量 `2`（验 3 人上限时设 `3`）→ **开始**；确认 `status --json` 为 `in_game_runtime=true`、`editor_state="playing"`。
2. **人数闸门（禁止跳过）**：运行 `probe_online_players.lua` 有界轮询 `VERIFY_PLAYERS` 的 `SUMMARY ... END`：
   - 若 `count < 2`：停止 L3，把 `mp-local-multiwindow-e2e`（及条款 `9-23`～`9-25`）标记为 **`blocked`**，注明当前在线人数与缺失前提；
   - 若 `count >= 2`：记下各玩家的 `uidA`/`nameA`、`uidB`/`nameB`。
3. **首轮语义探针（每个编辑器/CLI 版本至少一次）**：
   ```bash
   lua .agents/skills/verify-se-fish/scripts/probe_local_mp_run.lua --mode local-mp --instance <id> --out tmp/verify-se-fish/<run-id>/adr0044-local-mp.md
   ```
   确认 `END` 行完整回读后核对唯一 `UserId`、独立存档键、`Players` 与 `ServerRuntime` 一致性、`--player` 路由命中率。
4. **窗口对号与分步实测**：
   - 执行 `lua tools/cli.lua screenshot --list` 记录各窗口 `hwnd` → `uid` 对应表；
   - **组队与 HUD（9-23、9-24）**：核对 `>2m` 无邀请气泡、`<=2m` 出现 `BtnPartyInvite<uid>`，B 点 `BtnPartyAccept` 成队后两端核对 `PartyHud`（名字+血条+`BtnPartyLeave`）与左上自身血条、右上 `ZonePvpBadge` 均不重叠；
   - **安全区与 PK（9-25）**：在 Z1 验证免伤，跨入 Z2+ 核对跨界飘字、`ZonePvpBadgeText` 变更为野外 PK 区，以及非同队掉血、同队免伤；
   - **2 秒读条抢救**：A 濒死后测试 B 开救后走开 >1 米中断救援，再重救站定满 2 秒核对 A 恢复 10% 血量上限；
   - **`RemoteEvent` 收发与离场（生产开关 #13）**：关闭窗口 B 后用 `probe_online_players.lua` 核对 `count` 回落且小队少于 2 人自动解散。
5. **取证与归档**：用 `lua tools/cli.lua screenshot --all` 或 `--hwnd <hwnd>` 连拍取证，写入 `docs/acceptance/evidence/<session>/session.md` 并运行 `lua tools/cli.lua acceptance --infer`。

### L4：共建多人测试 / 真实设备复验（发布前）

- 用编辑器 **共建多人测试** 或真实线上房，由不同真实账号/真实设备加入，复验真实网络下的多端同步、真实多账号存档、跨设备重连与 8 人以上真实容量，结论记入 [production-switches.md](../../../../docs/acceptance/production-switches.md) 第 7、10 项。

## Gotchas

- **邀请气泡仅 `<=2m` 挂载且 `PartyHud` 无头像节点（#425）**：相距超过 2 米时客户端本来就不挂载 `SceneNodePartyInvite_<uid>`（不是点击后弹远距报错）；成队后 `PartyHud` 只渲染名字、血条与 `BtnPartyLeave`，不要查找不存在的头像图片节点。
- **抢救非瞬发，含 2 秒读条与 1 米移动中断**：点击 `BtnSquadRescue<uid>` / `BtnRescue<uid>` 后必须保持施救者原地不动且不受击满 2 秒才结算复苏；自动化脚本若点完立刻移走角色会自行打断救援。
- **地图自带 NPC 也是非玩家 `EggyUnit`**：Z1 等区域的钓鱼佬 NPC 在 `World:GetDescendants()` 中同样是 `EggyUnit`，跑 `probe_local_mp_run.lua --mode debug-ai` 时须对比点击「添加AI」前后的 `eggy_non_player` 增量，不要把基线钓鱼佬误判为刚添加的调试 AI。
- **CLI 只起单客户端且严禁用 NPC 冒充玩家（ADR-0044）**：`play start` 无多窗口参数；`World:CreateUnit` 生成的 `EggyUnit` 不进 `Players:GetPlayers()`，绝不可充当第二玩家。
- **多窗口存档键独立性与生产开关边界**：若 `probe_local_mp_run.lua` 报 `save_key_conflicts > 0`，说明多窗口共享同一账号存档键，持久化相关多人条目留给 L4；L3 多端 `RemoteEvent` 收发记入 [production-switches.md](../../../../docs/acceptance/production-switches.md) 第 13 项，真实网络重连与 8 人容量归第 7、10 项。
