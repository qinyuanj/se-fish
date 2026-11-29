# 经济、商店、摆渡与烧烤（Economy, Shop, Ferry & Grill）

玩家先选中鱼获/鱼饵或信物靠近钓鱼佬点击「喂食」出售换金或兑换首领饵/船票，在钓场商店四个分页浏览新品、购买装备或跳转平台商城，凭船票在各区摆渡点经 5 秒倒计时前往下一钓鱼区（返程免费即时传送），并在 Z3（蟹湖）及之后的烧烤点 2 米内烤制未烤鱼（2.0～2.5 秒达 1.50 倍峰值，4.5 秒未取则烤糊损毁并造成 30 点伤害）。

## Sub-features

- `economy-feed-and-exchange` — 道具栏选中鱼获/信物（或鱼饵栏选中鱼饵）后靠近钓鱼佬点击场景气泡 `BtnFishermanFeed*`（「喂食」）：普通鱼获按「基础价 × 个体倍率」向下取整换金币，精英头换本区首领饵，首领头换下一区船票（`BtnFishermanTalk*` 打开的 `PanelFisherman` 仅展示对话）。
- `shop-tabs-and-purchase` — 靠近商店点击 `BtnShopEnter_*` 打开动态容器 `PanelShop`：页签 `BtnShopPage1..4` 切换新品/装备/消耗品/金币页，点 `BtnShopBuyDetail` 原子结算购买并受限购约束，第 4 页点 `BtnOpenPlatformShop` 打开平台商城 `ScreenPlatform`。
- `ferry-outbound-and-return` — 去程靠近摆渡点点击 `BtnFerryZ*_FerryOut` 校验并扣除对应航线船票，弹出 `FerryCountdown` 5 秒倒计时后传送至目标钓鱼区；返程点击 `BtnFerryZ*_FerryReturn` 免费即时返回上一区。
- `grill-optimal-and-burn` — Z3+ 烧烤点 2 米内在道具栏选中未烤鱼，点击场景气泡 `BtnGrill*`（「烧烤」）直接开烤并弹出 `GrillPanel`：2.0～2.5 秒点 `GrillTakeout` 获 1.50 倍增值，满 4.5 秒未取则损毁消失并扣 30 点血。
- `grill-token-two-step` — 未烤信物允许烤制，首次点击烧烤气泡弹出「烤后失去兑换与抽奖资格」黄字提示，5 秒内二次点击确认开烤；已烤物品不可再烤、不可兑换或抽奖。

## How to get to it (user POV)

- **钓鱼佬喂食/兑换**：在 Z1 鱼塘先点选道具栏待售鱼获/信物（或左侧 `BaitBar` 选中 `worm`），走到 `Z1_Fisherman (-628, 1, 52)` 5 米内点击头顶场景气泡「喂食」。
- **钓场商店**：走到 `Z1_Shop (-604, 1, 52)` 5 米内点击场景气泡打开 `PanelShop`，切换四个页签浏览商品并点击右下购买按钮。
- **七区摆渡**：持有虾池船票后走向 Z1 出航点 `Z1_FerryOut (-560, 1.2, -10)` 点击上船气泡，观察 5 秒倒计时横幅后抵达 Z2 虾池；在 Z2 返航点点击返航气泡免费回到 Z1。
- **烧烤（Z3+）**：到达 Z3 蟹湖及以上区域，在道具栏选中一条未烤鱼，走到烤炉 2 米内点击「烧烤」气泡开烤，盯住 `GrillPanel` 倍率读数在 2.0～2.5 秒点击 `GrillTakeout`「取出」，或等待 4.5 秒观察烤糊爆炸扣血。

## Driving it with tools/cli.lua & editor-cli

Preconditions:

- `lua .agents/skills/verify-se-fish/scripts/doctor.lua [--instance <id>]` 退出码为 `0`，使用独立 QA 存档槽且已完成 `deploy`。
- 试玩已就绪并已关闭新档 `ScreenStory`，记下 `<session>`。

1. **离线 A/B 级规则验证（钓鱼佬回收/兑换、商店原子结算/限购、摆渡航线、烧烤曲线与两段确认）**：
   ```bash
   busted tests/native/ferry_test.lua tests/native/ferry_ui_test.lua tests/native/spec/07_shop_purchase_limit_test.lua tests/native/spec/07_shop_settlement_atomic_test.lua tests/native/spec/07_coin_page_placeholder_test.lua tests/native/spec/10_grill_curve_test.lua tests/native/spec/server_shop_feed_311_test.lua tests/native/spec/client_shop_interaction_311_test.lua tests/native/spec/server_economy_312_test.lua tests/native/spec/client_economy_312_test.lua tests/native/spec/server_grill_310_test.lua tests/native/spec/client_grill_310_test.lua
   ```
   期望退出码 `0`。

2. **试玩验证钓鱼佬喂食与商店购买/拒绝**：
   - 寻路走到 `(-628, 1, 55)` 选中鱼饵或鱼获触发喂食（点击场景气泡或发正式 `InteractAction { target = 'fisherman', action = 'Feed', seq = 1 }`），核对 `store.coin:now()` 与 `[SaveHost] 落账`；
   - 寻路走到 `(-604, 1, 55)` 打开 `PanelShop`，连拍两张截图保存 `tmp/verify-se-fish/<run-id>/shop-tabs-a.png` 与 `shop-tabs-b.png`，用 `read_file` 审图核对四分页、新品高亮与价格/限购无遮挡（条款 `7-26`、`7-27`）；
   - 验证金币不足或达限购上限购买时服务端返回拒绝、`[SaveHost] 结算拒绝` 且金币不变成负数；金币充足购买后运行 [probe_online_players.lua](../scripts/probe_online_players.lua) 核对金币扣减与物品入栏。

3. **试玩验证摆渡与 Z3+ 烧烤路径**：
   - 持票走到 `(-560, 1.2, -10)` 附近触发上船，核对 `FerryCountdown` 显示及 5 秒后 `probe_online_players.lua` 的 `zone` 递增且船票扣除；触发返程核对不扣票即时返回；
   - 在 Z3+ 烧烤点 2 米内选中未烤鱼开烤，抓拍 `grill-active.png` 核对倍率两位小数读数清晰无遮挡（条款 `10-26`、`10-27`），分别实测 2.0～2.5 秒 `Take` 取出增值与 >4.5 秒烤糊扣 30 血。

## Gotchas

- **`PanelShop` 动态容器 vs 静态 `ScreenShop`**：`data/UINodes.lua` 预置了隐藏的静态 `ScreenShop`，而运行时真实打开的商店挂载在动态容器 `PanelShop` 下且两者含同名子节点（`BtnShopPage1..4`、`BtnShopBuyDetail`）；用 `GameUI:find_child_ui_node` 检查可见性前必须先定位 `PanelShop` 再搜其子树。
- **喂食与烧烤都是「先选物、再点 3D 场景气泡」**：`PanelFisherman` 只负责对话，卖鱼和信物兑换都在选中物品后点 `BtnFishermanFeed*`；烧烤也没有前置选物弹窗，而是先在道具栏选中未烤鱼再点 `BtnGrill*` 直接开烤弹出 `GrillPanel`。
- **Z1/Z2 无烧烤点（10-01）且外围 `grill_runtime.lua` 已损坏**：烧烤点从 Z3（蟹湖）起设置；仓库旧探针 `tests/probes/grill_runtime.lua` 仍查找静态化前的 `Z3_Grill` Unit 并在服务端错调 `:FireServer`，不可用于当前试玩验证。
- **浮点比较陷阱（4-22、10-10）**：烤制与个体倍率结算向下取整，断言金币时一律用整数比较。
- **平台商品占位边界**：第 4 页跳转的 `ScreenPlatform` 依赖占位 `goodsId`（[production-switches.md](../../../../docs/acceptance/production-switches.md)），编辑器内仅验证界面跳转与占位回包，不宣称真实平台扣费。
