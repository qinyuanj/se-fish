-- CRAP 清理 slice-02：client/views/squad_view.lua 拆出的分支补行为测试。
--   1. 区域显示名三级回退：store 区名 -> GameCfg.Zones 配置名 -> tostring(zone_id)；
--   2. 邀请候选退化路径：玩家坐标读不到、共享对象缺 get_players/get_local_player。

local ClientStore = require("client.store.client_store")
local SpokeRuntime = require("common.packages.spoke.runtime.spoke_runtime")
local RootView = require("client.views.root_view")
local SquadView = require("client.views.squad_view")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function make_player(user_id, x, z, phase)
  local attrs = { SurvivalPhase = phase }
  return {
    UserId = user_id,
    Character = { Position = { x = x, y = 0, z = z } },
    GetAttribute = function(_, key)
      return attrs[key]
    end,
  }
end

local function make_zones()
  return {
    fishPond = { Boundary = { MinX = -50, MaxX = 50, MinZ = -50, MaxZ = 50 } },
    shrimpPond = { Boundary = { MinX = 100, MaxX = 200, MinZ = -50, MaxZ = 50 } },
  }
end

local function mount(hud, docks, services)
  local store, writer = ClientStore.new({ initial_now = 100 })
  local root = Eui.node({ Name = "UIRoot" })
  local view = RootView.mount(root, store, {
    hud = hud or {},
    docks = docks or {},
    services = services or {},
    create_node = function(kind, props)
      local node = Eui.node({
        Kind = kind,
        Name = props and props.Name,
        Parent = props and props.Parent,
        Visible = props and props.Visible ~= false,
        Text = props and (props.Text or props.ButtonText) or "",
        TouchEnabled = props and props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
        SwallowTouchEnabled = props and props.SwallowTouchEnabled or false,
        Size = props and props.Size,
        Position = props and props.Position,
        Anchor = props and props.Anchor,
      })
      for key, value in pairs(props or {}) do
        node[key] = value
      end
      return node
    end,
  })
  return { store = store, writer = writer, root = root, view = view }
end

local function set_zone(writer, zone_id, zone_name)
  SpokeRuntime.batch(function()
    writer.states.zone_id:set(zone_id)
    writer.states.zone_name:set(zone_name)
  end)
end

describe("squad_view 拆出分支行为（slice-02）", function()
  local old_vector2
  local old_vector3
  local old_color
  local old_vector4

  before_each(function()
    old_vector2 = rawget(_G, "Vector2")
    old_vector3 = rawget(_G, "Vector3")
    old_color = rawget(_G, "Color")
    old_vector4 = rawget(_G, "Vector4")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
  end)

  after_each(function()
    _G.Vector2 = old_vector2
    _G.Vector3 = old_vector3
    _G.Color = old_color
    _G.Vector4 = old_vector4
  end)

  it("区域显示名按 store 区名 -> 配置表 -> tostring 三级回退", function()
    local notices = {}
    local ctx = mount({ SquadView.hud_spec() }, nil, {
      notify = function(text)
        notices[#notices + 1] = text
      end,
      get_device_resolution = function()
        return { x = 1920, y = 1080 }
      end,
    })
    local badge = child(ctx.root, "ZonePvpBadge")
    local badge_text = child(ctx.root, "ZonePvpBadgeText")
    assert.is_not_nil(badge)
    assert.is_not_nil(badge_text)

    -- store 带区名：直接用 store 的快照名
    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, make_zones())
    assert.equals("鱼塘 · 安全免伤区", badge_text.Text)
    assert.equals(0, #notices)

    -- store 区名为空串：回退到配置表里的「虾池」，首次跨入 PK 区弹通知
    set_zone(ctx.writer, "shrimpPond", "")
    assert.equals("虾池 · 可PK区（同队免伤）", badge_text.Text)
    assert.equals(1, #notices)

    -- 未知区 id：配置表查不到，回退成 id 原文；同类区域不重复弹通知
    set_zone(ctx.writer, "nowhereLand", "")
    assert.equals("nowhereLand · 可PK区（同队免伤）", badge_text.Text)
    assert.equals(1, #notices)

    -- 区名不是字符串：同样回退配置表，并触发回到安全区通知
    set_zone(ctx.writer, "fishPond", 123)
    assert.equals("鱼塘 · 安全免伤区", badge_text.Text)
    assert.equals(2, #notices)

    -- 区 id 清空：徽标与文案一起收起
    set_zone(ctx.writer, nil, nil)
    assert.is_false(badge.Visible)
    assert.is_false(badge_text.Visible)
    assert.equals(2, #notices)

    ctx.root:Destroy()
  end)

  it("玩家坐标读不到时不挂邀请气泡，但仍算有候选", function()
    local me = make_player(1, 0, 0, "alive")
    local ghost = {
      UserId = 7,
      GetAttribute = function()
        return "alive"
      end,
    }
    local state = SquadView.invite_state({
      get_players = function()
        return { me, ghost }
      end,
      get_local_player = function()
        return me
      end,
    })
    local ctx = mount({ SquadView.invite_driver_spec(state) }, {
      squad_invite = SquadView.invite_bubble_spec(state),
    }, {})
    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, make_zones())
    ctx.writer:advance_clock(0.05)

    assert.equals(0, #state.rows:now())
    assert.is_nil(child(ctx.root, "SceneNodePartyInvite_7"))
    assert.is_nil(child(ctx.root, "BtnPartyInvite7"))
    ctx.root:Destroy()
  end)

  it("共享对象缺 get_players/get_local_player 时退化为无候选", function()
    local state = SquadView.invite_state({})
    local ctx = mount({ SquadView.invite_driver_spec(state) }, {
      squad_invite = SquadView.invite_bubble_spec(state),
    }, {})
    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, make_zones())
    ctx.writer:advance_clock(0.05)

    assert.equals(0, #state.rows:now())
    ctx.root:Destroy()
  end)
end)
