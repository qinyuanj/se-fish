local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local GroundLootView = require("client.views.ground_loot")
local GameCfg = require("common.rules.game_cfg")

local function row(id, x, z, item_id, warn)
  return { id = id, kind = "item", itemId = item_id or "tilapia", x = x, y = 0, z = z, warn = warn == true }
end

describe("地面气泡与瞄准拾取（#301 客户端宿主）", function()
  local function mount(opts)
    opts = opts or {}
    local sent = {}
    local send = function(payload) sent[#sent + 1] = payload end
    local radius = opts.radius or 2
    return Host.mount({
      initial_now = 10,
      sent = sent,
      touch_default = false,
      hud = opts.with_toggle and { GroundLootView.aim_toggle_spec({ radius = radius }) } or nil,
      docks = { ground_loot = GroundLootView.bubble_spec({ send = send, radius = radius }) },
      overlays = { aim_pickup = GroundLootView.aim_spec({ send = send, on_pick = opts.on_pick, radius = radius }) },
    })
  end

  it("范围内单件建世界锚点主气泡并显示物品名，离开范围或物品消失后零残留", function()
    local env = mount()
    local tilapia_name = GameCfg.Items.Definitions.tilapia and GameCfg.Items.Definitions.tilapia.Name
    assert.is_true(env:ingest("LootState", { list = { row("loot-1", 1, 1), row("loot-2", 40, 40) } }))
    env:spatial({ x = 1, y = 0, z = 1 })
    assert.equals(1, env:alive_count("BtnPickupCluster"))
    local scene_node, btn = env:node_alive("SceneNodeGroundLoot"), env:node_alive("BtnPickupCluster")
    assert.is_not_nil(scene_node)
    assert.equals(scene_node, btn.Parent)
    assert.equals(tilapia_name and ("拾取 · " .. tilapia_name) or "拾取", env:btn_text(btn))
    assert.is_true(Eui.click(btn))
    assert.same({ { action = "Pickup", value = "loot-1" } }, env.sent)

    env:spatial({ x = 30, y = 0, z = 30 })
    assert.equals(0, env:alive_count("BtnPickupCluster"))
    assert.equals(0, btn.OnClicked:Count())

    env:spatial({ x = 40, y = 0, z = 40 })
    assert.equals(1, env:alive_count("BtnPickupCluster"))
    assert.is_true(env:ingest("LootState", { list = {} }))
    assert.equals(0, env:alive_count("BtnPickupCluster"))
    env:dispose()
    assert.equals(0, env:alive_count("BtnPickupCluster"))
  end)

  it("多件掉落物合并为单个「拾取 (N)」主气泡：点按拾取最近一件，长按全部拾取", function()
    local env = mount()
    assert.is_true(env:ingest("LootState", { list = { row("far", 1.5, 0), row("near", 0.4, 0), row("mid", 0.9, 0) } }))
    env:spatial({ x = 0, y = 0, z = 0 })
    assert.equals(1, env:alive_count("BtnPickupCluster"))
    local btn = env:node_alive("BtnPickupCluster")
    assert.equals("拾取 (3)", env:btn_text(btn))

    -- 点按：只拾取最近的一件；紧随 OnClicked 不重复触发
    Host.press_hold(btn, { x = 100, y = 100 }, 0.1, env.writer)
    btn.OnTouchEnded:Fire({ EndedPosition = { x = 100, y = 100 } })
    Eui.click(btn)
    assert.same({ { action = "Pickup", value = "near" } }, env.sent)

    -- 剩余 2 件时气泡原地更新
    assert.is_true(env:ingest("LootState", { list = { row("far", 1.5, 0), row("mid", 0.9, 0) } }))
    assert.equals(btn, env:node_alive("BtnPickupCluster"))
    assert.equals("拾取 (2)", env:btn_text(btn))

    -- 长按（>= 0.35s）：单条发送 PickupAll
    Host.press_hold(btn, { x = 100, y = 100 }, 0.4, env.writer)
    btn.OnTouchEnded:Fire({ EndedPosition = { x = 100, y = 100 } })
    Eui.click(btn)
    assert.same({ { action = "Pickup", value = "near" }, { action = "PickupAll", ids = { "mid", "far" } } }, env.sent)
    env:dispose()
    assert.equals(0, env:alive_count("BtnPickupCluster"))
  end)

  it("瞄准蒙版只在瞄准态存在，退出或销毁根后零残留", function()
    local env = mount()
    assert.equals(0, env:alive_count("AimPickup"))
    env.writer:set_overlay("aim_pickup", true)
    assert.equals(1, env:alive_count("AimPickup"))
    env.writer:set_overlay("aim_pickup", false)
    assert.equals(0, env:alive_count("AimPickup"))
    env.writer:set_overlay("aim_pickup", true)
    env.root:Destroy()
    assert.equals(0, env:alive_count("AimPickup"))
    assert.is_false(env.view.is_alive:now())
  end)

  it("瞄准拾取按钮打通蒙版开关、最近物品拾取回调、离场关闭与满包提示", function()
    local env = mount({ with_toggle = true })
    assert.is_nil(env:node_alive("BtnAimPickup"))
    env:ingest("LootState", { list = { row("far", 1.8, 0), row("near", 0.5, 0) } })
    env:spatial({ x = 0, y = 0, z = 0 })

    local toggle = env:node_alive("BtnAimPickup")
    assert.equals("瞄准拾取", env:btn_text(toggle))
    assert.is_true(Eui.click(toggle))
    local mask = env:node_alive("AimPickupMask")
    assert.equals("EUILayout", mask.UnitType)
    assert.is_not_nil(env:node_alive("LootAimHint"))

    assert.is_true(Eui.click(mask))
    assert.same({ { action = "Pickup", value = "near" } }, env.sent)
    assert.is_nil(env:node_alive("AimPickupMask"))

    assert.is_true(Eui.click(toggle))
    assert.is_not_nil(env:node_alive("AimPickupMask"))
    env:spatial({ x = 50, y = 0, z = 50 })
    assert.is_nil(env:node_alive("AimPickupMask"))
    assert.is_nil(env:node_alive("BtnAimPickup"))

    env:ingest("LootResult", { ok = false, reason = "full" })
    assert.same({ "背包已满" }, env.notices)
    env:dispose()
  end)
end)
