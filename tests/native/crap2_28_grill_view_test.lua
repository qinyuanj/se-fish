-- 烧烤视图 CRAP 拆分（slice-28）的行为测试：
-- 1) bubble_spec 的锚点过滤、显示名与去重键；2) render_progress 的进度换算与文案缓存；
-- 3) on_server_event 的成功/失败分派（含非表载荷、未知原因与 busy 复位）。

local GameCfg = require("common.game_cfg")
local ZoneMarkers = require("common.zone_markers")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GrillView = require("client.views.grill_view")
local Eui = require("tests.support.eui_double")

local function mount(store)
  local sent, notices = {}, {}
  local shared = GrillView.new_shared()
  local root = Eui.node({ Name = "UIRoot" })
  RootView.mount(root, store, {
    hud = { GrillView.spec({ shared = shared }) },
    services = {
      send_grill = function(payload) sent[#sent + 1] = payload end,
      notify = function(text) notices[#notices + 1] = text end,
      now = function() return store.clock.now() end,
    },
    create_node = function(kind, props)
      return Eui.node({
        Kind = kind,
        Name = props and props.Name,
        Parent = props and props.Parent,
        Visible = props and props.Visible ~= false,
        Text = props and (props.Text or props.ButtonText) or "",
        Position = props and props.Position,
        Size = props and props.Size,
        TouchEnabled = kind == "EUIButton",
      })
    end,
  })
  return root, sent, notices, shared
end

local function child(root, name)
  return root:FindFirstChild(name, true)
end

--- 直接驱动 bubble_spec 产出的 items 回调，控制 es:d 的两个读数源。
local function collect(spec, position, character)
  local values = { pos = position, chr = character }
  local es = { d = function(_, signal) return values[signal] end }
  return spec.items(es, { position = "pos", local_character = "chr" })
end

describe("烧烤视图 CRAP 拆分行为（slice-28）", function()
  local saved = {}

  before_each(function()
    saved.vector, saved.color = rawget(_G, "Vector2"), rawget(_G, "Color")
    saved.ready, saved.positions = ZoneMarkers.ready, ZoneMarkers.anchor_positions
    saved.burn = GameCfg.Grill.BurnSec
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    ZoneMarkers.ready = true
    ZoneMarkers.anchor_positions = {}
  end)

  after_each(function()
    ZoneMarkers.ready, ZoneMarkers.anchor_positions = saved.ready, saved.positions
    GameCfg.Grill.BurnSec = saved.burn
    _G.Vector2, _G.Color = saved.vector, saved.color
  end)

  it("气泡锚点按位置、半径、互斥与命名规则过滤", function()
    local near = { x = 0, y = 0, z = 0 }
    local far = { x = 500, y = 0, z = 500 }
    local anchor = GameCfg.Grill.Points[1].AnchorName
    ZoneMarkers.anchor_positions = { [anchor] = near }

    -- 玩家位置缺失 / 配置缺省 → 空表
    assert.same({}, collect(GrillView.bubble_spec(), nil, nil))
    assert.same({}, collect(GrillView.bubble_spec({}), near, nil))

    -- 显式 name：条目字段原样透传
    local list = collect(GrillView.bubble_spec({ anchors = {
      { index = 5, name = anchor, position = near },
    } }), near, nil)
    assert.equals(1, #list)
    assert.same({ index = 5, name = anchor, position = near }, list[1])

    -- 只有 point.AnchorName：取其锚点名，序号取 entry.index
    list = collect(GrillView.bubble_spec({ anchors = {
      { index = 9, point = { AnchorName = anchor }, position = near },
    } }), near, nil)
    assert.equals(1, #list)
    assert.equals(9, list[1].index)
    assert.equals(anchor, list[1].name)

    -- 既无 name 也无 point：兜底名 Grill_<序号> 未登记 → 互斥拒绝
    list = collect(GrillView.bubble_spec({ anchors = { { position = near } } }), near, nil)
    assert.equals(0, #list)
    assert.equals("grill:5:" .. anchor,
      GrillView.bubble_spec().key_of({ index = 5, name = anchor }))

    -- 超半径 / 缺坐标 → 过滤
    list = collect(GrillView.bubble_spec({ anchors = {
      { name = anchor, position = far },
      { name = anchor },
    } }), near, nil)
    assert.equals(0, #list)
  end)

  it("进度按烘焙时长换算，秒数非法按 0，文案不变不重写", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local root = mount(store)
    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })
    local time = child(root, "GrillTime")
    local progress = child(root, "GrillProgress")
    assert.equals("已烤 0.00 秒", time.Text)
    assert.equals(0, progress.Percent)

    -- 重复快照文案不变 → 不重写标签（值仍正确）
    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })
    assert.equals("已烤 0.00 秒", time.Text)

    writer:advance_clock(2)
    assert.equals("已烤 2.00 秒", time.Text)
    assert.is_true(progress.Percent > 0)

    -- 烘焙时长非正 → 进度按 0
    GameCfg.Grill.BurnSec = 0
    writer:advance_clock(1)
    assert.equals("已烤 3.00 秒", time.Text)
    assert.equals(0, progress.Percent)

    -- startedAt 非法 → 已烤按 0
    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = "bad" })
    assert.equals("已烤 0.00 秒", time.Text)
  end)

  it("GrillResult 回执分派：非表载荷、未知原因、非 Start/Takeout 与 busy", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local root, sent, notices, shared = mount(store)
    writer:ingest_event("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })

    writer:ingest_event("GrillResult", { ok = true, action = "Other" })
    assert.equals(0, #notices)
    assert.equals(0, #sent)

    writer:ingest_event("GrillResult", { ok = false, reason = "no-such-reason" })
    assert.equals(0, #notices)
    assert.equals(0, #sent)

    writer:ingest_event("GrillResult", "not-a-table")
    assert.equals(0, #notices)
    assert.equals(0, #sent)

    -- busy：放回面板并发一次 Query
    shared.panel_hidden:set(true)
    assert.is_nil(child(root, "GrillPanel"))
    writer:ingest_event("GrillResult", { ok = false, reason = "busy" })
    assert.equals("Query", sent[#sent].action)
    assert.is_not_nil(child(root, "GrillPanel"))

    -- Takeout：倍率缺省按 1，带倍率按数值出文案
    local carp = GameCfg.Items.Definitions.carp.Name
    writer:ingest_event("GrillResult", { ok = true, action = "Takeout", itemId = "carp" })
    local one = notices[#notices]
    assert.equals(1, one:find(GameCfg.Grill.CookedPrefix .. carp, 1, true))
    writer:ingest_event("GrillResult", { ok = true, action = "Takeout", itemId = "carp", rate = 2 })
    local two = notices[#notices]
    assert.is_true(two ~= one)
    assert.is_true(two:find("2", 1, true) ~= nil)

    -- 失败原因逐条命中各自的提示
    writer:ingest_event("GrillResult", { ok = false, reason = "token-warn" })
    assert.same(GameCfg.Grill.TokenWarnText, notices[#notices])
    writer:ingest_event("GrillResult", { ok = false, reason = "no-fish" })
    assert.same(GameCfg.Grill.NoFishText, notices[#notices])
    writer:ingest_event("GrillResult", { ok = false, reason = "full" })
    assert.same(GameCfg.Grill.FullText, notices[#notices])
    writer:ingest_event("GrillResult", { ok = false, reason = "burnt" })
    assert.same(GameCfg.Grill.BurntText, notices[#notices])
    -- 焦糊只提示一次：重复回执不再追加
    local burnt_count = #notices
    writer:ingest_event("GrillResult", { ok = false, reason = "burnt" })
    assert.equals(burnt_count, #notices)

    -- Start：复位焦糊标记与面板
    writer:ingest_event("GrillResult", { ok = true, action = "Start" })
    assert.equals(burnt_count, #notices)
    root:Destroy()
  end)
end)
