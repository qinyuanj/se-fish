local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local MessageView = require("client.views.message")
local FerryView = require("client.views.ferry")
local LootFeedView = require("client.views.loot_feed")
local EconomyModal = require("client.views.economy_modal")
local Controls = require("client.ui.controls")
local Layout = require("client.ui.layout")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function make_node_factory()
  return function(kind, props)
    props = props or {}
    local node = Eui.node({
      Kind = kind, Name = props.Name, Parent = props.Parent,
      Visible = props.Visible, Text = props.Text, ButtonText = props.ButtonText,
      Position = props.Position, Size = props.Size, Opacity = props.Opacity,
      LocalZOrder = props.LocalZOrder,
      TouchEnabled = props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
      SwallowTouchEnabled = props.SwallowTouchEnabled,
    })
    for k, v in pairs(props) do
      if k ~= "Parent" and k ~= "Name" and k ~= "Visible" and k ~= "Position" and k ~= "Size"
          and k ~= "Opacity" and k ~= "LocalZOrder" and k ~= "TouchEnabled" and k ~= "SwallowTouchEnabled" then
        node[k] = v
      end
    end
    return node
  end
end

describe("P1 反馈系统：消息队列、渡船挪位、获得提示流与模态规则", function()
  local oldVector, oldColor, oldVector4

  before_each(function()
    oldVector, oldColor, oldVector4 = rawget(_G, "Vector2"), rawget(_G, "Color"), rawget(_G, "Vector4")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r } end }
  end)

  after_each(function()
    _G.Vector2, _G.Color, _G.Vector4 = oldVector, oldColor, oldVector4
  end)

  it("MessageToast 队列连续播放、3 秒自动消失，并与 FerryCountdown 零重叠", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local root = Eui.node({ Name = "UIRoot", Size = { x = 1920, y = 1080 } })
    local view = RootView.mount(root, store, {
      services = { get_device_resolution = function() return { x = 1920, y = 1080 } end },
      create_node = make_node_factory(),
      hud = { MessageView.spec(), FerryView.spec() },
    })

    writer:show_notice("第一条消息")
    writer:show_notice("第二条消息")
    writer:ingest_event("FerryState", { phase = "countdown", route_id = "fishPond>shrimpPond", seconds = 5 })

    local toast = child(root, "MessageToast")
    local msg_lbl = child(root, "LabelMessage")
    local ferry_bg = child(root, "FerryCountdownBg")
    assert.is_true(toast.Visible)
    assert.same("第一条消息", msg_lbl.Text)
    assert.is_not_nil(ferry_bg)
    local r_toast = Layout.rect(toast.Position.x, toast.Position.y, toast.Size.x, toast.Size.y)
    local r_ferry = Layout.rect(ferry_bg.Position.x, ferry_bg.Position.y, ferry_bg.Size.x, ferry_bg.Size.y)
    assert.is_false(Layout.overlaps(r_toast, r_ferry))

    writer:advance_clock(2.5)
    assert.is_true(toast.Visible)
    assert.same("第一条消息", msg_lbl.Text)

    writer:advance_clock(0.5)
    assert.is_true(toast.Visible)
    assert.same("第二条消息", msg_lbl.Text)

    writer:advance_clock(3.0)
    assert.is_false(toast.Visible)
    assert.same("", msg_lbl.Text)

    view:dispose()
  end)

  it("LootFeedView 对齐真实服务端协议：合并、真实图标、盲盒 draws、钓鱼 landed、批量拾取与丢弃撤销全路径", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot", Size = { x = 1920, y = 1080 } })
    local undone_calls = {}
    local notices = {}
    local view = RootView.mount(root, store, {
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        undo_discard = function(entry) undone_calls[#undone_calls + 1] = entry end,
        notify = function(msg) notices[#notices + 1] = msg end,
      },
      create_node = make_node_factory(),
      hud = { LootFeedView.spec() },
    })

    -- 常态位于 HUD 层；打开统一菜单等模态时自动抬升高于遮罩与面板，确保菜单内丢弃后撤销条可点
    assert.equals(Tokens.Z.HUD_CONTENT, child(root, "LootFeedContainer").LocalZOrder)
    writer:open_modal("menu", { tab = "backpack" })
    assert.is_true(child(root, "LootFeedContainer").LocalZOrder > Tokens.Z.MODAL_PANEL)
    writer:close_modal("menu")
    assert.equals(Tokens.Z.HUD_CONTENT, child(root, "LootFeedContainer").LocalZOrder)

    -- 1. 真实 LootResult 单次拾取 + 2 秒内同种物品自动合并 + 使用物品真实 def.Icon
    writer:ingest_event("LootResult", { ok = true, action = "Pickup", id = "10", itemId = "bass", count = 1 })
    writer:advance_clock(1.0)
    writer:ingest_event("LootResult", { ok = true, action = "PickupAll", items = { { itemId = "bass", count = 2 } } })
    local row1 = child(root, "LootFeedRow_1")
    local lbl1 = child(root, "LootFeedLabel_1")
    local icon1 = child(root, "LootFeedIcon_1")
    assert.is_true(row1.Visible)
    assert.is_false(row1.TouchEnabled == true)
    assert.is_false(row1.SwallowTouchEnabled == true)
    assert.same("鲈鱼 ×3", lbl1.Text)
    assert.equals(GameCfg.Items.Definitions.bass.Icon, icon1.Image)
    assert.is_false(child(root, "BtnLootFeedUndo_1").Visible)

    -- 2. 真实 ShopResult、BlindboxResult(draws/itemKey，忽略 landed=true 与 State 回包) 与 CastState(phase="landed")
    writer:ingest_event("ShopResult", { ok = true, itemId = "worm", name = "蚯蚓", count = 5 })
    writer:ingest_event("BlindboxResult", { ok = true, action = "State", pity = 2 })
    writer:ingest_event("BlindboxResult", {
      ok = true, action = "Draw", count = 2,
      draws = {
        { itemKey = "carp", itemName = "鲤鱼", landed = false },
        { itemKey = "tilapia", itemName = "罗非鱼", landed = true },
      },
    })
    writer:ingest_event("CastState", { phase = "landed", castId = 7, fishId = "catfish", mult = 1.1 })
    -- 重复推送同一 castId 的 landed 状态不得重复计数
    writer:ingest_event("CastState", { phase = "landed", castId = 7, fishId = "catfish", mult = 1.1 })
    assert.is_true(child(root, "LootFeedRow_1").Visible)
    assert.is_true(child(root, "LootFeedRow_2").Visible)
    assert.is_true(child(root, "LootFeedRow_3").Visible)
    assert.same("鲶鱼 ×1", child(root, "LootFeedLabel_3").Text)

    -- 2.5 秒后自动淡出消失
    writer:advance_clock(2.6)
    assert.is_false(child(root, "LootFeedRow_1").Visible)

    -- 3. 丢弃撤销行：LootState{list=...} 先于 LootResult(Drop) 到达，后从地面消失时立即变灰「已被拾取」
    writer:ingest_event("LootState", { list = { { id = "drop_1", itemId = "bass" }, { id = "drop_2", itemId = "carp" } } })
    writer:ingest_event("LootResult", {
      ok = true, action = "Drop", drop_id = "drop_1", item_id = "bass", item_name = "鲈鱼", count = 1, undo_sec = 5,
    })
    writer:ingest_event("LootResult", {
      ok = true, action = "Drop", drop_id = "drop_2", item_id = "carp", item_name = "鲤鱼", count = 1, undo_sec = 5,
    })
    local undo1 = child(root, "BtnLootFeedUndo_1")
    local undo2 = child(root, "BtnLootFeedUndo_2")
    assert.is_true(undo1.Visible and undo1.TouchEnabled)
    assert.matches("已丢弃 鲈鱼", child(root, "LootFeedLabel_1").Text, 1, true)
    assert.same("撤销", undo1:FindFirstChild("LabelButtonText", false).Text)

    -- drop_2 从地面列表 LootState.list 消失 -> 自动标记「已被拾取」变灰禁用
    writer:ingest_event("LootState", { list = { { id = "drop_1", itemId = "bass" } } })
    assert.is_false(undo2.TouchEnabled)
    assert.same("已被拾取", undo2:FindFirstChild("LabelButtonText", false).Text)

    -- 4. 点击 drop_1 撤销后收到服务端 ItemBarResult 失败回执（如冷却拦截）-> 按钮立即复位为可点「撤销」
    assert.is_true(Eui.click(undo1))
    assert.same(1, #undone_calls)
    assert.is_false(undo1.TouchEnabled)
    assert.same("撤销中", undo1:FindFirstChild("LabelButtonText", false).Text)
    writer:ingest_event("ItemBarResult", { ok = false, action = "UndoDiscard", drop_id = "drop_1", reason = "cooldown" })
    assert.is_true(undo1.TouchEnabled)
    assert.same("撤销", undo1:FindFirstChild("LabelButtonText", false).Text)
    assert.equals("操作太快，请稍后再试", notices[#notices])

    -- 5. 再次点击撤销并成功回执 + 紧随其后的 ItemBarState 快照增加该物品 -> 绝不误弹「获得」提示
    writer:ingest_event("ItemBarState", { slotCount = 4, slots = {}, backpackCount = 5, backpack = {} })
    assert.is_true(Eui.click(undo1))
    assert.same(2, #undone_calls)
    writer:ingest_event("ItemBarResult", { ok = true, action = "UndoDiscard", drop_id = "drop_1", item_id = "bass", count = 1 })
    writer:ingest_event("ItemBarState", {
      slotCount = 4, slots = { [1] = { itemId = "bass", count = 1 } }, backpackCount = 5, backpack = {},
    })
    assert.matches("已丢弃 鲤鱼", child(root, "LootFeedLabel_1").Text, 1, true)
    assert.is_false(child(root, "LootFeedRow_2").Visible)

    -- 5 秒后剩余丢弃行自动消失
    writer:advance_clock(5.1)
    assert.is_false(child(root, "LootFeedRow_1").Visible)

    view:dispose()
  end)

  it("LootFeedView 矮屏 1920x886 容下 3 行、累加去重不重复计数且快照增量读 bait 不翻倍首领饵", function()
    local store, writer = ClientStore.new({ initial_now = 200 })
    local root = Eui.node({ Name = "UIRoot", Size = { x = 1920, y = 886 } })
    local view = RootView.mount(root, store, {
      services = { get_device_resolution = function() return { x = 1920, y = 886 } end },
      create_node = make_node_factory(),
      hud = { LootFeedView.spec() },
    })

    -- 建立基线快照
    writer:ingest_event("ItemBarState", {
      slotCount = 4, slots = {}, backpackCount = 5, backpack = {}, bait = { worm = 1 },
    })

    -- 连续两次离散同物品事件（累计 +2），紧接快照总增量 +2 -> 合并为 ×2，不得因覆盖去重重复计成 ×4
    writer:ingest_event("LootResult", { ok = true, action = "Pickup", id = "p1", itemId = "item167", count = 1 })
    writer:ingest_event("LootResult", { ok = true, action = "Pickup", id = "p2", itemId = "item167", count = 1 })
    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = "item167", count = 2 } },
      backpackCount = 5, backpack = {},
      bait = { worm = 4 },
    })
    -- 快照 bait 增量 +3（读 snapshot.bait 而非 snapshot.baits），加上新增首领饵（同时出现在 slots 与 bait）只计 +1 不翻倍
    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      slots = { [1] = { itemId = "item167", count = 2 }, [2] = { itemId = "item121", count = 1 } },
      backpackCount = 5, backpack = {},
      bait = { worm = 4, item121 = 1 },
    })

    assert.is_not_nil(child(root, "LootFeedRow_3"), "1920x886 矮屏必须容下至少 3 行提示流")
    assert.is_true(child(root, "LootFeedRow_1").Visible)
    assert.is_true(child(root, "LootFeedRow_2").Visible)
    assert.is_true(child(root, "LootFeedRow_3").Visible)
    assert.same(GameCfg.Items.Definitions.item167.Name .. " ×2", child(root, "LootFeedLabel_1").Text)
    assert.same("蚯蚓 ×3", child(root, "LootFeedLabel_2").Text)
    assert.same(GameCfg.Items.Definitions.item121.Name .. " ×1", child(root, "LootFeedLabel_3").Text)

    view:dispose()
  end)

  it("模态默认允许点击背景遮罩关闭、显式 false 禁止、右上关闭热区 >= 64x64 且不遮标题", function()
    local store, writer = ClientStore.new()
    local root = Eui.node({ Name = "UIRoot", Size = { x = 1920, y = 1080 } })
    local view = RootView.mount(root, store, {
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        close_modal = function(id) writer:close_modal(id) end,
      },
      create_node = make_node_factory(),
      modals = {
        normal = function(scope, ctx)
          EconomyModal.shell(scope, ctx, { name = "PanelNormal", title = "商店", modal_id = "normal" })
        end,
        locked = function(scope, ctx)
          local shell = Controls.modal_shell(scope, ctx, {
            name = "PanelLocked", title = "关键确认", backdrop_dismiss = false, show_divider = false,
            on_close = function() writer:close_modal("locked") end,
          })
          assert.is_nil(shell.divider)
        end,
      },
    })

    writer:open_modal("normal")
    local close_btn = child(root, "btn_close")
    local title_lbl = child(root, "LabelNormalTitle")
    local backdrop = child(root, "PanelNormal_backdrop")
    assert.is_not_nil(close_btn)
    assert.is_not_nil(child(root, "PanelNormal_divider"))
    assert.is_true(close_btn.Size.x >= 64 and close_btn.Size.y >= 64)
    assert.same(0, close_btn.Size.x % 4)
    assert.same(0, close_btn.Size.y % 4)
    local r_close = Layout.rect(close_btn.Position.x, close_btn.Position.y, close_btn.Size.x, close_btn.Size.y)
    local r_title = Layout.rect(title_lbl.Position.x, title_lbl.Position.y, title_lbl.Size.x, title_lbl.Size.y)
    assert.is_false(Layout.overlaps(r_close, r_title))
    -- 默认点击背景遮罩可关闭
    assert.is_true(Eui.click(backdrop))
    assert.is_nil(store.active_modal:now())

    -- 显式 backdrop_dismiss = false 禁止背景关闭，show_divider = false 不创建分割线
    writer:open_modal("locked")
    local locked_backdrop = child(root, "PanelLocked_backdrop")
    assert.is_nil(child(root, "PanelLocked_divider"))
    Eui.click(locked_backdrop)
    assert.same("locked", store.active_modal:now())
    assert.is_true(Eui.click(child(root, "btn_close")))
    assert.is_nil(store.active_modal:now())

    view:dispose()
  end)
end)
