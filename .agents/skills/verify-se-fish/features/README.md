# se-fish 功能验证地图（Feature Map）

本目录是《钓鱼怎么这么危险啊喂！》（`se-fish`）面向用户视角的试玩与功能验证真源，覆盖**单人可完成（Solo clear）核心循环**、**库存/菜单/新手引导面板**与**多人规则四层测试（L1 离线多连接夹具 / L2 单窗调试插件 AI / L3 本地多人测试多窗口 / L4 共建与真实平台）**。驱动前先阅读本索引，再按目标功能进入对应配方。

> 条款级真源在 [验收矩阵索引](../../../../docs/acceptance/README.md)；本目录负责把高频用户旅程拆解为可执行的驱动步骤、前置条件、观测点与避坑清单，不重复抄写条款全文。

## Baseline preconditions（基线前置条件）

- 在仓库根执行 `lua .agents/skills/verify-se-fish/scripts/doctor.lua [--instance <id>]`，确认无 `[BLOCKER]`。
- 明确本轮运行的证据目录：`tmp/verify-se-fish/<run-id>/`（Cleanup 不得删除）。
- 单人试玩前须通过 `lua tools/cli.lua qa-slot new`（或指定已有 QA 存档槽）隔离存档，并执行 `lua tools/cli.lua deploy`，确认宿主目录 `code diff` 干净（仅允许 `unit_scripts/`、`.agents/` 豁免项）。
- 试玩就绪后，执行一次服务端只读探针 [probe_online_players.lua](../scripts/probe_online_players.lua) 并有界轮询 `VERIFY_PLAYERS` 的 `SUMMARY ... END` 行，确认在线人数与 `save=ready`。新 QA 存档槽首次进入会自动打开无关闭键的开场剧情 `ScreenStory`，先点 `BtnStoryConfirm` 解锁主 HUD。
- 禁止在未确认所有权的情况下驱动他人的编辑器实例；多实例时所有 `editor-cli` 命令必须显式带 `--editor-instance <pid|port|地图名>`。

## Driving conventions（驱动约定）

- 通用启动、寻路输入（默认不带 `--joystick`）、SE 沙箱禁区、有界轮询 `SUMMARY ... END`、截图通道与 Cleanup 纪律一律以 [../SKILL.md](../SKILL.md) 为唯一真源，各功能文件只写本功能的业务路径与专属坑点。
- 多人规则按 [ADR-0044](../../../../docs/adr/0044-editor-local-multiplayer-and-ai-playtest.md) 严格分四层（L1 离线多连接夹具 A/B 级 / L2 调试插件 AI 排障 / L3 本地多人多窗口 C 级主路径 / L4 共建与真实设备发布前签署），证明口径不混用，且任何一层都**禁止**用 `World:CreateUnit` 生成的 `EggyUnit` NPC 冒充玩家。

## Proof and skip reporting（取证与跳过报告规范）

- 每条证据必须记录：**Feature ID + 入口路径 + 执行命令/操作 + 观测结果（完整 `SUMMARY ... END` 日志/状态/截图）**。
- 试玩 UI 证据包含关键操作前后截图（`lua tools/cli.lua screenshot`）及 `read_file` 审图结论，并配服务端/客户端日志对照。
- 离线命令证据包含完整命令、关键输出摘要与退出码。
- 变更持久化类证据必须包含 `save_paused=false` / `[SaveHost] 落账` 确认及「停试玩 → 同槽重进」后的状态复核。
- 前置条件不满足（例如 L3 本地多人测试未启动导致在线玩家不足、窗口最小化或后台无交互桌面会话无法抓屏）时，必须如实报告 `blocked` / 未达成的具体前提与已尝试命令，**绝不通过其他入口或降级手段伪报已验证**。

## Feature entry contract（功能文件契约）

每份功能文件包含：一个 H1 标题、一段用户视角概述，以及四个固定 H2 小节：
1. `## Sub-features` — 子功能 ID 与一句话行为定义
2. `## How to get to it (user POV)` — 玩家视角的全部进入路径
3. `## Driving it with tools/cli.lua & editor-cli` — 前置条件、分步驱动命令与可观察终态
4. `## Gotchas` — 本仓实测坑点、能力边界与前置缺失时的报告口径

## Feature index（功能索引）

| Feature | 覆盖范围 | 对应模式 | 关联验收分片 |
|---|---|---|---|
| [solo-fishing-loop.md](solo-fishing-loop.md) | Z1 0 金币起手拾饵喂食买竿、旱地拒抛、北岸抛竿/上钩/收线、举鱼（1.2 秒保护）与放下分流及活鱼预警 | 单人试玩 + A 级单测 | [04-fishing-system.md](../../../../docs/acceptance/04-fishing-system.md) |
| [combat-and-survival.md](combat-and-survival.md) | 近战/枪械换弹/爆炸物直投及长按落点、活鱼弱点与预警、濒死（15 秒）、死亡免费弱复活（30 秒/60 秒虚弱）与占位复活入口 | 单人试玩 + A/B 级单测 | [06-combat-and-growth.md](../../../../docs/acceptance/06-combat-and-growth.md)、[11-downed-death-revive.md](../../../../docs/acceptance/11-downed-death-revive.md) |
| [economy-shop-and-grill.md](economy-shop-and-grill.md) | 钓鱼佬喂食卖鱼与信物兑换、钓场商店四分页/平台商城跳转、七区摆渡（去程验票倒计时/返程免费）与 Z3+ 烧烤曲线及烤糊扣血 | 单人试玩 + A/B 级单测 | [07-economy-and-shop.md](../../../../docs/acceptance/07-economy-and-shop.md)、[08-npc-exchange-ferry.md](../../../../docs/acceptance/08-npc-exchange-ferry.md)、[10-grilling.md](../../../../docs/acceptance/10-grilling.md) |
| [inventory-menus-and-onboarding.md](inventory-menus-and-onboarding.md) | 新档开场剧情与任务栏、5+20 格道具栏/背包整理与两段确认丢弃、地面拾取、右上菜单抽屉、图鉴、盲盒保底与鱼获抽奖机 | 单人试玩 + A/B 级单测 | [03-inventory-and-controls.md](../../../../docs/acceptance/03-inventory-and-controls.md)、[13-compendium-achievements.md](../../../../docs/acceptance/13-compendium-achievements.md)、[14-lottery.md](../../../../docs/acceptance/14-lottery.md)、[15-map-blindbox.md](../../../../docs/acceptance/15-map-blindbox.md)、[17-tutorial-story-platform.md](../../../../docs/acceptance/17-tutorial-story-platform.md) |
| [save-and-rejoin.md](save-and-rejoin.md) | QA 存档槽隔离与当局锁槽、落账排空核验、退出重进恢复个人持久状态、共享世界活鱼/地面物边界与会话围栏 | 单人试玩 + B 级单测 | [18-save-and-recovery.md](../../../../docs/acceptance/18-save-and-recovery.md) |
| [multiplayer-squad-pk-rescue.md](multiplayer-squad-pk-rescue.md) | 2 米气泡邀请与 3 人小队 HUD、区域安全/PK 徽章与跨界提示、队友/路人 2 秒读条抢救（10% 恢复）及共享世界竞抢 | L1 离线多连接（A/B）+ L2 调试插件 AI（排障）+ L3 本地多人多窗口（C）+ L4 共建/真实设备（签署） | [09-multiplayer-rules.md](../../../../docs/acceptance/09-multiplayer-rules.md)、[production-switches.md](../../../../docs/acceptance/production-switches.md) |
