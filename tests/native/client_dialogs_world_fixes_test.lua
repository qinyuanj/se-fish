-- 对话框、商店、渔夫消耗品出售、世界气泡、离开范围与红点、烧烤/卷线与 hint_secondary 行为回归测试。

local GameCfg = require("common.game_cfg")
local ZoneMarkers = require("common.zone_markers")
local MainHudLayout = require("client.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local ShopView = require("client.views.shop_view")
local ShopPanelNodes = require("client.views.shop_panel_nodes")
local FishermanView = require("client.views.fisherman_view")
local StoryView = require("client.views.story_view")
local HudMenuView = require("client.views.hud_menu_view")
local FerryView = require("client.views.ferry_view")
local SurvivalOverlayView = require("client.views.survival_overlay_view")
local LotteryInteraction = require("client.views.lottery_interaction")
local GrillView = require("client.views.grill_view")
local ReelOverlayView = require("client.views.reel_overlay_view")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function make_create_node()
  return function(kind, props)
    local node = Eui.node({
      Kind = kind,
      Name = props and props.Name,
      Parent = props and props.Parent,
      Visible = props and props.Visible ~= false,
      Text = props and (props.Text or props.ButtonText) or "",
      Position = props and props.Position,
      Size = props and props.Size,
      TouchEnabled = props and props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
      SwallowTouchEnabled = props and props.SwallowTouchEnabled or false,
    })
    for k, v in pairs(props or {}) do
      if k ~= "Parent" and k ~= "Name" then node[k] = v end
    end
    return node
  end
end

local function rect_of(node)
  return Layout.rect(node.Position.x, node.Position.y, node.Size.x, node.Size.y)
end

describe("商店/对话框/世界气泡/烧烤/卷线/红点与防重叠行为回归", function()
  local old_v2, old_v3, old_v4, old_color, saved_ready, saved_positions

  before_each(function()
    old_v2, old_v3, old_v4, old_color = rawget(_G, "Vector2"), rawget(_G, "Vector3"), rawget(_G, "Vector4"), rawget(_G, "Color")
    saved_ready, saved_positions = ZoneMarkers.ready, ZoneMarkers.anchor_positions
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    ZoneMarkers.ready = true
    ZoneMarkers.anchor_positions = {}
    InteractPromptArbiter.reset_dynamic()
    ReelOverlayView.reset_state()
  end)

  after_each(function()
    InteractPromptArbiter.reset_dynamic()
    ReelOverlayView.reset_state()
    ZoneMarkers.ready, ZoneMarkers.anchor_positions = saved_ready, saved_positions
    _G.Vector2, _G.Vector3, _G.Vector4, _G.Color = old_v2, old_v3, old_v4, old_color
  end)

  it("高危#9/#11 & 盲区#4：世界气泡打开店主对话框，is_exclusive 抢占不误关，真正离开范围自动关 shop_keeper 与 shop", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local stand = GameCfg.Shop.Stands[1]
    local shop_pos = { x = 0, y = 0, z = 0 }
    ZoneMarkers.anchor_positions[stand.AnchorName] = shop_pos
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
      },
      modals = {
        shop = ShopView.modal_spec(),
        shop_keeper = ShopView.keeper_dialogue_spec(),
      },
      docks = {
        shop = ShopView.bubble_spec({
          anchors = { { stand = stand, name = stand.AnchorName, position = shop_pos } },
        }),
      },
    })

    writer:update_spatial(shop_pos, {})
    local bubble = child(root, "BtnShopEnter_" .. stand.AnchorName)
    assert.is_not_nil(bubble)
    assert.is_true(Eui.click(bubble))
    assert.equals("shop_keeper", store.active_modal:now())
    assert.is_not_nil(child(root, "PanelShopKeeper"))

    -- 同位置出现更高优先级抢救气泡抢占 is_exclusive：气泡被卸载，但 shop_keeper 不应被误关
    InteractPromptArbiter.set_source("rescue", {
      { id = "p2", kind = "rescue", position = shop_pos, radius = 3 },
    })
    assert.is_nil(child(root, "BtnShopEnter_" .. stand.AnchorName))
    assert.equals("shop_keeper", store.active_modal:now())

    -- 玩家在气泡已卸载的情况下真正走远离开商店范围：shop_keeper 必须自动关闭
    writer:update_spatial({ x = 50, y = 0, z = 0 }, {})
    assert.is_nil(store.active_modal:now())

    -- 撤掉抢救气泡并走回范围内：世界气泡 -> shop_keeper -> 看看商品 -> shop
    InteractPromptArbiter.clear_source("rescue")
    writer:update_spatial(shop_pos, {})
    assert.is_true(Eui.click(child(root, "BtnShopEnter_" .. stand.AnchorName)))
    assert.is_true(Eui.click(child(root, "BtnDialogueSkip")))
    assert.is_true(Eui.click(child(root, "BtnShopKeeperBrowse")))
    assert.equals("shop", store.active_modal:now())

    -- 打开 shop 后被抢占不误关，真正离开范围关闭
    InteractPromptArbiter.set_source("rescue", {
      { id = "p2", kind = "rescue", position = shop_pos, radius = 3 },
    })
    assert.equals("shop", store.active_modal:now())
    writer:update_spatial({ x = 50, y = 0, z = 0 }, {})
    assert.is_nil(store.active_modal:now())
    view:dispose()
  end)

  it("高危#4/#8：商店批量购买单条带 count、累计限购正确、置灰字色切换且超过 24 项列表自适应不越界", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local sent, notices, seq = {}, {}, 0
    local stand = GameCfg.Shop.Stands[2]
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        next_seq = function() seq = seq + 1; return seq end,
        send_shop = function(payload) sent[#sent + 1] = payload end,
        notify = function(text) notices[#notices + 1] = text end,
      },
      hud = { ShopView.presentation_spec() },
      modals = { shop = ShopView.modal_spec() },
    })

    writer:set_coin(0)
    writer:open_modal("shop", { stand = stand })
    local buy_label = child(root, "LabelShopBuyDetail")
    assert.is_not_nil(buy_label)
    -- 初始置灰：字色应为置灰弱白
    assert.same(Tokens.color(Tokens.COLOR.TEXT_SOFT_WHITE), buy_label.TextColor)

    -- 金币足够并选中可买商品：字色切回纯白
    writer:set_coin(500)
    assert.is_true(Eui.click(child(root, "ShopRow2")))
    assert.same(Tokens.color(Tokens.COLOR.WHITE), buy_label.TextColor)

    -- 步进到 3 件并点击购买：仅发一条带 count = 3
    assert.is_true(Eui.click(child(root, "BtnShopQtyPlus")))
    assert.is_true(Eui.click(child(root, "BtnShopQtyPlus")))
    assert.is_true(Eui.click(child(root, "BtnShopBuyDetail")))
    assert.equals(1, #sent)
    assert.equals("Buy", sent[1].action)
    assert.equals(3, sent[1].count)

    -- 收到 count=3 的 ShopResult：累计购买次数按 count 累加且通知显示 ×3
    writer:ingest_event("ShopResult", {
      ok = true, action = "Buy", number = sent[1].number, name = "香肠", price = 6, count = 3, coinAfter = 494,
    })
    assert.equals(3, store.shop:now().purchases[sent[1].number])
    assert.matches("×3", notices[#notices], 1, true)

    -- 超过 24 项（如 30 项）时内容区高度超过固定 504 且第 30 项坐标 >= 0 不越界
    local h30 = ShopPanelNodes.compute_list_height(30)
    assert.is_true(h30 > 504)
    local last_cell = Layout.grid_cell(h30, 0, 0, 2, 30, 324, 36, 12, 4)
    assert.is_true(last_cell.y - last_cell.h / 2 >= 0)
    assert.is_true(last_cell.y + last_cell.h / 2 <= h30)
    view:dispose()
  end)

  it("高危#10/#11：渔夫对话框提供消耗品详情与出售 1 件/出售全部按钮，离开范围自动关闭 confirm 且不被抢占误关", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local npc = GameCfg.Interact.Fishermen[1]
    local anchor_name = npc.AnchorNames[1]
    local npc_pos = { x = 10, y = 0, z = 10 }
    ZoneMarkers.anchor_positions[anchor_name] = npc_pos
    local sent, seq = {}, 0
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        next_seq = function() seq = seq + 1; return seq end,
        send_interact = function(payload) sent[#sent + 1] = payload end,
      },
      modals = {
        fisherman = FishermanView.modal_spec(),
        confirm = FishermanView.confirm_modal_spec(),
      },
      docks = {
        fisherman = FishermanView.bubble_spec({
          anchors = { { npc = npc, name = anchor_name, index = 1, position = npc_pos } },
        }),
      },
    })

    -- 手持 5 瓶加速药水（消耗品）+ 背包有 1 条普通鱼
    writer:ingest_event("ItemBarState", {
      slotCount = 4, backpackCount = 8, selectedSlot = 1,
      slots = { { itemId = "item167", count = 5 } },
      backpack = { { itemId = "bass", count = 1, mult = 1 } },
    })
    writer:update_spatial(npc_pos, {})
    assert.is_true(Eui.click(child(root, "BtnFishermanTalk1_" .. anchor_name)))
    assert.is_true(Eui.click(child(root, "BtnDialogueSkip")))

    local detail = child(root, "LabelFishermanHeldDetail")
    assert.is_not_nil(detail)
    assert.matches("加速药水 ×5", detail.Text, 1, true)
    local btn_one = child(root, "BtnFishermanSellOne")
    local btn_all = child(root, "BtnFishermanSellStackAll")
    assert.is_true(btn_one.Visible)
    assert.is_true(btn_all.Visible)

    -- 出售 1 件：发送 count = 1 且保持对话框打开以便继续卖
    assert.is_true(Eui.click(btn_one))
    assert.same({ target = "fisherman", action = "Feed", count = 1, seq = 1 }, sent[1])
    assert.equals("fisherman", store.active_modal:now())

    -- 快照减为 4 件，详情栏实时刷新
    writer:ingest_event("ItemBarState", {
      slotCount = 4, backpackCount = 8, selectedSlot = 1,
      slots = { { itemId = "item167", count = 4 } },
      backpack = { { itemId = "bass", count = 1, mult = 1 } },
    })
    assert.matches("加速药水 ×4", detail.Text, 1, true)

    -- 出售全部：发送 all = true 并关闭对话框
    assert.is_true(Eui.click(btn_all))
    assert.same({ target = "fisherman", action = "Feed", all = true, seq = 2 }, sent[2])
    assert.is_nil(store.active_modal:now())

    -- 重新对话点「出售全部鱼」进入 confirm：抢占不误关，真正走远自动关 confirm
    assert.is_true(Eui.click(child(root, "BtnFishermanTalk1_" .. anchor_name)))
    assert.is_true(Eui.click(child(root, "BtnDialogueSkip")))
    assert.is_true(Eui.click(child(root, "BtnFishermanSellAll")))
    assert.equals("confirm", store.active_modal:now())

    InteractPromptArbiter.set_source("rescue", {
      { id = "p2", kind = "rescue", position = npc_pos, radius = 3 },
    })
    assert.equals("confirm", store.active_modal:now())

    writer:update_spatial({ x = 80, y = 0, z = 80 }, {})
    assert.is_nil(store.active_modal:now())
    view:dispose()
  end)

  it("高危#11：图鉴红点在初始化与上岸/获鱼变更时主动拉取，无需切到图鉴页即点亮 MenuEntryRedDot", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local pulls = 0
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        request_compendium = function() pulls = pulls + 1 end,
      },
      hud = { HudMenuView.spec() },
    })

    -- 初始化即拉取 1 次图鉴基线
    assert.equals(1, pulls)
    writer:ingest_event("CompendiumState", { seq = 1, state = "ready", unlocked = {}, total = 0 })
    assert.is_false(child(root, "MenuEntryRedDot").Visible)

    -- 钓鱼上岸后自动触发拉取图鉴
    writer:advance_clock(1)
    writer:ingest_event("ReelInRE", { action = "landed", session = "r1", progress = 100 })
    assert.equals(2, pulls)

    -- 收到含新鱼的 CompendiumState，未切图鉴页红点直接亮起
    writer:ingest_event("CompendiumState", { seq = 2, state = "ready", unlocked = { bass = true }, total = 1 })
    assert.is_true(store.red_dots:now().compendium)
    assert.is_true(child(root, "MenuEntryRedDot").Visible)
    view:dispose()
  end)

  it("中低危#2/#11：抽奖机气泡文案为「抽奖机 · 抽奖」，玩家静止时随仲裁让位且不误关已开抽奖窗口", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local anchor_name = GameCfg.Lottery.machine_anchors()[1]
    local pos = { x = 0, y = 0, z = 0 }
    ZoneMarkers.anchor_positions[anchor_name] = pos
    local root = Eui.node({ Name = "UIRoot" })
    local scene_nodes = {}
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        find_lottery_anchor = function(name)
          if name == anchor_name then return { Name = name, Position = pos } end
          return nil
        end,
        create_lottery_scene_node = function()
          local n = Eui.node({ Name = "LotteryBubble", Parent = root, Visible = false })
          scene_nodes[#scene_nodes + 1] = n
          return n
        end,
      },
      overlays = { lottery_interaction = LotteryInteraction.spec() },
    })

    writer:update_spatial(pos, {})
    assert.equals("抽奖机 · 抽奖", child(root, "LabelLotteryEnterTheme").Text)
    assert.is_true(scene_nodes[1].Visible)
    assert.is_true(Eui.click(child(root, "BtnLotteryEnter")))
    assert.equals("lottery", store.active_modal:now())

    -- 玩家静止不动，抢救动态气泡抢占 is_exclusive：气泡隐藏，但 lottery 窗口不被误关
    InteractPromptArbiter.set_source("rescue", {
      { id = "p2", kind = "rescue", position = pos, radius = 3 },
    })
    assert.is_false(scene_nodes[1].Visible)
    assert.equals("lottery", store.active_modal:now())

    -- 动态气泡消失后抽奖机气泡自动恢复
    InteractPromptArbiter.clear_source("rescue")
    assert.is_true(scene_nodes[1].Visible)

    -- 真正走远后关闭 lottery 窗口
    writer:update_spatial({ x = 80, y = 0, z = 0 }, {})
    assert.is_nil(store.active_modal:now())
    view:dispose()
  end)

  it("中低危#3：SurvivalWeakBg 与渡船倒计时同时激活时不重叠，渡船结束后复归 hint_secondary", function()
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 886 } end,
        now = function() return store.clock.now() end,
      },
      hud = { FerryView.spec() },
      overlays = { survival = SurvivalOverlayView.spec() },
    })

    local layout = MainHudLayout.compute({ width = 1920, height = 886 })
    writer:ingest_event("SurvivalState", { phase = "alive", weakUntil = 130 })
    local weak_bg = child(root, "SurvivalWeakBg")
    assert.is_not_nil(weak_bg)
    assert.is_true(weak_bg.Visible)
    assert.equals(layout.rects.hint_secondary.y, weak_bg.Position.y)

    -- 同时触发渡船倒计时：SurvivalWeakBg 自动下移避让，两者零重叠
    writer:ingest_event("FerryState", {
      phase = "countdown", route_id = GameCfg.Ferry.Routes[1].Id, operation = "op-1", seconds = 5,
    })
    local ferry_bg = child(root, "FerryCountdownBg")
    assert.is_not_nil(ferry_bg)
    assert.is_false(Layout.overlaps(rect_of(ferry_bg), rect_of(weak_bg)))
    assert.is_true(weak_bg.Position.y < ferry_bg.Position.y)

    -- 渡船倒计时结束后，SurvivalWeakBg 自动复位回 hint_secondary
    writer:advance_clock(5)
    assert.is_nil(child(root, "FerryCountdownBg"))
    assert.equals(layout.rects.hint_secondary.y, weak_bg.Position.y)
    view:dispose()
  end)

  it("中低危#5：StoryView 无标题时不回退显示「钓鱼佬」", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
      },
      modals = { story = StoryView.modal_spec() },
    })

    writer:open_modal("story", { lines = { "一段无标题旁白", "第二段" } })
    local title = child(root, "DialogueTitle")
    assert.is_not_nil(title)
    assert.is_nil(title.Text:find("钓鱼佬", 1, true))
    assert.equals("1/2", title.Text)
    view:dispose()
  end)

  it("中低危#6：烧烤信物确认条在换手持物/离开范围后自动复位，out-of-range 给明确提示", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local grill_anchor = GameCfg.Grill.Points[1].AnchorName
    local grill_pos = { x = 10, y = 0, z = 10 }
    ZoneMarkers.anchor_positions[grill_anchor] = grill_pos
    local notices = {}
    local shared = GrillView.new_shared()
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        now = function() return store.clock.now() end,
        notify = function(text) notices[#notices + 1] = text end,
      },
      hud = { GrillView.spec({ shared = shared }) },
      docks = {
        grill = GrillView.bubble_spec({
          shared = shared,
          anchors = { { index = 1, name = grill_anchor, position = grill_pos } },
        }),
      },
    })

    writer:update_spatial(grill_pos, {})
    writer:ingest_event("ItemBarState", {
      selectedSlot = 1,
      slots = { { itemId = "eelHead", count = 1 }, { itemId = "carp", count = 1 } },
    })
    writer:ingest_event("GrillResult", { ok = false, reason = "token-warn" })
    assert.is_not_nil(child(root, "GrillPanel"))
    assert.is_true(child(root, "GrillTokenConfirmText").Visible)

    -- 切换手持槽位后，信物确认条自动复位
    writer:ingest_event("ItemBarState", {
      selectedSlot = 2,
      slots = { { itemId = "eelHead", count = 1 }, { itemId = "carp", count = 1 } },
    })
    assert.is_nil(child(root, "GrillPanel"))

    -- 再次弹出确认条后离开范围：自动复位
    writer:ingest_event("GrillResult", { ok = false, reason = "token-warn" })
    assert.is_not_nil(child(root, "GrillPanel"))
    writer:update_spatial({ x = 80, y = 0, z = 80 }, {})
    assert.is_nil(child(root, "GrillPanel"))

    -- out-of-range 失败给出明确提示而非静默忽略
    writer:ingest_event("GrillResult", { ok = false, reason = "out-of-range" })
    assert.equals("离烧烤架太远了", notices[#notices])
    view:dispose()
  end)

  it("中低危#6：重连后清理 reel_overlay_view 模块级状态，同 session ID 可重新挂载收线条", function()
    local store, writer = ClientStore.new({ initial_now = 20 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        now = function() return store.clock.now() end,
        send_reel = function() end,
        send_close = function() end,
      },
      overlays = { reel = ReelOverlayView.spec() },
    })

    -- 先正常上钩并关闭 s1（写入模块级 last_closed_session = "s1"）
    writer:ingest_event("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    assert.is_not_nil(child(root, "ReelPanel"))
    assert.is_true(Eui.click(child(root, "BtnReelClose")))
    assert.is_nil(child(root, "ReelPanel"))

    -- 重连重置会话：清理模块级状态与已关闭记录
    writer:reset_session("reconnect")

    -- 重连后新对局再次出现同名 session "s1"，收线条必须正常弹出
    writer:ingest_event("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    assert.is_not_nil(child(root, "ReelPanel"))
    view:dispose()
  end)
end)
