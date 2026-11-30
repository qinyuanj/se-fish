-- 切片 26：client.views.main_hud_equip_popups 的 PopupBehavior.emit_operate 上行协议补测（CRAP 第二轮清零）。
-- 先列失败方式：
--   1. 注入了 send_hud_operate 时仍走 ItemBarAction 兜底，或两条上行同时发出；
--   2. 走 send_hud_operate 时给 payload 补 action / seq 字段，破坏 HUD operate 原样透传；
--   3. 服务表里两个上行函数都没有时不是静默返回，而是报错或崩溃；
--   4. 兜底路径的 seq 不单调递增，或 payload 字段没有并入 body。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")

local WEAPON_KNIFE = "item135"
local WEAPON_PISTOL = "item137"

describe("主 HUD 装备浮层的 Operate 上行（slice-26）", function()
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Color = rawget(_G, "Color"),
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Color = saved_globals.Color
  end)

  local function mount_popups(services, weapons)
    local store, writer = ClientStore.new({ initial_now = 100 })
    local root_node = Eui.node({ Name = "UIRoot" })
    local nodes = {}

    local function create_node(kind, props)
      local node = Eui.node({
        Name = props.Name,
        Kind = kind,
        Parent = props.Parent,
        Visible = props.Visible,
        Text = props.Text,
        TouchEnabled = props.TouchEnabled,
      })
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" then
          node[k] = v
        end
      end
      nodes[node.Name] = node
      return node
    end

    local view = RootView.mount(root_node, store, {
      create_node = create_node,
      services = services,
      hud = {
        MainHudEquipPopups.spec({
          get_resolution = function() return { x = 1920, y = 1080 } end,
        }),
      },
    })
    assert.is_nil(view.root.fault)

    writer:ingest_event("ItemBarState", {
      slotCount = 8,
      slots = {},
      weapons = weapons,
      selectedWeapon = WEAPON_KNIFE,
      bait = { [GameCfg.Items.Id.Worm] = 2 },
      selectedBait = GameCfg.Items.Id.Worm,
    })
    return { store = store, writer = writer, root_node = root_node, view = view, nodes = nodes }
  end

  it("注入 send_hud_operate 时原样透传 payload 且不再走 ItemBarAction 兜底", function()
    local hud_payloads = {}
    local item_bodies = {}
    local env = mount_popups({
      send_hud_operate = function(payload) hud_payloads[#hud_payloads + 1] = payload end,
      send_item_bar = function(body) item_bodies[#item_bodies + 1] = body end,
    }, { [WEAPON_KNIFE] = 1, [WEAPON_PISTOL] = 0 })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    assert.is_true(Eui.click(env.nodes["WeaponPopupCell_" .. WEAPON_KNIFE]))

    assert.equals(1, #hud_payloads)
    assert.equals(0, #item_bodies)
    assert.equals("attack", hud_payloads[1].op)
    assert.equals(WEAPON_KNIFE, hud_payloads[1].weapon)
    -- HUD operate 直发不补 action / seq：这两项只属于 ItemBarAction 兜底通道。
    assert.is_nil(hud_payloads[1].action)
    assert.is_nil(hud_payloads[1].seq)

    env.view:dispose()
  end)

  it("两个上行函数都缺失时静默返回：浮层照常收起且不抛错", function()
    local env = mount_popups({}, { [WEAPON_KNIFE] = 1, [WEAPON_PISTOL] = 0 })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    local dismiss = env.nodes.PopupDismiss
    assert.is_not_nil(dismiss)
    assert.is_true(Eui.click(env.nodes["WeaponPopupCell_" .. WEAPON_KNIFE]))
    assert.is_true(dismiss.Destroyed)

    env.view:dispose()
  end)

  it("只有 send_item_bar 时兜底成带单调 seq 的 Operate，payload 字段并入 body", function()
    local bodies = {}
    local env = mount_popups({
      send_item_bar = function(body) bodies[#bodies + 1] = body end,
    }, { [WEAPON_KNIFE] = 1, [WEAPON_PISTOL] = 1 })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    assert.is_true(Eui.click(env.nodes["WeaponPopupCell_" .. WEAPON_KNIFE]))
    assert.is_true(Eui.click(env.nodes.WeaponBar))
    assert.is_true(Eui.click(env.nodes["WeaponPopupCell_" .. WEAPON_PISTOL]))

    assert.equals(2, #bodies)
    for index, body in ipairs(bodies) do
      assert.equals("Operate", body.action)
      assert.equals("attack", body.op)
      assert.equals(index, body.seq)
    end
    assert.equals(WEAPON_KNIFE, bodies[1].weapon)
    assert.equals(WEAPON_PISTOL, bodies[2].weapon)

    env.view:dispose()
  end)
end)
