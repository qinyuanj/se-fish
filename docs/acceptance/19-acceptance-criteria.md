# 19. 验收口径

> 本文件是《渔力全开》规格第 19 节的条款清单。格式与必填项见 [TEMPLATE.md](TEMPLATE.md)，小节索引见 [README.md](README.md)。

| ID | 条款 |
| --- | --- |
| 19-01 | 鱼种表恰好 98 条鱼种记录（A） |
| 19-02 | 物品表恰好 172 条物品记录（A） |
| 19-03 | 商店表恰好 50 行有效商店行（A） |
| 19-04 | 抽奖机恰好 7 个抽奖图案（A） |
| 19-05 | 盲盒恰好 42 条条目（A） |
| 19-06 | 航线恰好六组，每组都同时含去程与返程（A） |
| 19-07 | 失败恢复不消耗付费货币或付费道具（A） |
| 19-08 | 收集类与低概率能力可用可重跑探针在专项中触发（B） |
| 19-09 | 专项探针取得的证据不替代正常通关证据，两者分开记录（A） |
| 19-10 | 每个系统交付都附带对应的存档验证（A） |
| 19-11 | 每个系统交付都附带对应的失败恢复验证（A） |
| 19-12 | 多人行为由本地连接夹具证明加入、离开与共享世界状态的完整代码路径；真实多人结论作为生产开关单列，不用夹具结论替代（B） |
| 19-13 | 发布构建未显式开放占位通道时，占位支付、金币页、广告、分享与广告复活入口一律拒绝且不发放权益；显式开放后占位流程恢复可用（A） |
| 19-14 | 对外开放前汇总发布检查项，检查项全部通过才允许发布；占位参数下门禁与快速车道全绿只证明代码路径完整，不作为发布依据（B） |

## C 级（试玩取证）

| ID | 条款 |
| --- | --- |
| 19-15 | 正常新档在关闭调试发放、不使用 GM 跳关的前提下完成七区精英与首领链（C） |
| 19-16 | 通关路径覆盖七区全部去程与按人返程（C） |
| 19-17 | 通关路径使用正常金币与武器成长，不依赖稀有掉落或特殊配置（C） |
| 19-18 | 通关路径包含至少一次退出重进，且重进后进度连续（C） |
| 19-19 | 通关路径不依赖稀有大奖掉落即可完成（C） |
| 19-20 | 通关结束时最终成就达成（C） |

## How to get to it (user POV)

1. 在关闭一切调试发放、不使用任何 GM 跳关或刷钱指令的前提下，以全新 QA 存档槽进入 Z1 鱼塘出生点，跑完开场对话与新手引导起步。
2. 完全依靠正常钓鱼、向钓鱼佬喂食赚取金币、在钓场商店购买各阶鱼竿/普通武器/常规升级（不依赖抽奖机稀有武器大奖，也不依赖金豆付费物品或盲盒），按 Z1 鱼塘 → Z2 虾池 → Z3 蟹湖 → Z4 树林岛 → Z5 沙滩岛 → Z6 礁石岛 → Z7 火山岛的顺序逐区钓起并击败当地精英换首领饵、击败当地首领换下一钓鱼区船票。
3. 旅途中实走全部六组相邻航线的船票去程与按人付金币返程，并在推进中途至少执行一次主动退出再重进同一存档槽，确认钓鱼区落点、库存、金币与任务成就进度无缝衔接。
4. 在 Z7 火山岛用首领饵钓起并击败哥斯拉，拾取未烤制的「哥斯拉头」喂给火山岛钓鱼佬，现场触发最终通关成就达成提示。

## Driving it with tools/cli.lua

先在仓库检出跑发布构建占位闸门、六大源表基数核对、多连接夹具与全量测试车道：

```bash
# 1. 跑发布构建占位通道拦截守卫（19-13，生产开关台账第 8、9 项硬性门禁）
lua tools/cli.lua test spec -- --filter='19%-13'

# 2. 跑本节多连接路径、平台边界与六组配置表基数核对 spec 用例（98 鱼 / 172 物品 / 50 商品 / 7 图案 / 42 盲盒）
lua tools/cli.lua test spec -- tests/native/spec/19_multiplayer_local_link_test.lua tests/native/spec/17_platform_boundary_placeholder_test.lua tests/native/spec/11_ad_revive_placeholder_test.lua tests/native/spec/05_zone_fish_data_test.lua tests/native/spec/16_item_base_data_test.lua tests/native/spec/07_shop_purchase_limit_test.lua tests/native/spec/14_lottery_rules_test.lua tests/native/spec/15_blindbox_placeholder_settlement_test.lua

# 3. 跑本地多连接运行时探针，再执行验收矩阵门禁与收尾全量车道
lua tests/probes/local_link_runtime.lua
lua tools/cli.lua acceptance --check
lua tools/cli.lua test full --jobs 8
```

编辑器新档全程通关试玩取证（验证 `19-15`～`19-20`）：

```bash
# 1. 开启全新 QA 存档槽并部署三端代码（全程保持同一槽位以验证 19-18 退出重进）
lua tools/cli.lua qa-slot new
lua tools/cli.lua deploy
lua tools/cli.lua editor open
editor-cli play start --wait-ready

# 2. 在各钓鱼区首领击杀、六组航线往返、中途退出重进及最终哥斯拉头交付节点分别连拍两帧留证
lua tools/cli.lua screenshot --info
lua tools/cli.lua screenshot --out tmp/19-full-clear-a.png
lua tools/cli.lua screenshot --out tmp/19-full-clear-b.png
editor-cli play stop

# 3. 将观察结论与截图清单写入 evidence/<日期>-<会话号>/session.md 并标 ✅ 后，校验并抬升棘轮基线
lua tools/cli.lua acceptance --check
lua tools/cli.lua acceptance --update-baseline
```

## Gotchas

- **专项探针证据与正常通关证据严格分账**（`19-08`、`19-09`）：低概率抽取或首领单招允许用 `tests/probes/*.lua` 专项触发验证，但 `19-15`～`19-20` 必须在零调试发放、零 GM 跳关、不靠稀有武器大奖的正常新档旅程中完成，严禁拿探针跳关日志冒充通关签收。
- 六项源表硬基数不可增减（`19-01`～`19-06`）：鱼种表 `98` 条、物品表 `172` 条、有效商店行 `50` 行、抽奖机图案 `7` 个、盲盒奖池 `42` 条、双向航线 `6` 组（每组兼具去程与返程）。
- **发布构建占位通道红线**（`19-13`）：发布构建在未显式设置 `GameCfg.Platform.Placeholder.AllowInPublish = true` 时，占位支付、金币页、广告、分享与广告复活入口必须一律拒绝且不发放任何权益；对外提审前 `lua tools/cli.lua test spec -- --filter='19%-13'` 必须全绿。
- 失败恢复（濒死虚弱复活、越界回拉、断线恢复等）不得强制消耗金豆或付费物品（`19-07`）。
- 仓库门禁与 `test full` 全绿只证明代码路径完整，**不等于具备对外发布条件**（`19-12`、`19-14`）：对外开放前必须逐项核销并签署[生产开关台账](production-switches.md)中的全部 13 项真实平台、容量、联机与正式资产检查项。
