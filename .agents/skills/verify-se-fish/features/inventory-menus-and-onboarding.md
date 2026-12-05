# 新手引导、背包拾取与菜单面板（Onboarding, Inventory & Menus）

玩家在新档首次进入时通过开场剧情面板解锁主 HUD 并随时折叠查看任务指引，使用 5 格道具栏与 20 格背包管理物品、两段确认丢弃与拾取地面战利品，并通过右上角菜单抽屉进入七区鱼类图鉴、保底盲盒、平台商城或走近场景抽奖机投入极品鱼抽取倍率金币。

## Sub-features

- `onboarding-story-and-quest` — 全新存档首次进图自动弹出无关闭键的 `ScreenStory`，点击底部 `BtnStoryConfirm`（「下一段」→「已读，开始钓鱼」）发送 `StoryRead` 落账解锁主 HUD，同槽重进不再弹出；左侧 `QuestToggle` 随时展开/收起当前区域目标面板。
- `inventory-swap-and-discard` — 5 格道具栏（`ItemBar`）与 20 格背包（点击 `BtnBackpack` 展开 `BackpackPanel`）支持槽位互换与 `BtnMoveToItemBar` 移入道具栏；选中物品点击 `ItemDiscard` 首次进入 5 秒待确认态，5 秒内二次点击才真正丢弃到地面。
- `ground-loot-pickup` — 靠近地面鱼饵或鱼获掉落物（拾取半径内）点击 3D 场景气泡 `BtnPickup_<id>` 或主 HUD 瞄准拾取键 `BtnAimPickup` 将物品收入库存，共享世界唯一副本被拾取后立即消失。
- `menu-compendium-and-blindbox` — 点击右上 `BtnMenuEntry` 展开 `MenuDrawerPanel`：打开图鉴 `ScreenCompendium` 实时拉取 `CompendiumState` 展示 7 个钓鱼区收集进度与未解锁剪影；打开盲盒 `ScreenBlindbox` 显示保底读数 `LabelBlindboxPity` 并支持单抽/五连结算。
- `lottery-rare-fish-draw` — 走近场景抽奖机点击气泡 `BtnLotteryEnter*` 打开 `ScreenLottery`，仅允许投入未烤制的极品（`rare`）整鱼，点击开抽后经转盘倍率结算发放金币并消耗该鱼。

## How to get to it (user POV)

- **开场剧情与任务**：新档进图阅读 `ScreenStory` 并点击底部金色按钮 `BtnStoryConfirm` 至面板关闭；在主 HUD 左侧点击 `QuestToggle` 切换任务列表显隐。
- **背包整理与丢弃**：点击底部道具栏右侧 `BtnBackpack` 打开 20 格 `BackpackPanel`，点选背包格后点 `BtnMoveToItemBar`（或与道具栏格互换）；选中某格点一次丢弃按钮观察确认提示，5 秒内再点一次将其丢到脚下地面，再走近点拾取气泡捡回。
- **菜单抽屉、图鉴与盲盒**：点击主 HUD 右上角 `BtnMenuEntry` 打开抽屉，依次点击图鉴按钮查看 `ScreenCompendium` 各区页签，关闭后再开抽屉进入 `ScreenBlindbox` 查看 `LabelBlindboxPity` 保底计数与抽奖按钮。
- **鱼获抽奖机**：携带一条未烤制极品鱼走到抽奖机交互点，点击场景气泡打开 `ScreenLottery`，选中该极品鱼点击抽奖观察转盘动画与金币入账。

## Driving it with tools/cli.lua & editor-cli

Preconditions:

- `lua .agents/skills/verify-se-fish/scripts/doctor.lua [--instance <id>]` 退出码为 `0`，使用独立 QA 存档槽且已完成 `deploy`。
- 试玩已启动并记下 `<session>`。

1. **离线 A/B 级规则验证（背包换格与丢弃、菜单抽屉、图鉴/盲盒 #423、抽奖机资格与平台占位边界）**：
   ```bash
   busted tests/native/client_issue_423_test.lua tests/native/lottery_eligibility_test.lua tests/native/blindbox_draw_test.lua tests/native/spec/client_main_hud_backpack_test.lua tests/native/spec/client_hud_menu_test.lua tests/native/spec/13_compendium_grade_filter_test.lua tests/native/spec/14_lottery_rules_test.lua tests/native/spec/15_blindbox_placeholder_settlement_test.lua tests/native/spec/17_platform_boundary_placeholder_test.lua
   ```
   期望退出码 `0`。

2. **试玩验证新档 `ScreenStory` 解锁与重进不复弹**：
   - 在全新 QA 存档槽启动试玩，确认客户端 `_G.ClientSpoke.Store.active_modal:now() == "story"` 且 `GameUI:find_child_ui_node(root, 'ScreenStory')` 存在 `BtnStoryConfirm`（无右上关闭按钮）；
   - 点击 `BtnStoryConfirm`（或触发正式 `StoryRead { action = 'read', read_key = 'opening' }`），有界轮询 `[SaveHost] 落账` 的 `story-read` 记录并确认 `active_modal == nil`、主 HUD 显现；同槽重启后确认 `ScreenStory` 不再弹出。

3. **试玩验证地面拾取、背包换格与两段丢弃**：
   - 寻路走到 Z1 蚯蚓点（如 `(-640, 1, 78)`）触发拾取，运行 [probe_online_players.lua](../scripts/probe_online_players.lua) 确认 `worm` 或 `ibar`/`bag` 计数增加；
   - 点击 `BtnBackpack` 打开 `BackpackPanel` 抓拍 `backpack-open.png`，测试道具栏与背包互换及 `ItemDiscard` 单次点击不丢物品、5 秒内二次点击生成地面掉落物。

4. **试玩验证菜单抽屉、图鉴与盲盒面板**：
   - 点击 `BtnMenuEntry` 打开 `MenuDrawerPanel`，进入 `ScreenCompendium` 抓拍 `compendium.png`，核对服务端收到 `CompendiumRequest` 并下发 `CompendiumState`、7 区页签可切换；
   - 进入 `ScreenBlindbox` 抓拍 `blindbox.png`，核对 `LabelBlindboxPity` 文案可读且无遮挡。

## Gotchas

- **新档未读完 `ScreenStory` 前主 HUD 被模态遮挡**：所有自动化试玩脚本在 `qa-slot new` 首入后必须先处理 `ScreenStory`，否则直接点主 HUD 按钮或判断 `hud_visible` 会因模态锁屏而失败。
- **两段丢弃 5 秒窗口**：`ItemDiscard` 第一次点击仅进入待确认态，超过 5 秒未点第二次会自动取消，测试「不误丢」与「确认丢弃」时注意控制两次点击间隔。
- **抽奖机严格过滤鱼获资格**：普通鱼、精英/首领掉落肉块以及任何**已烤制**的极品鱼均不可投入 `ScreenLottery`（由 `common/rules/lottery_eligibility.lua` 统一拦截），仅未烤制 `rare` 整鱼可激活开抽按钮。
