# SE 界面设计规范

通用 EUI API、坐标系、预设 ID、蛋仔默认金蓝配色、弹窗按钮选型与节点 `Name` 规范以 `.dsh/skills/eggy-se-ui-dev/`（运行时规范见其 `references/game/`）为准。本文件只规定本仓独有的设计收紧、架构覆盖与验收判据。

## 版式与层级

- 建立三层表面体系，严格按语义选择载体，彻底禁止把圆角矩形或重框套给纯文字与矮列表行：
  1. **L1 轻浮 HUD 层**：提示条、区域状态徽章、金币条与弹药条走 `Primitives.strip`（`15009` 横向羽化渐变条，零硬圆角框）；任务展开底板、装备候选底板、右上菜单抽屉与组队邀请卡走 `Primitives.hud_panel`（`11017` 深海半透明平铺玻璃板，零拉伸畸变）。
  2. **L2 交互控件层**：主/次立体胶囊按钮只允许使用经实证存在的官方贴图（`10047~10054`、`10066/10067`、`10100`、`10099/10102/10103`），按钮高度 `>= 44px` 且必须经 `Primitives.safe_stretch` 按实际宽高 `0.40` 上限自动钳制九宫格；页签（`tab` / `tab_active`）、列表卡片（`card` / `selected` / `surface`）与小型危险键（`danger`）统一用 `11017` 平铺色块，避免在 36–44px 矮控件上发生九宫格穿模；`11089` 实木格仅用于 1:1 正方形物品/装备/背包格位，禁止横拉成文字按钮。
  3. **L3 模态弹窗层**：仅顶层弹窗壳使用 `31006 / 31007` 暖白官方框（通过 `Controls.modal_shell` 统一创建）；弹窗内部分区底板（`EconomyModal.surface`）与列表行卡片统一用 `11017` 暖白/浅米平铺色块，消除嵌套重框。
- 所有尺寸、字号与间距取 `4` 的整数倍（将技能中的最小内边距 `30` 收紧为 `32`），留白宁可留空也不塞满。
- 自定义 HUD 避让 `client/rules/main_hud_layout.lua` 中 `ENGINE_RESERVED` 标定的引擎预置控件区，并保持屏幕中央主视野无遮挡。

## 文字与容器呼吸感

- 所有带背景按钮的文案严禁写 `ButtonText`（固定留空 `""`），必须由 `Controls.button` 自动创建子 `EUITextLabel`（或 HUD 同级高 `LocalZOrder` 标签）承载，并通过 `Layout.inset` 强制内缩呼吸留白：立体胶囊/平铺按钮左右留白至少 `16px`、上下至少 `8px`（且视觉居中上移 `2px` 避开立体底边），物品格内文案四边留白至少 `6–8px`。
- 子标签字号自动夹紧不超过容器可用净高，确保任意分辨率与长文案下文字不顶圆角弧线、不被立体底边吞没。
- 资产 ID 白名单与实证红线：新增任何 `official://image/{ID}` 必须先在 `.agents/skills/eggy-se-ui-dev/references/game/presets/eui_img_presets/` 实证存在并在 `client/ui/tokens.lua` 的 `Tokens.ASSET_META` 登记原始宽高；禁止臆造 ID，禁止回流 `11081 / 11082 / 11140 / 31008 / 15922 / 15925 / 15930 / 15931`。九宫格 `StretchArea` 必须按引擎分量顺序 `Vector4.New(top, bottom, left, right)` 构造，且满足 `top + bottom < h`、`left + right < w`。
- 字体只选内置圆体：标题用 `Enums.TextFontType.YUANTI_BOLD`，正文与次级信息用 `Enums.TextFontType.YUANTI_REGULAR`。
- `EUITextLabel` 保持无阴影、无多余描边；仅当文字直接叠在复杂 3D 场景、深色 HUD 底板或高饱和立体胶囊按钮（如 `gold` / `blue`）时，才开启对应语义色轻描边保证可读性；浅暖白弹窗正文与扁平卡片行使用深炭色正文免描边。

## 交互与宿主收口

- 次要操作按钮按游戏态上下文显隐：平时隐藏，仅在玩家进入交互范围、选中目标或切换到对应状态时显示。
- 次级展开项（如装备候选行、下拉选项）用点击切换，支持点击空白处或关闭按钮收起。
- 视图挂载、显隐与清理统一走 `client/views/root.lua`（`Phase` 控显隐、`store.active_modal` 保证单弹窗互斥、`ctx.create_node` 与 `ctx.connect` 作用域对称释放），覆盖技能文档默认的独立 `Init()` 模块写法。
- 纯展示文本与装饰图片显式设置 `TouchEnabled = false` 与 `SwallowTouchEnabled = false`，避免抢占摇杆与按钮触控。
- 面板开关与位置过渡时长控制在 `0.15` 到 `0.25` 秒，并设置 `override = true` 防止连点冲突。

## 实机验收

- 每次改动界面后，用 `lua tools/cli.lua screenshot` 取试玩实机截图（口径见 `docs/agents/editor-cli.md`），逐项核验：对齐、换行与无裁切、4 倍数留白、可读对比度、零遮挡（不盖中央主视野与 `ENGINE_RESERVED`）。全部通过才算完成，不以 HTML 预览、Lua 计算值或 `SetProperty` 返回值替代。
