
local GameCfg = require("common.game_cfg")
local ZoneMarkers = require("common.zone_markers")
local Tokens = require("client.ui.tokens")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GrillView = require("client.views.grill_view")
local ReelOverlayView = require("client.views.reel_overlay_view")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local Eui = require("tests.support.eui_double")

local function mount(store, opts)
  opts = opts or {}
  local sent = opts.sent or {}
  local notices = opts.notices or {}
  local shared = GrillView.new_shared()
  local root = Eui.node({ Name = "UIRoot" })
  local view = RootView.mount(root, store, {
    hud = { GrillView.spec({ shared = shared }) },
    overlays = opts.with_reel and {
      reel = ReelOverlayView.spec(),
    } or nil,
    docks = opts.anchors and {
      grill = GrillView.bubble_spec({ shared = shared, anchors = opts.anchors }),
    } or nil,
    services = {
      send_grill = function(payload) sent[#sent + 1] = payload end,
      send_reel = function() end,
      send_close = function() end,
      notify = function(text) notices[#notices + 1] = text end,
      now = function() return store.clock.now() end,
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
    },
    create_node = function(kind, props)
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
      for k, v in pairs(props or {}) do node[k] = v end
      return node
    end,
  })
  return root, view, sent, notices
end

local function child(root, name)
  return root:FindFirstChild(name, true)
end

describe("客户端烧烤视图宿主入口（#310）", function()
  local saved_vector, saved_color, saved_ready, saved_positions

  before_each(function()
    saved_vector = rawget(_G, "Vector2")
    saved_color = rawget(_G, "Color")
    saved_ready, saved_positions = ZoneMarkers.ready, ZoneMarkers.anchor_positions
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    ZoneMarkers.ready = true
    ZoneMarkers.anchor_positions = { [GameCfg.Grill.Points[1].AnchorName] = { x = 10, y = 0, z = 10 } }
  end)

  after_each(function()
    InteractPromptArbiter.reset_dynamic()
    ZoneMarkers.ready, ZoneMarkers.anchor_positions = saved_ready, saved_positions
    _G.Vector2 = saved_vector
    _G.Color = saved_color
  end)

  it("烤制中显示两位小数倍率、最佳出锅金色高亮段且原地刷新，取出携带正整数 seq，结束后零残留", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local root, _, sent = mount(store)
    assert.is_nil(child(root, "GrillPanel"))

    writer:ingest_event("GrillState", {
      state = "cooking",
      itemId = "carp",
      mult = 1.5,
      startedAt = 1000,
    })
    local panel = child(root, "GrillPanel")
    local rate = child(root, "GrillRate")
    local time = child(root, "GrillTime")
    local progress = child(root, "GrillProgress")
    local sweet_spot = child(root, "GrillSweetSpot")
    assert.is_not_nil(panel)
    assert.is_true(panel.Visible)
    assert.is_not_nil(panel.Size)
    assert.is_true(panel.Size.x > 0 and panel.Size.y > 0)
    assert.is_not_nil(progress)
    assert.equals("EUILoadingBar", progress.Kind)
    assert.is_not_nil(sweet_spot)
    assert.equals(Tokens.ASSET.BLOCK, sweet_spot.Image)
    assert.same(Tokens.COLOR.GOLD, sweet_spot.Color)
    assert.is_false(sweet_spot.TouchEnabled)
    assert.is_false(sweet_spot.SwallowTouchEnabled)
    assert.is_true(sweet_spot.Size.x >= 12)
    assert.equals("倍率 1.00", rate.Text)
    assert.equals("已烤 0.00 秒", time.Text)

    writer:advance_clock(1)
    assert.equals(panel, child(root, "GrillPanel"))
    assert.equals("倍率 1.25", rate.Text)
    assert.equals("已烤 1.00 秒", time.Text)
    assert.is_true(progress.Percent > 0)

    local takeout = child(root, "GrillTakeout")
    assert.equals("", takeout.ButtonText)
    assert.equals(GameCfg.Grill.TakeoutText, takeout:FindFirstChild("LabelButtonText", false).Text)
    assert.is_true(Eui.click(takeout))
    assert.same({ action = "Takeout", seq = 1 }, sent[#sent])

    assert.is_true(Eui.click(takeout))
    assert.same({ action = "Takeout", seq = 2 }, sent[#sent])

    writer:ingest_event("GrillState", { state = "burnt" })
    assert.is_nil(child(root, "GrillPanel"))
    assert.equals(0, takeout.OnClicked:Count())

    writer:ingest_event("GrillState", {
      state = "cooking",
      itemId = "carp",
      startedAt = 1001,
    })
    panel = child(root, "GrillPanel")
    takeout = child(root, "GrillTakeout")
    assert.is_not_nil(panel)
    root:Destroy()
    assert.is_true(panel.Destroyed)
    assert.equals(0, takeout.OnClicked:Count())
    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })
    assert.is_nil(child(root, "GrillPanel"))
  end)

  it("场景气泡触发投入、信物内联确认条（烤/算了）、关闭重开与 GrillResult 提示", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local root, _, sent, notices = mount(store, {
      anchors = {
        { index = 1, name = GameCfg.Grill.Points[1].AnchorName, position = { x = 10, y = 0, z = 10 } },
      },
    })
    writer:update_spatial({ x = 50, y = 0, z = 50 }, {})
    assert.is_nil(child(root, "BtnGrill1"))

    writer:update_spatial({ x = 10, y = 0, z = 10 }, {})
    local bubble = child(root, "BtnGrill1")
    assert.is_not_nil(bubble)
    assert.equals("烧烤架 · 烧烤", bubble:FindFirstChild("LabelButtonText", false).Text)

    assert.is_true(Eui.click(bubble))
    assert.same({ action = "Start", seq = 1 }, sent[#sent])

    -- 收到信物警告：在 GrillPanel 内联展示确认条，点「算了」直接关闭不发送 confirm
    writer:ingest_event("GrillResult", { ok = false, reason = "token-warn" })
    assert.is_not_nil(child(root, "GrillPanel"))
    local confirm_text = child(root, "GrillTokenConfirmText")
    local confirm_yes = child(root, "GrillTokenConfirmYes")
    local confirm_no = child(root, "GrillTokenConfirmNo")
    assert.is_not_nil(confirm_text)
    assert.is_true(confirm_text.Visible)
    assert.equals("这是信物，确定要烤吗？", confirm_text.Text)
    assert.equals("烤", confirm_yes:FindFirstChild("LabelButtonText", false).Text)
    assert.equals("算了", confirm_no:FindFirstChild("LabelButtonText", false).Text)
    assert.is_true(Eui.click(confirm_no))
    assert.is_nil(child(root, "GrillPanel"))
    assert.equals(1, #sent)

    -- 再次触发信物警告后点「烤」：发送 confirm = true
    writer:ingest_event("GrillResult", { ok = false, reason = "token-warn" })
    confirm_yes = child(root, "GrillTokenConfirmYes")
    assert.is_not_nil(confirm_yes)
    assert.is_true(Eui.click(confirm_yes))
    assert.same({ action = "Start", seq = 2, confirm = true }, sent[#sent])
    assert.is_nil(child(root, "GrillPanel"))

    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = 1002 })
    assert.is_not_nil(child(root, "GrillPanel"))
    assert.is_false(child(root, "GrillTokenConfirmText").Visible)
    assert.is_true(Eui.click(child(root, "GrillClose")))
    assert.is_nil(child(root, "GrillPanel"))
    assert.is_true(Eui.click(bubble))
    assert.same({ action = "Query", seq = 3 }, sent[#sent])
    assert.is_not_nil(child(root, "GrillPanel"))

    writer:ingest_event("GrillResult", { ok = true, action = "Takeout", itemId = "carp", rate = 1.5 })
    assert.matches("1.50", notices[#notices], 1, true)
    writer:ingest_event("GrillResult", { ok = false, reason = "no-fish" })
    assert.equals(GameCfg.Grill.NoFishText, notices[#notices])
    writer:ingest_event("GrillResult", { ok = false, reason = "full" })
    assert.equals(GameCfg.Grill.FullText, notices[#notices])

    writer:update_spatial({ x = 50, y = 0, z = 50 }, {})
    assert.is_nil(child(root, "BtnGrill1"))
    assert.equals(0, bubble.OnClicked:Count())
    root:Destroy()
  end)

  it("GrillPanel 与 ReelPanel 互斥：收线进行中隐藏烧烤面板，结束收线后恢复显示", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local root = mount(store, { with_reel = true })

    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })
    assert.is_not_nil(child(root, "GrillPanel"))
    assert.is_nil(child(root, "ReelPanel"))

    -- 上钩进入收线：ReelPanel 出现，GrillPanel 自动隐藏
    writer:ingest_event("CastState", { phase = "hooked", reelSession = "reel-1", castId = 1 })
    assert.is_not_nil(child(root, "ReelPanel"))
    assert.is_nil(child(root, "GrillPanel"))

    -- 点击「结束收线」：ReelPanel 销毁，GrillPanel 立即恢复显示
    assert.is_true(Eui.click(child(root, "BtnReelClose")))
    assert.is_nil(child(root, "ReelPanel"))
    assert.is_not_nil(child(root, "GrillPanel"))

    -- 再次进入收线并脱钩恢复
    writer:ingest_event("CastState", { phase = "hooked", reelSession = "reel-2", castId = 2 })
    assert.is_not_nil(child(root, "ReelPanel"))
    assert.is_nil(child(root, "GrillPanel"))

    writer:ingest_event("CastState", { phase = "idle" })
    assert.is_nil(child(root, "ReelPanel"))
    assert.is_not_nil(child(root, "GrillPanel"))

    root:Destroy()
  end)

  it("烤糊提示使用配置文案且不重复弹两次", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local _, _, _, notices = mount(store)
    writer:ingest_event("GrillState", { state = "burnt" })
    writer:ingest_event("GrillResult", { ok = false, reason = "burnt" })
    assert.equals(1, #notices)
    assert.equals(GameCfg.Grill.BurntText, notices[1])
  end)
end)
