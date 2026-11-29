# 单人钓鱼主循环（Solo Fishing Loop）

玩家在 Z1 鱼塘从零起步拾取免费蚯蚓喂食钓鱼佬攒够 5 金币购买新手鱼竿，走到岸边面向水面抛竿并消耗鱼饵，约 3 秒上钩后点击收线区域把进度从 50% 推满 100% 举鱼上岸，经 1.2 秒保护期后放下活鱼（普通/极品鱼逃回水域，精英/首领鱼进入战斗并显示头顶逃跑条与出招预警）。

## Sub-features

- `fishing-zero-coin-bootstrap` — 新档 0 金币起手：在 Z1 五个刷新点拾取免费蚯蚓（15 秒刷新），喂食钓鱼佬换满 5 金币并在钓场商店购入 `starterRod`。
- `fishing-invalid-cast` — 落点不在可钓水域（`reason = "invalidLanding"`）时服务端拒绝抛竿、不扣鱼饵并保持 `phase = "idle"`。
- `fishing-cast-and-bite` — 面向有效水面（前方 5 米落水）扣 1 份选中鱼饵进入 `phase = "cast"`（主按钮变 `"收竿"`），约 3 秒抽鱼进入 `phase = "hooked"`，弹出 `ReelMask`、`ReelProgress`、`BtnReelClose` 且主按钮变 `"点击收线"`。
- `fishing-reel-success` — 收线从 50% 起步（每秒衰减 5%、每次收线升 5%），推到 100% 进入 `phase = "landed"` 举鱼；首 1.2 秒（`LandedHoldSec`）主按钮为禁用态 `"已上岸"`，随后切换为可点 `"放下"`。
- `fishing-drop-dispatch` — 点击 `"放下"`（`Drop`）后主按钮恢复 `"抛竿"`；普通/极品鱼向最近水域逃脱，精英/首领鱼进入战斗并在 3D 世界挂载头顶逃跑条 `FishFleeBar_<id>`、出招叹号 `FishWarn_<id>` 与屏边预警 `WarnEdge_<id>_*`。

## How to get to it (user POV)

- 新档首次进入 Z1 鱼塘先点 `ScreenStory` 底部的 `BtnStoryConfirm` 解锁主 HUD。
- 若无鱼竿且金币不足 5：巡游 Z1 五个免费蚯蚓点（`(-640, 1, 78)`、`(-628, 1, 84)`、`(-616, 1, 86)`、`(-604, 1, 84)`、`(-592, 1, 78)`）拾取蚯蚓，走到钓鱼佬 `Z1_Fisherman (-628, 1, 52)` 喂食换满 5 金币，再回刷新后的蚯蚓点补捡鱼饵，随后到商店 `Z1_Shop (-604, 1, 52)` 买新手鱼竿（5 金币）。
- 在底部道具栏点选鱼竿格（使 `item_bar.selectedSlot` 指向鱼竿），在左侧 `BaitBar` 点选 `baitPopupCell_worm`（普通鱼饵），从岸上 `(-630, 1, 46)` 走向北岸边 `(-630, 1, 38.0)` 面向 `-Z` 水面，点击主行动按钮 `ItemAction2`（其文本子节点 `BtnItemActionLabel` 显示 `"抛竿"`）。
- 上钩后连续点击收线遮罩 `ReelMask` 或 `ItemAction2`（勿点右上/旁侧放弃按钮 `BtnReelClose`「结束收线」）；推满 100% 举鱼并等按钮由 `"已上岸"` 变为 `"放下"` 后，走回岸上点击 `ItemAction2` 放下活鱼。

## Driving it with tools/cli.lua & editor-cli

Preconditions:

- `lua .agents/skills/verify-se-fish/scripts/doctor.lua [--instance <id>]` 退出码为 `0`，`QaSlot` 为非空 QA 存档槽，且已完成 `lua tools/cli.lua deploy`。
- 试玩已启动（`"$CLI" --editor-instance <id> play start --wait-ready --wait-timeout 60 --json`），记下 `<session>`，且已关闭新档 `ScreenStory`（`active_modal == nil`）。

1. **离线 A 级前置基线（确认抛竿接线、收线规则与世界预警全绿）**：
   ```bash
   lua tools/cli.lua test spec -- tests/native/spec/04_fishing_reel_rules_test.lua tests/native/spec/server_cast_reel_302_test.lua tests/native/spec/server_main_cast_wiring_test.lua tests/native/spec/client_reel_overlay_302_test.lua tests/native/spec/client_cast_source_302_test.lua tests/native/spec/issue_422_flee_world_warnings_test.lua
   ```
   期望退出码 `0`。

2. **核验在线玩家、鱼竿与鱼饵就绪**：
   ```bash
   CLI="$USERPROFILE/.eggitor/cli/editor-cli.exe"
   "$CLI" --editor-instance <id> exec --platform server --file D:/dev/github/se-fish/.agents/skills/verify-se-fish/scripts/probe_online_players.lua --json
   "$CLI" --editor-instance <id> log grep "VERIFY_PLAYERS" --play-session <session> --max-matches 50
   ```
   期望看到配对的 `SUMMARY count=1 mode=solo runtime=true`、`PLAYER ... save=ready rod=true worm>=1` 与 `END`。若为 0 金币空档，先按上节路径巡游 5 个蚯蚓点拾取 → 钓鱼佬 `(-628, 1, 55)` 喂食凑 5 金币 → 补捡刷新蚯蚓 → 商店 `(-604, 1, 55)` 购入 `starterRod`。

3. **陆地非法抛竿校验（不扣饵）与北岸寻路就位**：
   - 在陆地（如 `(-604, 1, 55)`）确认鱼竿已选中（注意 `SelectSlot` 是开关：仅当 `_G.ClientSpoke.Store.item_bar:now().selectedSlot ~= 1` 时才发 `SelectSlot`）并发起一次抛竿，验证 `store.cast:now()` 返回 `phase = "idle"`、`result.reason = "invalidLanding"` 且 `item_bar.bait.worm` 不变；
   - 使用**不带 `--joystick`** 的寻路命令分两段走向北岸，使角色自然朝向 `-Z` 水面（前方 5 米落入 `fishPond.water.8`）：
     ```bash
     "$CLI" --editor-instance <id> input move-to -630 1 46 --json
     # 轮询 input state 到距离 <= 1.2m 后再走近岸边：
     "$CLI" --editor-instance <id> input move-to -630 1 38.0 --json
     # 到点后执行：
     "$CLI" --editor-instance <id> input stop --json
     lua tools/cli.lua screenshot --out tmp/verify-se-fish/<run-id>/fishing-before.png
     ```

4. **执行有效抛竿 → 上钩 → 收线 → 举鱼保护期 → 放下**：
   - 触发抛竿（真实点击 `ItemAction2` 画面坐标或发送正式 `CastAction { action = 'Cast', slot = 1, itemId = 'starterRod' }`），核对 `store.cast:now().phase == "cast"` 且 `BtnItemActionLabel.Text == "收竿"`；
   - 有界轮询约 3 秒至 `phase == "hooked"`，核对 `ReelMask.Visible == true`、`BtnItemActionLabel.Text == "点击收线"`；
   - 连续点击 `ReelMask`（或按正式收线批次发送 `ReelInRE { s = reelSession, n = 2, q = q }`，间隔 ≥0.18s 低于高频限流）推至 `phase == "landed"`，核对刚上岸时按钮显示 `"已上岸"`，抓拍 `fishing-lifted.png` 复核头顶举鱼无遮挡（对照条款 `4-30`）；
   - 等待约 1.2 秒按钮变为 `"放下"` 后触发放下，抓拍 `fishing-dropped.png`，核对鱼饵净扣 1 份、主按钮恢复 `"抛竿"`，且精英/首领鱼出现 `FishFleeBar_<id>`（对照条款 `4-31`）。

5. **证据检查与归档**：
   将命令、完整日志节选与双帧截图保存到 `tmp/verify-se-fish/<run-id>/`；正式 C 级条款取证（`4-29`～`4-31`）写入 `docs/acceptance/evidence/<session>/session.md` 并跑 `lua tools/cli.lua acceptance --infer`。

## Gotchas

- **`SelectSlot` 是 Toggle 开关**：客户端 `store.item_bar:now()` 使用小驼峰字段 `selectedSlot`（且快照挂有冻结元表，不可用 `pairs` 遍历判空）；若鱼竿已在选中态再次发 `SelectSlot(1)` 会取消选中导致服务端报 `invalidRod`。
- **可点击节点 vs 文本节点 vs 放弃按钮**：主行动按钮可点击节点为 `ItemAction2`（`BtnItemActionLabel` 只是子节点标签）；收线时点击 `ReelMask` 或 `ItemAction2` 升进度，点 `ReelProgress` 进度条无效（条款 `4-09`），误点 `BtnReelClose`（「结束收线」）会直接主动放弃本次收线。
- **鱼饵浮层小写前缀与首领饵规则（4-17、4-18）**：`BaitBar` 展开后的单元节点名为小写前缀 `baitPopupCell_<id>`；首领饵只有在 `BaitBar` 中被显式选中时才会优先触发首领判定（背包仅持有但未选入 `BaitBar` 时仍消耗当前选中的普通鱼饵）。
- **脱钩状态产品现状差异（条款 `4-11`）**：规格要求进度降至 0% 脱钩后须再点一次「收竿」才恢复可抛竿，但当前 `server/world_host/fishing_phase.lua` 在 `unhooked` 时直接清空会话回到 `idle`——核验该条款时如实按 Product gap 记录，不要伪报两步收竿已生效。
- **外围旧探针 `tests/probes/pond_loop_runtime.lua` 已漂移**：该脚本属于单端服务端探针，且当前残留 `#337` 前的 PascalCase 方法名字符串检查（L539–559）与旧原点坐标（L107–110 位于 `(5, -9)`，与当前 Z1 鱼塘 `-630` 偏移约 600 米），直接运行会在 `CHECK-FAIL` 暂停，勿用其充当单人闭环验证入口。
