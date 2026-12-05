# QA 存档槽、退出重进与恢复（Save & Rejoin）

玩家在隔离的 QA 存档槽中产生个人持久状态变更（开场剧情已读、金币、库存、装备、成长），等待服务端异步写档排空后停止试玩并同槽重进，个人持久状态完整恢复；共享世界对象（活鱼、地面物品）与个人会话态（抛竿/收线/烧烤占用）严格遵守状态边界，不复制、不丢失、不串档。

## Sub-features

- `save-qa-slot-isolation` — `lua tools/cli.lua qa-slot new` 改写 `common/rules/game_cfg.lua` 隔离出全新 QA 存档槽，服务端启动后由 `SaveHost.slot_pinned` 锁定当局槽位，与正式档及其他槽位互不污染。
- `save-rejoin-persistence` — 确认 `SaveHost` 落账排空后停止试玩并同槽重进，已读剧情标记、个人金币、道具栏/背包物品、武器与已解锁区域保持连续。
- `save-world-state-boundary` — 共享世界的活鱼与地面掉落物不写入个人存档，重进时不复制成第二份。
- `save-session-fencing` — 存档未就绪（`SaveState ~= "ready"`）前拒绝可变操作；离线/重连时旧会话异步回调不覆盖新会话存档，退出时烧烤/抽奖等会话有确定结算。

## How to get to it (user POV)

- 玩家在单局试玩中完成可观察的持久变更（例如新档读完开场剧情、在 Z1 买一根新手鱼竿或喂食钓鱼佬使金币变化）。
- 退出当前对局（试玩停止），随后以同一账号重新进入地图。
- 核对画面与背包：开场剧情不再重复锁屏，金币、鱼竿与物品格位仍在，且角色落在合法安全落点。

## Driving it with tools/cli.lua & editor-cli

Preconditions:

- 已记录开跑前的 `QaSlot`（`lua tools/cli.lua qa-slot status`），以便 Cleanup 原样恢复。
- 当前未在试玩中（若已在试玩中，先 `"$CLI" --editor-instance <id> play stop --json` 并轮询回到空闲编辑态再改槽与部署）。

1. **离线 B 级会话与存档契约校验**：
   ```bash
   lua tools/cli.lua test spec -- tests/native/spec/18_session_settlement_contract_test.lua tests/native/spec/player_tree_state_sync_test.lua
   ```
   期望退出码 `0`。

2. **创建新 QA 存档槽并部署（第一局 `session-1`）**：
   ```bash
   CLI="$USERPROFILE/.eggitor/cli/editor-cli.exe"
   lua tools/cli.lua qa-slot new
   # 记下新生成的槽名 <slot-id>
   lua tools/cli.lua deploy
   "$CLI" --editor-instance <id> play start --wait-ready --wait-timeout 60 --json
   ```
   执行 [probe_online_players.lua](../scripts/probe_online_players.lua) 有界轮询 `VERIFY_PLAYERS` 的 `SUMMARY ... END`，确认 `qa_slot=<slot-id>`、`slot_pinned=true`、`save=ready`、`coins=0`。

3. **产生可观察持久变更并确认落账排空**：
   - 通过真实跨端操作完成开场剧情解锁、喂食换金或购买新手鱼竿；
   - 再次执行 `probe_online_players.lua` 并检索 `[SaveHost] 落账` 日志，确认 **`save=ready`、`save_paused=false`** 且 `save_rev` 已递增，`rod=true`（或 `coins` 已更新），抓拍 `tmp/verify-se-fish/<run-id>/rejoin-before.png`。

4. **停止试玩 → 同槽重进（切勿再次执行 `qa-slot new`）**：
   ```bash
   "$CLI" --editor-instance <id> input stop --json || true
   "$CLI" --editor-instance <id> play stop --json
   # 有界轮询 status --json 直到 edit_mode=true, in_game_runtime=false, editor_state="idle"
   "$CLI" --editor-instance <id> play start --wait-ready --wait-timeout 60 --json
   ```
   记下新会话 `session-2`，等待 `save=ready` 后运行 `probe_online_players.lua` 并抓拍 `tmp/verify-se-fish/<run-id>/rejoin-after.png`。

5. **核对前后状态**：
   - 期望 `session-2` 的 `ScreenStory` 未再弹出，`coins`、`rod`、`ibar`/`bag` 与 `session-1` 退出前一致；
   - 若 `session-1` 退出前场上有未拾取的地面鱼获或活鱼，核对重进后未在个人库存中凭空复制（条款 `18-27`）。

## Gotchas

- **停试玩前先确认异步写档已排空**：`SaveHost` 采用异步队列写档，操作刚返回即立刻强停试玩可能截断在途写请求；务必先从 `probe_online_players.lua` 确认 `save_paused=false` 且日志出现对应操作的 `[SaveHost] 落账` 后再执行 `play stop`。
- **试玩中禁止改槽或部署**：`SaveHost.slot_pinned` 在当局首次读档后锁定槽名，运行中改磁盘配置会导致双端认知分裂；必须先 `play stop` 回空闲编辑态再改 `qa-slot` 与 `deploy`。
- **同槽重进不要再跑 `qa-slot new`**：`qa-slot new` 会生成全新槽名看到空档；复进同一槽只需直接 `play stop` → `play start`。
- **`play stop` 会让 `map dirty` 变 true**：这是编辑器正常行为，不要因此直接丢弃用户未保存的场景编辑；重开地图前先查 `map dirty --json`。
- **Cleanup 必须恢复原 `QaSlot` 并 `deploy`**：验证结束后用 `lua tools/cli.lua qa-slot off`（或 `set <原槽名>`）还原 `common/rules/game_cfg.lua` 并执行 `lua tools/cli.lua deploy`（绝不直接 `git checkout` 冲掉同一文件的其他未提交修改）。
