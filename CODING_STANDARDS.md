# 编码规范

**约束**是官方公开契约，**项目规则**是本仓库的工程做法；教程的示例数值与完整生命周期方法集不额外要求。

## 命名

**项目规则**（`client/`、`server/`、`common/` 自写代码；分层口径、修订依据与豁免见 [ADR-0034](docs/adr/0034-self-written-code-snake-case.md)）：

- **文件、目录与点分 `require`**：一律 `snake_case`，全仓 `require` 一律使用点分路径（`common/rules/fish_catch.lua` → `require("common.rules.fish_catch")`），**禁止混用斜杠写法**（SE 自定义 `require` 按字面键缓存，点号与斜杠混用会触发同文件双实例化，见 [ADR-0045](docs/adr/0045-engine-undocumented-limits-and-self-managed-guards.md)）。
- **包限定命名与同目录唯一（U1）**：basename 只需在**同目录内唯一**，允许跨端/跨层对同一领域概念对称同名（如 `client/views/shop.lua`、`common/cfg/shop.lua`、`server/gameplay/player/shop.lua`），不再要求全仓 basename 唯一。新文件 basename 只写直接父目录尚未表达的部分（不再在 `client/views/` 下追加 `_view` 或在 `player/` 下追加 `player_`）；若去掉冗余词后仅剩通用角色词（如 `server_runtime.lua`、`host_adapter.lua`、`view_util.lua`）或涉及门禁识别后缀（`_host`、`_test`、`_spec`），保留原样。三端目录与文件名不得与 SE 内置服务名重名（[ADR-0033](docs/adr/0033-script-names-must-not-shadow-se-services.md)）。
- **禁止泄露框架拓扑词**：三端自写代码的文件名与目录名应使用领域或职责词，**禁止泄露底层响应式框架拓扑词**（`tree`、`leaf`、`dock` 按 `_` 分词段禁用，由 `tests/native/guards/naming_guard_test.lua` 守卫拦截）。
- **门面与私有子目录（Skynet 展开模式）**：单文件模块演进为多文件包时，采用同级同名 **`foo.lua`（公共门面）+ `foo/*.lua`（私有实现）** 展开，外部调用方只 `require("...foo")`，保证由单文件升格为包时外部路径零改动。**禁止**使用 `foo/init.lua` 作为业务包入口（SE 下 `require("...foo")` 与 `require("...foo.init")` 会双实例化，见 [ADR-0045](docs/adr/0045-engine-undocumented-limits-and-self-managed-guards.md)）。
- **模块表与调用点别名（Import Aliasing）**：模块表、类型名与 `local <Name> = require(...)` 绑定一律 `PascalCase`，保持**类型与值不同形**（官方类型 `State`、`World` 同理，不再单列豁免）。默认取文件名驼峰形，但不强制逐字等于文件名——跨层对称同名或名字较长时，允许调用点自定语义/消歧 `PascalCase` 短别名（例：`local ShopView = require("client.views.shop")`、`local ShopCfg = require("common.cfg.shop")`、`local Shop = require("server.gameplay.player.shop")`）。
- **其余标识符**：局部变量、参数、函数与方法名、自研 table 字段、协议字段一律 `snake_case`（`fish_count`、`get_reel_state`）；常量用 `UPPER_SNAKE_CASE`。
- **官方与整包契约原样（大写不管）**：五类——官方 API 成员与内置服务名（`OnServerEvent`、`World`、`*Service`）；EUI 节点与单位属性表键（`Name`、`Text`、`FontSize`、`Parent`、`Visible`）、Spoke 作用域名与运行期单位名字符串；`data/` 导出字段与 `EggyAPI.lua` 存根；对应策划表列的配置字段；**所有 `*/packages/` 整包**（`client/packages/`、`common/packages/`、`server/packages/`，含上游整包与本仓维护的自研包，如 `*_Script.lua` / `*_LocalScript.lua`）、`unit_scripts/`、编辑器生成物。
- **接口跟随**：实现官方或包内声明的接口时，方法名跟随接口，不改成 snake（例：ability 锚点接口的 `M.Attach`，包内按名调用，改了断链）；同名的自研方法若语义不同（例：`CarryMount.attach`），照常按自研规则改 snake——两者同名不冲突。
- **存量演进**：新增代码即时遵守上述规则；既有目录前缀/后缀冗余（如存量 `*_view.lua`、`player_*.lua`）不要求顺手混改，按独立改名 PR 分批拉平；存量 PascalCase 成员仅在对应层迁移时一次到位。
- **领域术语对齐**：三端自写代码的文件名、标识符、协议频道、配置字段、存档字段、EUI 节点名及玩家可见中文文案，一律以 [GLOSSARY.md](GLOSSARY.md) 的中英文术语为准，不引入 `_Avoid_` 禁用词（如 `party` / 「队伍」、`hotbar` / 「快捷栏」、`grade`、`minShopLevel` / 「商店等级」、`FishCoin` / 「鱼币」、`dying`、`safePoint`）。**四类豁免**：① 具体地名专名配置 ID（`forestIsland`、`beachIsland`、`reefIsland`、`volcanoIsland`）；② 策划原始编号物品键（`itemNNN`）；③ 英文代码标识符中以小写 `boss` 表达首领（中文文案仍须写「首领」）；④ `*/packages/`、`_trigger/`、`data/` 与引擎/外部契约名。

## API 与运行端

**约束**（[S0]、[S1]）：用 SE 公开 API，核对签名、对象类型和运行端；可能为空的结果先判空；位置、碰撞、文本等成员须从具备该能力的具体类型访问，普通 table 不能替代引擎数据类型；沙盒的 `getmetatable` 只接受 table。`game`、`Enums`、`Vector3`、`Color`、`Quaternion`、`CFrame`、`RemoteEvent` 是全局入口，`EggyAPI.lua` 只是类型存根。common 模块双端独立运行：table 修改不跨端同步，普通 Lua 变量不跨对局持久化。

**项目规则**：新增或变更 API 调用时，先用 `lua tools/cli.lua docs search <查询>` 查本地官方缓存（为空先 `docs sync`，缺的成员页用 `docs sync api <类型名>` 补），再与 `EggyAPI.lua` 存根核对版本差异；签名、语义与运行端都有依据才算查清，未查到的名称标 `[未查证]`，不作为已可用接口交付。缓存无精确成员时按 [editor-cli 检索](docs/agents/editor-cli.md)兜底，不用通用 Web 搜索替代官方依据。文档与实例不一致时记录并验证；CLI 的编辑时 `editor:GetService(...)` 示例不能用于玩法运行时。

## 模块与状态归属

**项目规则**（依据 [S0]、[S8]、[S19]）：

- server 持权威玩法状态（校验、结算、存储），client 管输入、UI、相机与本地表现，common 放双端配置、协议与共用逻辑；客户端只提交操作意图，结果由服务端判定。
- `main.lua` 组装模块、分发生命周期，业务逻辑归对应模块；依赖用 `local X = require(...)` 显式取得并保持单向，多模块协调由入口注入。
- 加载阶段只定义表、函数和必要的通信协议；事件绑定、UI 创建、玩家读取和玩法启动放进显式生命周期入口，纯配置模块加载时不获取 Service。
- 入口先接入已在线玩家、再启动 `ServerRuntime`（见 [server/main.lua](server/main.lua)），玩家入场钩子不能依赖启动回调已执行；宿主与 Spoke 树按显式顺序装配。
- 三端脚本目录与文件名不得与 SE 内置服务名同名（`World`、`MapData`、`Game`、`Camps`、`*Service`）：编辑器按服务名索引脚本树，重名子树同步时被跳过，见 [architecture 关键边界](docs/architecture.md)与 [ADR-0033](docs/adr/0033-script-names-must-not-shadow-se-services.md)。
- `pcall` 的业务失败要记录模块、操作、对象标识与错误内容，再按业务返回或清理，不继续报成功；包裹可能不存在的 UI/引擎 API 时允许忽略，同行注明理由。

## 文件体积

**项目规则**（依据 [ADR-0041](docs/adr/0041-token-budget-gate.md)）：

- 三端自写代码单文件不超过 5500 tokens（`se-fish-budget-v1` 口径，`lua tools/cli.lua size` 判定）；新文件超限先拆模块，不靠调大预算过关。
- 存量超限文件记在 `tools/size_baseline.txt`；`--update-baseline` 只许收窄，拆分后重跑把对应条目删掉。
- 上游 `packages/`、引擎导出 `data/`、`_trigger/`、`tests/`、`tmp/` 不计入预算（与 ADR-0038 的扫描范围一致）。
- **Reviewer 判断规则**：禁止通过删除实机探针注释、删除 EmmyLua 注解或压行代码高尔夫凑 5500 tokens 预算；发现即退回并要求拆分模块。

## 跨端通信

**约束**（[S8]）：RemoteEvent 每次传一个可选 payload，多字段合成 table；`OnServerEvent` 的 `player` 由引擎注入，服务端以它确认请求者身份。载荷须可序列化，`CFrame` 等引擎类型先拆成位置、旋转等字段再传。

| 方向 | 发送 | 接收回调 |
| --- | --- | --- |
| client → server | `FireServer(payload?)` | `OnServerEvent(player, payload)` |
| server → 指定 client | `FireClient(player, payload?)` | `OnClientEvent(payload)` |
| server → 全部 client | `FireAllClients(payload?)` | `OnClientEvent(payload)` |

**项目规则**（依据 [S8]）：

- 通过 [REUtil](common/host/re_util.lua) 获取已有事件（仅负责事件定位）；频道常量真源在 [Protocol](common/rules/protocol.lua)，服务端入站冷却、防误连与出站路由统一走 [WorldSignalRouter](server/host/world_signal_router.lua)；改旧的多实参消息时同时迁移收发两端。
- 服务端按五层校验：身份 → 类型 → 频率 → 业务条件 → 结果下发，全部通过后才改权威状态；[RateLimit](common/rules/rate_limit.lua) 管滑动窗，`CheckRECD` 是每通道固定窗口的粗拦截，限频不替代其他校验。数值字段须经 [Number.IsFiniteNumber](common/rules/number.lua) 排除 `NaN` 与 `±math.huge`，再判整数、范围。
- 客户端先监听响应再发请求，收到快照先校验结构再更新显示；要覆盖迟加入或重连时，提供只读、幂等的 ready / snapshot 握手。
- 玩家离开时清理按玩家保存的限频表与临时请求状态。

## 事件与异步生命周期

**约束**（[S6]）：`Signal`、`BindableEvent` 是同端通知，`Signal` 没有 `Wait()`；`Task` 使用协作式协程，`Task:Wait` 在协程中调用，异步接口形态以公开签名为准；`TimerService:CreateTimer` 返回的 Timer 已启动，停止用 `Cancel()`，暂停与续跑用 `Pause()` / `Resume()`，周期回调不保证准点。

**项目规则**（依据 [S6]、[S19]）：

- 事件连接、Timer、异步任务、临时对象和玩家状态都指定拥有者与收尾入口；只实现实际需要的初始化、启动、重置、销毁职责。
- 每局只跑一次的监听（`Start`）可以不存句柄；可重入口（`Init` / 视图挂载或重建节点）里的连接必须由 Spoke scope 托管或存句柄并在关闭/重建时断开。
- 启动中途失败按依赖反向清理已成功的部分，再次启动不残留上一轮的连接、计时器或临时状态；延迟回调执行前重新确认对象与流程有效，可重播流程用代次或等效机制使旧任务失效。
- 关键结果由显式状态与去重控制，不依赖同帧事件的隐含顺序；触碰等可重复事件按业务去重，计数用整数，倒计时按结束时间计算或越界判断结束。

## 验证审查

对本次修改涉及的每条规则，检查实现、关键分支与失败路径；引擎交互、通信和生命周期改动覆盖双端行为、非法请求与重复进入；命名按[命名](#命名)核对。验证方式与交付证据见开发工作流的[测试纪律](docs/agents/workflow.md#测试纪律)和[完成判据](docs/agents/workflow.md#完成判据)，缺少证据的标为未验证；来源与版本取证见[编辑器 CLI 取证](docs/agents/editor-cli.md)。**夹具迁就生产**：生产代码里只为测试存在的分支、历史名兼容或数据一律退回，改夹具；迁移真源时删除绑在旧真源上的断言。零外部依赖的纯计算与配置模块不设接缝，直接调公开入口断言。

[S0]: https://u5-creator.s3.game.163.com/manual/se/lua/00-from-editor-to-se-lua.html
[S1]: https://u5-creator.s3.game.163.com/manual/se/lua/01-project-setup-and-entrypoints.html
[S6]: https://u5-creator.s3.game.163.com/manual/se/lua/06-events-task-timer.html
[S8]: https://u5-creator.s3.game.163.com/manual/se/lua/08-client-server-remote-event.html
[S19]: https://u5-creator.s3.game.163.com/manual/se/lua/19-reusable-systems-managers.html
