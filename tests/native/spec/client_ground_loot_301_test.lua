
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GroundLootView = require("client.views.ground_loot_view")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local GameCfg = require("common.game_cfg")
local SpokeClock = require("common.spoke_clock")

local function row(id, x, z, item_id, warn)
  return { id = id, kind = "item", itemId = item_id or "tilapia", x = x, y = 0, z = z, warn = warn == true }
end

local function mount(opts)
  opts = opts or {}
  local clock = SpokeClock.new(10)
  local store, writer = ClientStore.new({ clock = clock })
  local root = Eui.node({ Name = "UIRoot" })
  local created = {}
  local sent = {}
  local notices = {}
  local view = RootView.mount(root, store, {
    services = {
      set_overlay = function(id, active) writer:set_overlay(id, active) end,
      notify = function(text) notices[#notices + 1] = text end,
    },
    create_node = function(kind, props)
      local node = Eui.node(props or {})
      node.UnitType = kind
      created[#created + 1] = node
      return node
    end,
    hud = opts.with_toggle and {
      GroundLootView.aim_toggle_spec({ radius = opts.radius or 2 }),
    } or nil,
    docks = {
      ground_loot = GroundLootView.bubble_spec({
        send = function(payload) sent[#sent + 1] = payload end,
        radius = opts.radius or 2,
      }),
    },
    overlays = {
      aim_pickup = GroundLootView.aim_spec({
        send = function(payload) sent[#sent + 1] = payload end,
        on_pick = opts.on_pick,
        radius = opts.radius or 2,
      }),
    },
  })
  return {
    root = root,
    store = store,
    writer = writer,
    view = view,
    created = created,
    sent = sent,
    notices = notices,
    clock = clock,
  }
end

local function alive_named(env, prefix)
  local n = 0
  for _, node in ipairs(env.created) do
    if not node.Destroyed and type(node.Name) == "string" and node.Name:find(prefix, 1, true) == 1 then
      n = n + 1
    end
  end
  return n
end

local function node_named(env, name)
  for _, node in ipairs(env.created) do
    if not node.Destroyed and node.Name == name then return node end
  end
end

local function button_text(btn)
  local sub = btn and btn:FindFirstChild("LabelButtonText", false) or nil
  return sub and sub.Text or nil
end

describe("地面气泡与瞄准拾取（#301 客户端宿主）", function()
  after_each(function()
    InteractPromptArbiter.reset_dynamic()
  end)

  it("范围内单件建世界锚点主气泡并显示物品名，离开范围或物品消失后零残留", function()
    local env = mount()
    local tilapia_name = GameCfg.Items.Definitions.tilapia and GameCfg.Items.Definitions.tilapia.Name
    assert.is_true(env.writer:ingest_event("LootState", { list = { row("loot-1", 1, 1), row("loot-2", 40, 40) } }))
    env.writer:update_spatial({ x = 1, y = 0, z = 1 }, {})
    assert.equals(1, alive_named(env, "BtnPickupCluster"))
    local scene_node = node_named(env, "SceneNodeGroundLoot")
    local btn = node_named(env, "BtnPickupCluster")
    assert.is_not_nil(scene_node)
    assert.is_not_nil(btn)
    assert.equals(scene_node, btn.Parent)
    assert.equals("", btn.ButtonText)
    local expected_single = tilapia_name and ("拾取 · " .. tilapia_name) or "拾取"
    assert.equals(expected_single, button_text(btn))
    assert.is_true(Eui.click(btn))
    assert.same({ { action = "Pickup", value = "loot-1" } }, env.sent)

    env.writer:update_spatial({ x = 30, y = 0, z = 30 }, {})
    assert.equals(0, alive_named(env, "BtnPickupCluster"))
    assert.equals(0, btn.OnClicked:Count())

    env.writer:update_spatial({ x = 40, y = 0, z = 40 }, {})
    assert.equals(1, alive_named(env, "BtnPickupCluster"))
    assert.is_true(env.writer:ingest_event("LootState", { list = {} }))
    assert.equals(0, alive_named(env, "BtnPickupCluster"))
    env.view:dispose()
    assert.equals(0, alive_named(env, "BtnPickupCluster"))
  end)

  it("多件掉落物合并为单个「拾取 (N)」主气泡：点按拾取最近一件，长按全部拾取", function()
    local env = mount()
    assert.is_true(env.writer:ingest_event("LootState", {
      list = {
        row("far", 1.5, 0),
        row("near", 0.4, 0),
        row("mid", 0.9, 0),
      },
    }))
    env.writer:update_spatial({ x = 0, y = 0, z = 0 }, {})
    assert.equals(1, alive_named(env, "BtnPickupCluster"))
    local btn = node_named(env, "BtnPickupCluster")
    assert.equals("拾取 (3)", button_text(btn))

    -- 点按（TouchBegan -> 短时 TouchEnded）：只拾取最近的一件
    btn.OnTouchBegan:Fire({ BeganPosition = { x = 100, y = 100 } })
    env.writer:advance_clock(0.1)
    btn.OnTouchEnded:Fire({ EndedPosition = { x = 100, y = 100 } })
    -- 紧随其后的引擎 OnClicked 不重复触发
    Eui.click(btn)
    assert.same({ { action = "Pickup", value = "near" } }, env.sent)

    -- 剩余 2 件时气泡原地更新为「拾取 (2)」
    assert.is_true(env.writer:ingest_event("LootState", {
      list = { row("far", 1.5, 0), row("mid", 0.9, 0) },
    }))
    assert.equals(btn, node_named(env, "BtnPickupCluster"))
    assert.equals("拾取 (2)", button_text(btn))

    -- 长按（>= 0.35s）：按距离由近到远全部拾取
    btn.OnTouchBegan:Fire({ BeganPosition = { x = 100, y = 100 } })
    env.writer:advance_clock(0.4)
    btn.OnTouchEnded:Fire({ EndedPosition = { x = 100, y = 100 } })
    Eui.click(btn)
    assert.same({
      { action = "Pickup", value = "near" },
      { action = "Pickup", value = "mid" },
      { action = "Pickup", value = "far" },
    }, env.sent)

    env.view:dispose()
    assert.equals(0, alive_named(env, "BtnPickupCluster"))
  end)

  it("瞄准蒙版只在瞄准态存在，退出或销毁根后零残留", function()
    local env = mount()
    assert.equals(0, alive_named(env, "AimPickup"))
    env.writer:set_overlay("aim_pickup", true)
    assert.equals(1, alive_named(env, "AimPickup"))
    env.writer:set_overlay("aim_pickup", false)
    assert.equals(0, alive_named(env, "AimPickup"))
    env.writer:set_overlay("aim_pickup", true)
    env.root:Destroy()
    assert.equals(0, alive_named(env, "AimPickup"))
    assert.is_false(env.view.is_alive:now())
  end)

  it("瞄准拾取按钮打通蒙版开关、最近物品拾取回调、离场关闭与满包提示", function()
    local env = mount({ with_toggle = true })
    assert.is_nil(node_named(env, "BtnAimPickup"))
    env.writer:ingest_event("LootState", { list = { row("far", 1.8, 0), row("near", 0.5, 0) } })
    env.writer:update_spatial({ x = 0, y = 0, z = 0 }, {})

    local toggle = node_named(env, "BtnAimPickup")
    assert.is_not_nil(toggle)
    assert.equals("", toggle.ButtonText)
    assert.equals("瞄准拾取", toggle:FindFirstChild("LabelButtonText", false).Text)
    assert.is_true(Eui.click(toggle))
    local mask = node_named(env, "AimPickupMask")
    assert.is_not_nil(mask)
    assert.equals("EUILayout", mask.UnitType)
    assert.is_not_nil(node_named(env, "LootAimHint"))

    assert.is_true(Eui.click(mask))
    assert.same({ { action = "Pickup", value = "near" } }, env.sent)
    assert.is_nil(node_named(env, "AimPickupMask"))

    assert.is_true(Eui.click(toggle))
    assert.is_not_nil(node_named(env, "AimPickupMask"))
    env.writer:update_spatial({ x = 50, y = 0, z = 50 }, {})
    assert.is_nil(node_named(env, "AimPickupMask"))
    assert.is_nil(node_named(env, "BtnAimPickup"))

    env.writer:ingest_event("LootResult", { ok = false, reason = "full" })
    assert.same({ "背包已满" }, env.notices)
    env.view:dispose()
  end)
end)
