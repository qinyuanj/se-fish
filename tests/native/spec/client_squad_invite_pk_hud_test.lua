-- 验收条款 9-23、9-24、9-25 客户端玩家侧覆盖（#267）：
--   1. 2 米内邻近玩家场景气泡（SceneNodeSquadInvite_<uid> / BtnSquadInvite<uid>）与点击上行 Invite；
--   2. 超距、入队、满员、濒死/死亡自动卸载，无候选时零 on_frame 扫描；
--   3. SquadHud 下方 BtnSquadLeave 离队按钮与多分辨率零重叠几何核验；
--   4. fishPond 安全免伤区与 Z2~Z7 可PK区 ZonePvpBadge 展示与非初始跨界通知。

local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local Controls = require("client.ui.controls")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local SquadView = require("client.views.squad")
local UnifiedMenuView = require("client.views.unified_menu")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function node_rect(node)
  return Layout.rect(node.Position.x, node.Position.y, node.Size.x, node.Size.y)
end

local function make_player(user_id, x, z, phase, name)
  local attrs = { SurvivalPhase = phase }
  return {
    UserId = user_id,
    Name = name,
    Character = { Position = { x = x, y = 0, z = z } },
    GetAttribute = function(_, key)
      return attrs[key]
    end,
    set_phase = function(_, next_phase)
      attrs.SurvivalPhase = next_phase
    end,
  }
end

local function make_zones()
  return {
    fishPond = { Boundary = { MinX = -50, MaxX = 50, MinZ = -50, MaxZ = 50 } },
    shrimpPond = { Boundary = { MinX = 100, MaxX = 200, MinZ = -50, MaxZ = 50 } },
    crabLake = { Boundary = { MinX = 300, MaxX = 400, MinZ = -50, MaxZ = 50 } },
  }
end

local function snapshot(members, fields)
  local value = { state = "squad", squadId = 9, members = members or {} }
  for key, item in pairs(fields or {}) do
    value[key] = item
  end
  return value
end

local function member(id, name, health, max_health, phase, is_self)
  return {
    userId = id,
    name = name,
    health = health,
    max_health = max_health,
    phase = phase or "alive",
    self = is_self == true,
  }
end

local function mount(options)
  options = options or {}
  local store, writer = ClientStore.new({ initial_now = 100 })
  local root = Eui.node({ Name = "UIRoot" })
  local me = options.me or make_player(1, 0, 0, "alive")
  local players = options.players or { me }
  local invite_state = SquadView.invite_state({
    get_players = options.get_players or function()
      return players
    end,
    get_local_player = function()
      return me
    end,
  })
  local view = RootView.mount(root, store, {
    hud = {
      SquadView.hud_spec(),
      SquadView.invite_driver_spec(invite_state),
    },
    modals = {
      menu = UnifiedMenuView.modal_spec({ invite_state = invite_state }),
    },
    docks = {
      squad_members = SquadView.member_spec(),
      squad_invite = SquadView.invite_bubble_spec(invite_state),
    },
    services = {
      open_modal = function(id, payload) writer:open_modal(id, payload) end,
      close_modal = function(id) writer:close_modal(id) end,
      set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
      clear_red_dot = function(key) writer:clear_red_dot(key) end,
      send_squad = options.send_squad,
      notify = options.notify,
      get_device_resolution = options.get_device_resolution or function()
        return { x = 1920, y = 1080 }
      end,
    },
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
  return {
    store = store,
    writer = writer,
    root = root,
    view = view,
    me = me,
    players = players,
    invite_state = invite_state,
  }
end

describe("客户端 2 米组队邀请气泡、离队按钮与免伤/PK区 HUD（#267）", function()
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

  it("9-24 2 米内出现邀请气泡并发送 Invite，超距/同队/濒死/满员自动卸载", function()
    local sent = {}
    local me = make_player(1, 0, 0, "alive", "自己")
    local near_p = make_player(2, 1.5, 0, "alive", "路人甲")
    local far_p = make_player(3, GameCfg.Squad.InviteRange + 0.5, 0, "alive")
    local downed_p = make_player(4, 1.0, 0, "downed")
    local ctx = mount({
      me = me,
      players = { me, near_p, far_p, downed_p },
      send_squad = function(payload)
        sent[#sent + 1] = payload
      end,
    })

    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, make_zones())
    ctx.writer:advance_clock(0.05)

    local scene_node = child(ctx.root, "SceneNodeSquadInvite_2")
    local invite_btn = child(ctx.root, "BtnSquadInvite2")
    assert.is_not_nil(scene_node)
    assert.is_not_nil(invite_btn)
    assert.equals("", invite_btn.ButtonText)
    local btn_label = invite_btn:FindFirstChild(Controls.BUTTON_LABEL_NAME, false)
    assert.is_not_nil(btn_label)
    assert.equals("邀请组队", btn_label.Text)
    local invite_rows = ctx.invite_state.rows:now()
    assert.equals(1, #invite_rows)
    assert.equals("路人甲", invite_rows[1].name)

    -- 自身、超距、濒死玩家均不挂载邀请气泡
    assert.is_nil(child(ctx.root, "BtnSquadInvite1"))
    assert.is_nil(child(ctx.root, "BtnSquadInvite3"))
    assert.is_nil(child(ctx.root, "BtnSquadInvite4"))

    assert.is_true(Eui.click(invite_btn))
    assert.same({ action = "Invite", targetUserId = 2 }, sent[1])

    -- 目标移出 2 米后自动销毁
    near_p.Character.Position.x = GameCfg.Squad.InviteRange + 0.2
    ctx.writer:advance_clock(0.05)
    assert.is_nil(child(ctx.root, "SceneNodeSquadInvite_2"))
    assert.is_nil(child(ctx.root, "BtnSquadInvite2"))
    assert.is_true(invite_btn.Destroyed)
    assert.equals(0, invite_btn.OnClicked:Count())

    -- 重新走近 2 米内恢复挂载
    near_p.Character.Position.x = 1.2
    ctx.writer:advance_clock(0.05)
    local restored_btn = child(ctx.root, "BtnSquadInvite2")
    assert.is_not_nil(restored_btn)

    -- 目标加入同一小队后不再弹邀请气泡，但远处未入队玩家走近后可邀请
    far_p.Character.Position.x = 1.0
    ctx.writer:ingest_event("SquadState", snapshot({
      member(1, "自己", 300, 300, "alive", true),
      member(2, "队友甲", 300, 300, "alive"),
    }))
    ctx.writer:advance_clock(0.05)
    assert.is_nil(child(ctx.root, "BtnSquadInvite2"))
    assert.is_not_nil(child(ctx.root, "BtnSquadInvite3"))

    -- 小队满 3 人时，即使仍有非同队邻近玩家也不再弹邀请气泡
    local extra_p = make_player(5, 0.8, 0, "alive")
    ctx.players[#ctx.players + 1] = extra_p
    ctx.writer:ingest_event("SquadState", snapshot({
      member(1, "自己", 300, 300, "alive", true),
      member(2, "队友甲", 300, 300, "alive"),
      member(3, "队友乙", 300, 300, "alive"),
    }))
    ctx.writer:advance_clock(0.05)
    assert.is_nil(child(ctx.root, "BtnSquadInvite5"))

    ctx.root:Destroy()
  end)

  it("9-24 场上无非同队候选玩家时零 on_frame 扫描，根 UI 销毁全回收", function()
    local reads = 0
    local me = make_player(1, 0, 0, "alive")
    local ctx = mount({
      me = me,
      get_players = function()
        reads = reads + 1
        return { me }
      end,
    })
    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, make_zones())
    local baseline = reads
    ctx.writer:advance_clock(0.05)
    ctx.writer:advance_clock(0.05)
    assert.equals(baseline, reads)
    ctx.root:Destroy()
  end)

  it("9-23 SquadHud 队友血条常驻右上零重叠，离队按钮迁入统一菜单组队页并发送 Leave", function()
    local sent = {}
    local resolutions = {
      { 1920, 1080 },
      { 1920, 886 },
      { 1280, 720 },
    }
    for _, res in ipairs(resolutions) do
      local w, h = res[1], res[2]
      local ctx = mount({
        send_squad = function(payload)
          sent[#sent + 1] = payload
        end,
        get_device_resolution = function()
          return { x = w, y = h }
        end,
      })

      -- HUD 上不再常驻 BtnSquadLeave
      assert.is_nil(child(ctx.root, "BtnSquadLeave"))

      ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, make_zones())
      ctx.writer:ingest_event("SquadState", snapshot({
        member(1, "自己", 300, 300, "alive", true),
        member(2, "队友甲", 180, 300, "alive"),
      }))

      local squad_hud = child(ctx.root, "SquadHud")
      local zone_badge = child(ctx.root, "ZonePvpBadge")
      assert.is_true(squad_hud.Visible)
      -- 默认安全区（鱼塘）不常驻显示 ZonePvpBadge
      assert.is_false(zone_badge.Visible)
      -- 切入可 PK 区（虾池）后显示警示徽章，检验多分辨率零重叠
      ctx.writer:update_spatial({ x = 150, y = 0, z = 0 }, make_zones())
      assert.is_true(zone_badge.Visible)

      local squad_r = node_rect(squad_hud)
      local badge_r = node_rect(zone_badge)
      local screen_r = Layout.rect(w / 2, h / 2, w, h)
      local main_layout = MainHudLayout.compute({ width = w, height = h, reeling = true })

      assert.is_true(Layout.inside(squad_r, screen_r))
      assert.is_true(Layout.inside(badge_r, screen_r))
      assert.is_false(Layout.overlaps(squad_r, badge_r))

      local forbidden = {
        { name = "HealthBar", rect = main_layout.rects.HealthBar },
        { name = "StatusTopLeft", rect = main_layout.regions.StatusTopLeft.bounds },
        { name = "QuestLeft", rect = main_layout.regions.QuestLeft.bounds },
        { name = "MenuEntry", rect = main_layout.rects.MenuEntry },
        { name = "CenterClear", rect = main_layout.regions.CenterClear.bounds },
      }
      if w >= 1920 then
        forbidden[#forbidden + 1] = { name = "HintTop", rect = main_layout.regions.HintTop.bounds }
      end
      for _, reserved in ipairs(main_layout.reserved) do
        if reserved.name == "WarningKey" or reserved.name == "SystemButtons" then
          forbidden[#forbidden + 1] = { name = reserved.name, rect = reserved.rect }
        end
      end
      for _, other in ipairs(forbidden) do
        assert.is_false(Layout.overlaps(squad_r, other.rect), w .. "x" .. h .. " SquadHud overlaps " .. other.name)
        assert.is_false(Layout.overlaps(badge_r, other.rect), w .. "x" .. h .. " ZonePvpBadge overlaps " .. other.name)
      end
      assert.is_false(
        Layout.overlaps(badge_r, main_layout.regions.HintTop.bounds),
        w .. "x" .. h .. " ZonePvpBadge overlaps HintTop"
      )

      -- 打开统一菜单组队页，BtnSquadLeave 可见并发送 Leave，退队后隐藏并禁用
      ctx.writer:open_modal("squad")
      local leave_btn = child(ctx.root, "BtnSquadLeave")
      assert.is_not_nil(leave_btn)
      assert.is_true(leave_btn.Visible)
      assert.is_true(leave_btn.TouchEnabled)
      assert.equals("", leave_btn.ButtonText)
      assert.equals("退出小队", leave_btn:FindFirstChild(Controls.BUTTON_LABEL_NAME, false).Text)

      local before = #sent
      assert.is_true(Eui.click(leave_btn))
      assert.same({ action = "Leave" }, sent[before + 1])

      ctx.writer:ingest_event("SquadState", { state = "none", members = {} })
      assert.is_false(leave_btn.Visible)
      assert.is_false(leave_btn.TouchEnabled)

      ctx.root:Destroy()
      assert.equals(0, leave_btn.OnClicked:Count())
    end
  end)

  it("9-25 fishPond 与 shrimpPond 切换时 ZonePvpBadge 文案、颜色与边界通知准确触发", function()
    local notices = {}
    local ctx = mount({
      notify = function(text)
        notices[#notices + 1] = text
      end,
    })
    local zones = make_zones()
    local badge = child(ctx.root, "ZonePvpBadge")
    local badge_text = child(ctx.root, "ZonePvpBadgeText")
    assert.is_not_nil(badge)
    assert.is_not_nil(badge_text)
    assert.is_false(badge.TouchEnabled)
    assert.is_false(badge.SwallowTouchEnabled)
    assert.is_false(badge_text.TouchEnabled)
    assert.is_false(badge_text.SwallowTouchEnabled)

    -- 初始 zone_id == nil：隐藏且不误弹边界提示
    assert.is_false(badge.Visible)
    assert.equals(0, #notices)

    -- 首次落地 Z1 鱼塘（安全免伤区）：默认安全区隐藏常驻徽章，非跨界不弹提示
    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, zones)
    assert.is_false(badge.Visible)
    assert.is_false(badge_text.Visible)
    assert.equals("", badge_text.Text)
    assert.equals(0, #notices)

    -- 跨入 Z2 虾池（可 PK 区）：显示警示文案与颜色，触发进入 PK 区通知
    ctx.writer:update_spatial({ x = 150, y = 0, z = 0 }, zones)
    assert.is_true(badge.Visible)
    assert.is_true(badge_text.Visible)
    assert.equals("虾池 · 可PK区（同队免伤）", badge_text.Text)
    assert.equals(1, #notices)
    assert.equals("已进入可PK区：非同队玩家可互相攻击", notices[1])

    -- 在两个 PK 区之间切换（虾池 -> 蟹湖）：更新区名但不重复弹进入 PK 区通知
    ctx.writer:update_spatial({ x = 350, y = 0, z = 0 }, zones)
    assert.is_true(badge.Visible)
    assert.equals("蟹湖 · 可PK区（同队免伤）", badge_text.Text)
    assert.equals(1, #notices)

    -- PK 区内 HUD 隐藏时徽章隐藏，恢复后重新显示且不重弹通知
    ctx.writer:set_hud_visible(false)
    assert.is_false(badge.Visible)
    ctx.writer:set_hud_visible(true)
    assert.is_true(badge.Visible)
    assert.equals(1, #notices)

    -- 回到鱼塘安全免伤区：隐藏常驻徽章，触发回到安全区通知
    ctx.writer:update_spatial({ x = 10, y = 0, z = 0 }, zones)
    assert.is_false(badge.Visible)
    assert.is_false(badge_text.Visible)
    assert.equals("", badge_text.Text)
    assert.equals(2, #notices)
    assert.equals("已回到鱼塘安全免伤区", notices[2])

    ctx.root:Destroy()
  end)
end)
