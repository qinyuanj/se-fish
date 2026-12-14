-- 验收条款 9-23、9-24、9-25 客户端玩家侧覆盖（#267）：
--   1. 2 米内邻近玩家场景气泡（SceneNodeSquadInvite_<uid> / BtnSquadInvite<uid>）与点击上行 Invite；
--   2. 超距、入队、满员、濒死/死亡自动卸载，无候选时零 on_frame 扫描；
--   3. SquadHud 下方 BtnSquadLeave 离队按钮与多分辨率零重叠几何核验；
--   4. fishPond 安全免伤区与 Z2~Z7 可PK区 ZonePvpBadge 展示与非初始跨界通知。

local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local SquadView = require("client.views.squad")
local UnifiedMenuView = require("client.views.unified_menu")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

local function make_player(user_id, x, z, phase, name)
  local attrs = { SurvivalPhase = phase }
  return {
    UserId = user_id, Name = name,
    Character = { Position = { x = x, y = 0, z = z } },
    GetAttribute = function(_, key) return attrs[key] end,
    set_phase = function(_, next_phase) attrs.SurvivalPhase = next_phase end,
  }
end

local ZONES = {
  fishPond = { Boundary = { MinX = -50, MaxX = 50, MinZ = -50, MaxZ = 50 } },
  shrimpPond = { Boundary = { MinX = 100, MaxX = 200, MinZ = -50, MaxZ = 50 } },
  crabLake = { Boundary = { MinX = 300, MaxX = 400, MinZ = -50, MaxZ = 50 } },
}

local function member(id, name, health, max_health, phase, is_self)
  return { userId = id, name = name, health = health, max_health = max_health, phase = phase or "alive", self = is_self == true }
end

local function snapshot(members)
  return { state = "squad", squadId = 9, members = members or {} }
end

describe("客户端 2 米组队邀请气泡、离队按钮与免伤/PK区 HUD（#267）", function()
  Host.use_globals({ color_mode = "rgba" })

  local function mount(options)
    options = options or {}
    local me = options.me or make_player(1, 0, 0, "alive")
    local players = options.players or { me }
    local invite_state = SquadView.invite_state({
      get_players = options.get_players or function() return players end,
      get_local_player = function() return me end,
    })
    local env = Host.mount({
      initial_now = 100,
      width = options.width,
      height = options.height,
      hud = { SquadView.hud_spec(), SquadView.invite_driver_spec(invite_state) },
      modals = { menu = UnifiedMenuView.modal_spec({ invite_state = invite_state }) },
      docks = { squad_members = SquadView.member_spec(), squad_invite = SquadView.invite_bubble_spec(invite_state) },
      services = { send_squad = options.send_squad, notify = options.notify },
    })
    env.me, env.players, env.invite_state = me, players, invite_state
    return env
  end

  it("9-24 2 米内出现邀请气泡并发送 Invite，超距/同队/濒死/满员自动卸载", function()
    local sent = {}
    local me = make_player(1, 0, 0, "alive", "自己")
    local near_p = make_player(2, 1.5, 0, "alive", "路人甲")
    local far_p = make_player(3, GameCfg.Squad.InviteRange + 0.5, 0, "alive")
    local downed_p = make_player(4, 1.0, 0, "downed")
    local ctx = mount({
      me = me, players = { me, near_p, far_p, downed_p },
      send_squad = function(payload) sent[#sent + 1] = payload end,
    })

    ctx:spatial({ x = 0, y = 0, z = 0 }, ZONES)
    ctx:advance(0.05)

    local invite_btn = ctx:child("BtnSquadInvite2")
    assert.is_not_nil(ctx:child("SceneNodeSquadInvite_2"))
    assert.equals("邀请组队", ctx:btn_text(invite_btn))
    local invite_rows = ctx.invite_state.rows:now()
    assert.equals(1, #invite_rows)
    assert.equals("路人甲", invite_rows[1].name)

    for _, uid in ipairs({ 1, 3, 4 }) do assert.is_nil(ctx:child("BtnSquadInvite" .. uid)) end
    assert.is_true(Eui.click(invite_btn))
    assert.same({ action = "Invite", targetUserId = 2 }, sent[1])

    -- 目标移出 2 米后自动销毁，重新走近恢复
    near_p.Character.Position.x = GameCfg.Squad.InviteRange + 0.2
    ctx:advance(0.05)
    assert.is_nil(ctx:child("SceneNodeSquadInvite_2"))
    assert.is_nil(ctx:child("BtnSquadInvite2"))
    ctx:assert_cleaned({ invite_btn }, false, "超距销毁")

    near_p.Character.Position.x = 1.2
    ctx:advance(0.05)
    assert.is_not_nil(ctx:child("BtnSquadInvite2"))

    -- 同队不再弹，远处未入队走近可弹；满 3 人不再弹
    far_p.Character.Position.x = 1.0
    ctx:ingest("SquadState", snapshot({ member(1, "自己", 300, 300, "alive", true), member(2, "队友甲", 300, 300, "alive") }))
    ctx:advance(0.05)
    assert.is_nil(ctx:child("BtnSquadInvite2"))
    assert.is_not_nil(ctx:child("BtnSquadInvite3"))

    ctx.players[#ctx.players + 1] = make_player(5, 0.8, 0, "alive")
    ctx:ingest("SquadState", snapshot({
      member(1, "自己", 300, 300, "alive", true),
      member(2, "队友甲", 300, 300, "alive"),
      member(3, "队友乙", 300, 300, "alive"),
    }))
    ctx:advance(0.05)
    assert.is_nil(ctx:child("BtnSquadInvite5"))
    ctx.root:Destroy()
  end)

  it("9-24 场上无非同队候选玩家时零 on_frame 扫描，根 UI 销毁全回收", function()
    local reads = 0
    local me = make_player(1, 0, 0, "alive")
    local ctx = mount({ me = me, get_players = function() reads = reads + 1 return { me } end })
    ctx:spatial({ x = 0, y = 0, z = 0 }, ZONES)
    local baseline = reads
    ctx:advance(0.05)
    ctx:advance(0.05)
    assert.equals(baseline, reads)
    ctx.root:Destroy()
  end)

  it("9-23 SquadHud 队友血条常驻右上零重叠，离队按钮迁入统一菜单组队页并发送 Leave", function()
    local sent = {}
    for _, res in ipairs({ { 1920, 1080 }, { 1920, 886 }, { 1280, 720 } }) do
      local w, h = res[1], res[2]
      local ctx = mount({ width = w, height = h, send_squad = function(payload) sent[#sent + 1] = payload end })

      assert.is_nil(ctx:child("BtnSquadLeave"))
      ctx:spatial({ x = 0, y = 0, z = 0 }, ZONES)
      ctx:ingest("SquadState", snapshot({ member(1, "自己", 300, 300, "alive", true), member(2, "队友甲", 180, 300, "alive") }))

      local squad_hud, zone_badge = ctx:child("SquadHud"), ctx:child("ZonePvpBadge")
      assert.is_true(squad_hud.Visible)
      assert.is_false(zone_badge.Visible)
      ctx:spatial({ x = 150, y = 0, z = 0 }, ZONES)
      assert.is_true(zone_badge.Visible)

      local squad_r, badge_r = Host.rect_of(squad_hud), Host.rect_of(zone_badge)
      local screen_r = Layout.rect(w / 2, h / 2, w, h)
      local main_layout = MainHudLayout.compute({ width = w, height = h, reeling = true })
      assert.is_true(Layout.inside(squad_r, screen_r) and Layout.inside(badge_r, screen_r))
      assert.is_false(Layout.overlaps(squad_r, badge_r))

      local forbidden = {
        { name = "HealthBar", rect = main_layout.rects.HealthBar },
        { name = "StatusTopLeft", rect = main_layout.regions.StatusTopLeft.bounds },
        { name = "QuestLeft", rect = main_layout.regions.QuestLeft.bounds },
        { name = "MenuEntry", rect = main_layout.rects.MenuEntry },
        { name = "CenterClear", rect = main_layout.regions.CenterClear.bounds },
      }
      if w >= 1920 then forbidden[#forbidden + 1] = { name = "HintTop", rect = main_layout.regions.HintTop.bounds } end
      for _, reserved in ipairs(main_layout.reserved) do
        if reserved.name == "WarningKey" or reserved.name == "SystemButtons" then
          forbidden[#forbidden + 1] = { name = reserved.name, rect = reserved.rect }
        end
      end
      for _, other in ipairs(forbidden) do
        assert.is_false(Layout.overlaps(squad_r, other.rect), w .. "x" .. h .. " SquadHud overlaps " .. other.name)
        assert.is_false(Layout.overlaps(badge_r, other.rect), w .. "x" .. h .. " ZonePvpBadge overlaps " .. other.name)
      end
      assert.is_false(Layout.overlaps(badge_r, main_layout.regions.HintTop.bounds), w .. "x" .. h .. " ZonePvpBadge overlaps HintTop")

      ctx.writer:open_modal("squad")
      local leave_btn = ctx:child("BtnSquadLeave")
      assert.is_true(leave_btn.Visible and leave_btn.TouchEnabled)
      assert.equals("退出小队", ctx:btn_text(leave_btn))

      local before = #sent
      assert.is_true(Eui.click(leave_btn))
      assert.same({ action = "Leave" }, sent[before + 1])

      ctx:ingest("SquadState", { state = "none", members = {} })
      assert.is_false(leave_btn.Visible or leave_btn.TouchEnabled)
      ctx.root:Destroy()
      assert.equals(0, leave_btn.OnClicked:Count())
    end
  end)

  it("9-25 fishPond 与 shrimpPond 切换时 ZonePvpBadge 文案、颜色与边界通知准确触发", function()
    local ctx = mount({})
    local badge, badge_text = ctx:child("ZonePvpBadge"), ctx:child("ZonePvpBadgeText")
    assert.is_false(badge.TouchEnabled or badge.SwallowTouchEnabled or badge_text.TouchEnabled or badge_text.SwallowTouchEnabled)
    assert.is_false(badge.Visible)
    assert.equals(0, #ctx.notices)

    ctx:spatial({ x = 0, y = 0, z = 0 }, ZONES)
    assert.is_false(badge.Visible or badge_text.Visible)
    assert.equals("", badge_text.Text)
    assert.equals(0, #ctx.notices)

    ctx:spatial({ x = 150, y = 0, z = 0 }, ZONES)
    assert.is_true(badge.Visible and badge_text.Visible)
    assert.equals("虾池 · 可PK区（同队免伤）", badge_text.Text)
    assert.same({ "已进入可PK区：非同队玩家可互相攻击" }, ctx.notices)

    ctx:spatial({ x = 350, y = 0, z = 0 }, ZONES)
    assert.is_true(badge.Visible)
    assert.equals("蟹湖 · 可PK区（同队免伤）", badge_text.Text)
    assert.equals(1, #ctx.notices)

    ctx.writer:set_hud_visible(false)
    assert.is_false(badge.Visible)
    ctx.writer:set_hud_visible(true)
    assert.is_true(badge.Visible)
    assert.equals(1, #ctx.notices)

    ctx:spatial({ x = 10, y = 0, z = 0 }, ZONES)
    assert.is_false(badge.Visible or badge_text.Visible)
    assert.equals("", badge_text.Text)
    assert.equals(2, #ctx.notices)
    assert.equals("已回到鱼塘安全免伤区", ctx.notices[2])
    ctx.root:Destroy()
  end)
end)
