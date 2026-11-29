# 9. 多人规则

> 本文件是《渔力全开》规格第 9 节的条款清单。格式与必填项见 [TEMPLATE.md](TEMPLATE.md)，小节索引见 [README.md](README.md)。
> 本节按组物理分开成**四张表**：**契约**是接口与共享世界必须成立的接缝，**规则**是可与实现解耦的玩法判定，**功能**是需要新建的小队系统与队伍界面，最后的 **C 级（试玩取证）** 小节专收只能用试玩观察取证的条款。
> 本节按 [ADR-0029](../adr/0029-scope-completeness-and-placeholder-first.md) 的范围口径执行：规格内的条款没有永久出界。小队已取证（9-02、9-06～9-11、9-19～9-22，证据在 `tests/native/spec/server_squad_314_test.lua` 与 `tests/native/spec/client_squad_314_test.lua`）；伤害入口相关条款（9-01、9-12～9-16）取证归各自的子单；抢救条款（9-03、9-17、9-18）由 `tests/native/spec/09_rescue_test.lua` 走 InteractAction / SurvivalAction 业务入口取证；9-05 只取了「抢救」这一句的证，伤害与队伍变更两段仍归各自子单，所以它登记在 `tools/acceptance.lua` 的 `M.INFER_EXCEPTIONS` 里，整体保持 `unverified`；C 级条款没有会话记录时由反推标成 `blocked`。

## 契约

| ID | 条款 |
| --- | --- |
| 9-01 | 伤害结算只走统一的伤害入口，队友免伤、鱼塘免伤与安全区豁免都作为该入口内的判定分支接入，不另写一套单人伤害路径（B） |
| 9-02 | 玩家身份（含所属小队）只由服务端维护，客户端无法通过请求改写自己或他人的队伍归属（A） |
| 9-03 | 濒死、抢救中、恢复与死亡之间的状态转换只经同一个抢救状态转换接口完成，抢救不能绕过该接口直接改血量或濒死标记（B） |
| 9-04 | 多人同场时活鱼、地面物品、摆渡与设施仍是共享世界里的同一份权威副本，不因当前单人开发而改成按玩家各存一份（B） |
| 9-05 | 伤害、抢救与队伍变更在重复请求、同时触发和断线重连下都只结算一次，重放同一请求不产生第二次效果（B） |

## 规则

| ID | 条款 |
| --- | --- |
| 9-06 | 一支小队最多 3 名玩家，第 4 名玩家无论走邀请还是接受邀请都加不进队伍（A） |
| 9-07 | 只有在与目标玩家距离 2 米以内时才能发起组队邀请，超出距离的邀请被拒绝且不产生待处理邀请（A） |
| 9-08 | 邀请发出后 10 秒内未被处理即按拒绝结算，超时后接受邀请不生效、队伍组成不变（B） |
| 9-09 | 队员离线后自动退出小队，小队名单里不再保留该玩家，人数按减一重算（B） |
| 9-10 | 小队人数少于 2 人时解散，剩余玩家回到无队伍状态（A） |
| 9-11 | 队员可以主动离队，离队后立即不再享有该小队的免伤（A） |
| 9-12 | 同队玩家之间的攻击不造成任何伤害，近战、枪械与范围伤害都按 0 结算（A） |
| 9-13 | 鱼塘区内任意两名玩家之间都免伤，不论是否同队（A） |
| 9-14 | 鱼塘以外的钓鱼区，非同队玩家之间的攻击正常造成伤害（A） |
| 9-15 | PK 的开启不以在线人数达到 8 为条件，人数不足时同一条判定规则仍然成立（A） |
| 9-16 | 安全区只约束玩家之间的伤害，不阻止鱼对玩家造成伤害（A） |
| 9-17 | 其他玩家可以抢救濒死玩家，濒死者不必只靠本人使用肾上腺素解除（A） |
| 9-18 | 他人抢救成功后，濒死玩家恢复血量上限的 10%（A） |

## 功能

| ID | 条款 |
| --- | --- |
| 9-19 | 小队系统：组队、邀请、接受与拒绝、主动离队、解散的服务端判定与队伍名单维护（A） |
| 9-20 | 队伍界面：在 HUD 上显示本队队友及每名队友的当前血量（A） |
| 9-21 | 收到组队邀请时的界面提示与 10 秒倒计时展示（A） |
| 9-22 | 队伍归属进入存档，断线重连后按原队伍状态或明确的解散结果恢复（B） |

## C 级（试玩取证）

| ID | 条款 |
| --- | --- |
| 9-23 | 队伍界面上的队友头像与血量在实机分辨率下可读，不与左上角自身血量重叠（C） |
| 9-24 | 2 米邀请的操作距离在场景里够用：不需要贴到重合，也不会误选到旁边经过的玩家（C） |
| 9-25 | 玩家能凭场景与提示分辨当前处于免伤区还是可 PK 区，边界不产生错误预期（C） |

## How to get to it (user POV)

1. 两名及以上玩家进入同一共享世界后均出生在 Z1 鱼塘（安全区）：在 Z1 鱼塘内，不论是否同小队，玩家之间挥砍、射击或范围爆炸均互相免伤（按 0 结算），但放下的精英与首领活鱼照常对玩家造成伤害。
2. 玩家乘摆渡前往 Z2 虾池至 Z7 火山岛任一钓鱼区后即进入 PK 区（无需在线满 8 人）：非同小队玩家之间的近战、枪械与范围攻击正常造成伤害。
3. 两名玩家在 2 米距离内发起组队邀请（每支小队上限 3 人）：受邀玩家屏幕顶部弹出组队邀请条并开始 10 秒倒计时，点击接受后双方结成小队，右上角小队面板（`PartyHud`）实时显示队友名称与当前血量；同小队成员在 PK 区内互相免伤。队员离线或主动离队后立即移出名单并重算免伤，人数少于 2 人时小队自动解散。
4. 当某名玩家血量耗尽进入濒死倒地状态时，其他任意玩家走近其 2 米范围内会出现抢救交互按钮，完成抢救后濒死玩家解除倒地并恢复血量上限的 10%。

## Driving it with tools/cli.lua

本节按 [ADR-0044](../adr/0044-editor-local-multiplayer-and-ai-playtest.md) 拆为四层验证路径，不同证据等级严禁混用：

**1. L1 离线多连接代码路径（A/B 级主路径，无需启动编辑器）：**

```bash
# 跑小队系统、已在小队中邀请反馈、客户端小队界面、PK 免伤过滤、他人抢救与多连接契约 spec 用例
lua tools/cli.lua test spec -- tests/native/spec/09_invite_in_party_test.lua tests/native/spec/server_squad_314_test.lua tests/native/spec/client_squad_314_test.lua tests/native/spec/09_pk_damage_filter_test.lua tests/native/spec/09_rescue_test.lua tests/native/spec/19_multiplayer_local_link_test.lua

# 直接运行本地多连接运行时探针（验证 8+ 连接进出、共享世界权威副本与状态隔离）
lua tests/probes/local_link_runtime.lua

# 核对验收矩阵与 M.INFER_EXCEPTIONS 例外状态
lua tools/cli.lua acceptance --check
lua tools/cli.lua acceptance --infer
```

**2. L2 单窗调试插件 AI（仅用于单窗排障，不计入 C 级签收）：**

在单窗试玩中点开试玩窗口 **调试插件 → AI → 添加AI / 切换AI**，随后可跑辅助脚本 `lua .agents/skills/verify-se-fish/scripts/probe_local_mp_run.lua --mode debug-ai` 排查同场假人受击或邻近交互。

**3. L3 编辑器本地多人测试多客户端窗口（C 级 `9-23`～`9-25` 试玩取证主路径）：**

`editor-cli 0.20.20` 的 `play start` 只会拉起单客户端窗口；多窗口联调须先执行 `qa-slot new` 与 `deploy`，再在编辑器顶部菜单点 **测试 → 测试页签 → 本地多人测试 → 开始**（设置 2～4 个客户端窗口）：

```bash
# 1. 部署最新代码后，在编辑器 UI 手动点击「测试 -> 本地多人测试 -> 开始」
lua tools/cli.lua qa-slot new
lua tools/cli.lua deploy
lua tools/cli.lua editor open

# 2. 注入在线玩家枚举探针，确认日志输出 SUMMARY count>=2 mode=multiplayer
editor-cli exec --platform server --file .agents/skills/verify-se-fish/scripts/probe_online_players.lua
editor-cli log grep "ONLINEMP" --play-session <play_session> --max-matches 30

# 3. 驱动本地多窗组队/PK/抢救辅助探针，并在多窗口间核对 HUD 与 PK 区提示
lua .agents/skills/verify-se-fish/scripts/probe_local_mp_run.lua --mode local-mp

# 4. 枚举全部试玩客户端窗口句柄并逐窗截图留证
lua tools/cli.lua screenshot --list
lua tools/cli.lua screenshot --all
```

**4. L4 共建多人测试与真实平台联机：** 真实多账号、跨设备网络与 8 人以上真实容量结论单列进[生产开关台账](production-switches.md)第 7、10、13 项。

## Gotchas

- `9-05` 包含伤害、抢救与小队变更三类重放幂等，目前仅「抢救」子句在 `09_rescue_test.lua` 取证，其余两段归对应子单，因此登记在 `tools/acceptance.lua` 的 `M.INFER_EXCEPTIONS` 中保持 `unverified`；未补全全部三段前严禁移除该例外。
- **L2 调试插件 AI 不能充当 C 级多人证据**：单窗 AI 无法验证多客户端各自的 `PartyHud` 布局、受邀弹窗与双端视角，C 级 `9-23`～`9-25` 必须在 L3 本地多人测试多窗口（或 L4）下取证。
- 客户端 `SquadView` 已实现右上小队血条、顶部 10 秒受邀横幅与 2 米濒死抢救气泡，服务端 `SquadDock` 已实现 `PartyAction`（`Invite` / `Accept` / `Decline` / `Leave`），但客户端尚无点选邻近玩家发起邀请或主动离队的常驻按钮：L3 验证 `9-23` 时可通过客户端 `exec` 建立小队观察 HUD 重叠情况，而验证 `9-24`（2 米点选操作手感）若缺少玩家侧发起入口须如实报缺口，绝不能拿脚本直发事件冒充玩家手动操作通过。
- Z1 鱼塘安全区只免除**玩家对玩家**的伤害，不免除活鱼对玩家的攻击（`9-13`、`9-16`）；Z2 起 PK 规则在 2 人同场时即生效，不以在线满 8 人为前提（`9-15`）。
- 解除他人濒死倒地统一称「抢救」（恢复血量上限 10%，`9-17`、`9-18`），不要与死亡后的「复活」混用。
