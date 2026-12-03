local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MessageView = require("client.views.message_view")
local FerryView = require("client.views.ferry_view")
local LootFeedView = require("client.views.loot_feed_view")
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

  it("LootFeedView 合并 2 秒内同物品、最多显示 3 条、2.5 秒淡出消失且支持丢弃撤销行", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot", Size = { x = 1920, y = 1080 } })
    local undone_calls = {}
    local view = RootView.mount(root, store, {
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        undo_discard = function(entry) undone_calls[#undone_calls + 1] = entry end,
      },
      create_node = make_node_factory(),
      hud = { LootFeedView.spec() },
    })

    -- 同种物品 2 秒内自动合并数量
    writer:ingest_event("LootResult", { ok = true, item_id = "bass", name = "黄金鲈鱼", count = 1 })
    writer:advance_clock(1.0)
    writer:ingest_event("LootResult", { ok = true, item_id = "bass", name = "黄金鲈鱼", count = 2 })
    local row1 = child(root, "LootFeedRow_1")
    local lbl1 = child(root, "LootFeedLabel_1")
    assert.is_true(row1.Visible)
    assert.is_false(row1.TouchEnabled == true)
    assert.is_false(row1.SwallowTouchEnabled == true)
    assert.same("黄金鲈鱼 ×3", lbl1.Text)
    assert.is_false(child(root, "BtnLootFeedUndo_1").Visible)

    -- 最多同时显示 3 条
    writer:ingest_event("ShopResult", { ok = true, action = "Buy", item_id = "worm", name = "蚯蚓", count = 5 })
    writer:ingest_event("BlindboxResult", { ok = true, item_id = "carp", name = "鲤鱼", count = 1 })
    writer:ingest_event("CastState", { phase = "caught", fishId = "catfish", name = "鲶鱼", count = 1 })
    assert.is_true(child(root, "LootFeedRow_1").Visible)
    assert.is_true(child(root, "LootFeedRow_2").Visible)
    assert.is_true(child(root, "LootFeedRow_3").Visible)
    assert.same("鲶鱼 ×1", child(root, "LootFeedLabel_3").Text)

    -- 2.5 秒后自动淡出消失
    writer:advance_clock(2.6)
    assert.is_false(child(root, "LootFeedRow_1").Visible)

    -- 丢弃撤销行：带 5 秒倒计时、可点击撤销、被拾取变灰
    writer:ingest_event("LootResult", {
      ok = true, action = "Drop", drop_id = "drop_1", item_id = "bass", item_name = "黄金鲈鱼", count = 1, undo_sec = 5,
    })
    writer:ingest_event("LootResult", {
      ok = true, action = "Drop", drop_id = "drop_2", item_id = "carp", item_name = "鲤鱼", count = 1, undo_sec = 5,
    })
    local undo1 = child(root, "BtnLootFeedUndo_1")
    local undo2 = child(root, "BtnLootFeedUndo_2")
    assert.is_true(undo1.Visible and undo1.TouchEnabled)
    assert.matches("已丢弃 黄金鲈鱼", child(root, "LootFeedLabel_1").Text, 1, true)
    assert.same("撤销", undo1:FindFirstChild("LabelButtonText", false).Text)

    -- drop_2 标记已被拾取 -> 变灰禁用且显示「已被拾取」
    writer:ingest_event("LootResult", { ok = false, action = "UndoDiscard", drop_id = "drop_2", reason = "already_picked_up" })
    assert.is_false(undo2.TouchEnabled)
    assert.same("已被拾取", undo2:FindFirstChild("LabelButtonText", false).Text)

    -- 点击 drop_1 撤销 -> 触发 ctx.services.undo_discard 并进入等待回执状态，待服务端回执后移除
    assert.is_true(Eui.click(undo1))
    assert.same(1, #undone_calls)
    assert.same("drop_1", undone_calls[1].drop_id)
    assert.is_false(undo1.TouchEnabled)
    assert.same("撤销中", undo1:FindFirstChild("LabelButtonText", false).Text)
    writer:ingest_event("LootResult", { ok = true, action = "UndoDiscard", drop_id = "drop_1" })
    assert.matches("已丢弃 鲤鱼", child(root, "LootFeedLabel_1").Text, 1, true)
    assert.is_false(child(root, "LootFeedRow_2").Visible)

    -- 5 秒后剩余丢弃行自动消失
    writer:advance_clock(5.1)
    assert.is_false(child(root, "LootFeedRow_1").Visible)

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
          Controls.modal_shell(scope, ctx, {
            name = "PanelLocked", title = "关键确认", backdrop_dismiss = false,
            on_close = function() writer:close_modal("locked") end,
          })
        end,
      },
    })

    writer:open_modal("normal")
    local close_btn = child(root, "btn_close")
    local title_lbl = child(root, "LabelNormalTitle")
    local backdrop = child(root, "PanelNormal_backdrop")
    assert.is_not_nil(close_btn)
    assert.is_true(close_btn.Size.x >= 64 and close_btn.Size.y >= 64)
    assert.same(0, close_btn.Size.x % 4)
    assert.same(0, close_btn.Size.y % 4)
    local r_close = Layout.rect(close_btn.Position.x, close_btn.Position.y, close_btn.Size.x, close_btn.Size.y)
    local r_title = Layout.rect(title_lbl.Position.x, title_lbl.Position.y, title_lbl.Size.x, title_lbl.Size.y)
    assert.is_false(Layout.overlaps(r_close, r_title))
    -- 默认点击背景遮罩可关闭
    assert.is_true(Eui.click(backdrop))
    assert.is_nil(store.active_modal:now())

    -- 显式 backdrop_dismiss = false 禁止背景关闭
    writer:open_modal("locked")
    local locked_backdrop = child(root, "PanelLocked_backdrop")
    Eui.click(locked_backdrop)
    assert.same("locked", store.active_modal:now())
    assert.is_true(Eui.click(child(root, "btn_close")))
    assert.is_nil(store.active_modal:now())

    view:dispose()
  end)
end)
