# 战斗、濒死与复活（Combat & Survival）

玩家通过武器栏切换近战武器或枪械（含弹药 HUD 与手动/自动换弹）、或在道具栏直接短按/长按投掷爆炸物攻击活鱼，观察活鱼弱点扇形与出招预警；遭受致命伤害时依次经历濒死（15 秒锁血 1 点、免伤）、死亡（30 秒免费等待原地虚弱复活，或受生产开关控制的广告/金豆复活入口）与状态恢复。

## Sub-features

- `combat-melee-ranged-reload` — 左侧 `WeaponBar`（浮层节点 `weaponPopupCell_<id>`）装备近战或远程武器后挂载 `BtnAttack`；枪械额外显示 `AmmoHud`/`AmmoLabel` 与换弹键 `ReloadControl`/`BtnReload`（弹匣打空或手动点击进入装填读条）。
- `combat-throwable-aim-and-cast` — 爆炸物（`item132`/`item133`/`item134`）无需预选进武器栏，在道具栏选中后主按钮变为 `"投掷"`：短按向角色前方 20 米直投，长按拖出 3D 落点指示器 `ThrowLandingIndicator` 与顶部提示 `ThrowAimBanner`，松手按落点结算范围伤害。
- `combat-fish-warnings-and-weakspot` — 战斗鱼在世界中渲染头顶逃跑倒计时条 `FishFleeBar_<id>`、攻击前摇叹号 `FishWarn_<id>`、视野外屏边红三角 `WarnEdge_<id>_*` 及身后弱点扇形区。
- `survival-downed-and-dead` — 致命伤害触发濒死（`SurvivalPhase == "downed"`，15 秒锁血 1、饥饿暂停、显示 `SurvivalBanner` 与 `SurvivalAdrenaline`）；15 秒到期进入死亡（`phase == "dead"`，隐藏肾上腺素按钮，保留 `SurvivalAdRevive` 与 `SurvivalPaidRevive`）。
- `survival-free-and-placeholder-revive` — 死亡 30 秒到期原地免费复活（恢复 10% 血量上限、至少 10% 饥饿，挂载 `SurvivalWeak` 显示 `"虚弱中：移动速度减半"` 持续 60 秒，库存与成长不清空）；默认生产开关下点击广告/金豆复活会被安全拒绝且不挂起倒计时。

## How to get to it (user POV)

- 购买近战/枪械后点击左侧 `WeaponBar` 展开浮层点 `weaponPopupCell_<id>` 装备，接近活鱼点击右下 `BtnAttack` 攻击；持枪时观察 `AmmoLabel` 余弹并点 `BtnReload` 换弹；持爆炸物时在道具栏点选对应格，短按或长按主按钮 `"投掷"`。
- 在战斗中被活鱼击至致命伤害（或饥饿耗尽持续扣血致死），观察屏幕中央弹出 `SurvivalBanner`（濒死态含 `SurvivalTitle`、`SurvivalCountdown`、`SurvivalAdrenaline`、`SurvivalAdRevive`、`SurvivalPaidRevive`）。
- 等待 15 秒进入 `dead`（确认 `SurvivalAdrenaline` 隐藏），再等待 30 秒触发免费原地弱复活并观察 `SurvivalWeak` 横幅。

## Driving it with tools/cli.lua & editor-cli

Preconditions:

- `lua .agents/skills/verify-se-fish/scripts/doctor.lua [--instance <id>]` 退出码为 `0`，使用独立 QA 存档槽且已完成 `deploy`。
- 试玩已就绪并已解锁新档开场剧情，记下 `<session>`。

1. **离线 A/B 级规则验证（近战/枪械换弹/爆炸物投掷、世界预警、濒死/死亡/占位复活互斥）**：
   ```bash
   busted tests/native/weapon_system_test.lua tests/native/spec/06_blast_fish_test.lua tests/native/spec/06_shotgun_pellets_test.lua tests/native/spec/06_ai_target_test.lua tests/native/spec/client_attack_view_300_test.lua tests/native/spec/client_main_hud_item_bar_test.lua tests/native/spec/issue_422_flee_world_warnings_test.lua tests/native/spec/11_ad_revive_placeholder_test.lua tests/native/spec/server_life_phase_298_test.lua tests/native/spec/client_survival_overlay_298_test.lua tests/native/spec/server_weapon_pk_300_test.lua
   ```
   期望退出码 `0`。

2. **记录战前玩家状态（血量/饥饿/武器/库存）**：
   ```bash
   CLI="$USERPROFILE/.eggitor/cli/editor-cli.exe"
   "$CLI" --editor-instance <id> exec --platform server --file D:/dev/github/se-fish/.agents/skills/verify-se-fish/scripts/probe_online_players.lua --json
   "$CLI" --editor-instance <id> log grep "VERIFY_PLAYERS" --play-session <session> --max-matches 50
   lua tools/cli.lua screenshot --out tmp/verify-se-fish/<run-id>/combat-before.png
   ```

3. **试玩触发武器攻击、换弹/投掷与受击濒死**：
   - 装备武器接近活鱼点击 `BtnAttack`（枪械同步检查 `AmmoHud` 余弹扣减与 `BtnReload` 装填，爆炸物检查长按 `ThrowLandingIndicator` 显现与松手爆炸），连拍两帧截图核对出手动作、伤害飘字与活鱼预警（条款 `6-35`～`6-37`）；
   - 如需辅助诊断服务端精英战斗数值时序，可投递单端集成探针 `tests/probes/crab_combat_runtime.lua` 或 `shrimp_combat_runtime.lua`（注明其为服务端集成探针，不替代客户端 UI 证明）；
   - 受致命伤进入濒死后，抓拍 `survival-downed.png` 并运行 `probe_online_players.lua`，期望看到 `phase=downed`、`hp=1` 且画面显示 `SurvivalBanner` 15 秒倒计时。

4. **验证死亡切换、占位复活默认拒绝与免费弱复活副作用**：
   - 等待 15 秒进入 `phase=dead`，确认 `SurvivalAdrenaline` 已隐藏；默认生产配置下触发一次 `SurvivalAction { action = 'AdRevive' }`，确认服务端安全拒绝且 `SurvivalCountdown` 倒计时继续走完、不卡死在 `platformPending`；
   - 再等待 30 秒观察自动原地复活，抓拍 `survival-revived.png` 并重跑 `probe_online_players.lua`，期望 `phase=alive`、`hp` 为上限 10%、客户端 `SurvivalWeak` 可见，且金币与库存未丢失。

## Gotchas

- **默认生产开关 vs 占位复活通道（[ADR-0036](../../../../docs/adr/0036-platform-commerce-and-ads-not-verifiable-in-editor.md)）**：生产默认配置下广告与金豆占位通道关闭，点击 `SurvivalAdRevive` / `SurvivalPaidRevive` 会立即收到拒绝回包且倒计时照常推进；仅在显式开启占位测试开关的离线单测（`11_ad_revive_placeholder_test.lua`）中才会进入 `platformPending` 挂起倒计时。发布守卫见 `lua tools/cli.lua test spec -- --filter='19%-13'`。
- **空手攻击与濒死呼救按钮的产品现状（条款 `6-01`、`11-06`）**：当前客户端 `client/views/attack_view.lua` 在未装备武器（`equipped_weapon == nil`）时不挂载主 HUD `BtnAttack`，且 `survival_overlay_view.lua` 未渲染独立「呼救」按钮触发 `CallHelp`——验证这两条时按真实产品现状报告 Product gap，勿用直发服务端消息冒充 UI 按钮已存在。
- **武器浮层小写节点名**：`WeaponBar` 浮层单元节点名为小写前缀 `weaponPopupCell_<key>`（与 `baitPopupCell_<key>` 一致），查找节点时注意大小写。
- **禁止直接改血量冒充战斗受击**：证明完整受击濒死链路须经真实活鱼伤害、烤糊爆炸或饥饿扣血，若为单测复现后段复活时序而用服务端探针扣血，必须在证据中明示「前置受击构造方式」。
- **濒死/死亡退局恢复（11-25～11-27）**：测试退局恢复时，在 `downed`/`dead` 或虚弱态下执行 `play stop` 再同槽 `play start`，核对安全落点与剩余虚弱时长未重置为完整 60 秒。
