local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local SquadView = require("client.views.squad")
local Tokens = require("client.ui.tokens")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

local function snapshot(members, fields)
  local value = { state = "squad", squadId = 7, members = members or {} }
  for key, item in pairs(fields or {}) do value[key] = item end
  return value
end

local function member(id, name, health, max_health, phase, is_self)
  return { userId = id, name = name, health = health, max_health = max_health, phase = phase or "alive", self = is_self == true }
end

describe("客户端小队 HUD 与队友抢救气泡（#314）", function()
  Host.use_globals()

  local function mount(options)
    options = options or {}
    local me = options.me or { UserId = 1 }
    local players = options.players or { me }
    local rescue = SquadView.rescue_state({
      get_players = options.get_players or function() return players end,
      get_local_player = function() return me end,
    })
    local env = Host.mount({
      initial_now = 100,
      width = options.width,
      height = options.height,
      hud = { SquadView.hud_spec(), SquadView.rescue_driver_spec(rescue) },
      docks = { squad_members = SquadView.member_spec(), squad_rescue = SquadView.rescue_bubble_spec(rescue) },
      services = {
        send_squad = options.send_squad,
        send_interact = options.send_interact,
        next_seq = options.next_seq,
        notify = options.notify,
      },
    })
    env.me, env.players, env.rescue = me, players, rescue
    return env
  end

  it("9-20 动态投影队友血量行，坏快照不覆盖，退队后零残留", function()
    local ctx = mount()
    assert.is_true(ctx:ingest("SquadState", snapshot({
      member(1, "自己", 300, 300, "alive", true),
      member(2, "甲", 50, 100, "alive"),
      member(3, "乙", 0, 100, "dead"),
    })))
    local squad_hud = ctx:child("SquadHud")
    local hud_cfg = GameCfg.Squad.HUD
    local expected_h = hud_cfg.MaxRows * hud_cfg.RowHeight + (hud_cfg.MaxRows - 1) * hud_cfg.RowGap
    assert.is_true(squad_hud.Visible)
    assert.same({ x = hud_cfg.RowWidth, y = expected_h }, squad_hud.Size)
    assert.equals(1920 - hud_cfg.MarginRight - hud_cfg.RowWidth / 2, squad_hud.Position.x)
    assert.equals(1080 - hud_cfg.MarginTop - expected_h / 2, squad_hud.Position.y)
    local main_layout = MainHudLayout.compute({ width = 1920, height = 1080 })
    assert.equals(1124, (squad_hud.Position.x - squad_hud.Size.x / 2) - (main_layout.rects.HealthBar.x + main_layout.rects.HealthBar.w / 2))
    assert.same({ x = hud_cfg.RowWidth, y = hud_cfg.RowHeight }, ctx:child("SquadMember2").Size)
    assert.same({ x = hud_cfg.BarWidth, y = hud_cfg.BarHeight }, ctx:child("SquadHealthBar2").Size)
    assert.is_nil(ctx:child("SquadMember1"))
    assert.equals("甲", ctx:child("SquadMemberName2").Text)
    assert.equals("50 / 100", ctx:child("SquadHealthText2").Text)
    assert.equals("EUILoadingBar", ctx:child("SquadHealthFill2").Kind)
    assert.equals(50, ctx:child("SquadHealthFill2").Percent)
    assert.equals(Tokens.ASSET.BAR_FILL, ctx:child("SquadHealthFill2").Image)
    assert.equals(0, ctx:child("SquadHealthFill3").Percent)
    assert.is_true(ctx:child("SquadHealthFill3").Size.x > 0 and ctx:child("SquadMember3").Visible)

    local row = ctx:child("SquadMember2")
    assert.is_true(ctx:ingest("SquadState", snapshot({
      member(1, "自己", 300, 300, "alive", true),
      member(2, "甲", 90, 300, "rescuing"),
    })))
    assert.equals(row, ctx:child("SquadMember2"), "同一队员更新不得重建行")
    assert.equals("90 / 300", ctx:child("SquadHealthText2").Text)
    assert.is_nil(ctx:child("SquadMember3"))

    local previous = ctx.store.squad:now()
    assert.is_false(ctx:ingest("SquadState", { state = "squad", members = "bad" }))
    assert.equals(previous, ctx.store.squad:now())
    assert.equals(row, ctx:child("SquadMember2"))

    ctx:ingest("SquadState", { state = "none", members = {} })
    assert.is_false(ctx:child("SquadHud").Visible)
    assert.is_nil(ctx:child("SquadMember2"))
  end)

  it("9-21 邀请文案、十秒倒计时与接受/拒绝上行保持协议", function()
    local sent = {}
    local ctx = mount({ send_squad = function(payload) sent[#sent + 1] = payload end })
    local invite_payload = { state = "none", members = {}, invite = { fromUserId = 2, fromName = "玩家2", expiresInSec = 10, expiresAt = 110 } }
    ctx:ingest("SquadState", invite_payload)
    local invite = ctx:child("SquadInvite")
    assert.is_true(invite.Visible)
    assert.equals("玩家2" .. GameCfg.Squad.HUD.InviteText, ctx:child("SquadInviteText").Text)
    assert.equals("10" .. GameCfg.Squad.HUD.InviteCountdownText, ctx:child("SquadInviteCountdown").Text)
    ctx:advance(3)
    assert.equals("7" .. GameCfg.Squad.HUD.InviteCountdownText, ctx:child("SquadInviteCountdown").Text)
    ctx:ingest("SquadState", invite_payload)
    assert.equals("7" .. GameCfg.Squad.HUD.InviteCountdownText, ctx:child("SquadInviteCountdown").Text)
    assert.is_true(ctx:click("SquadInviteAccept"))
    assert.same({ action = "Accept" }, sent[1])
    assert.is_true(ctx:click("SquadInviteDecline"))
    assert.same({ action = "Decline" }, sent[2])
    ctx:advance(7)
    assert.is_false(invite.Visible)
    ctx:ingest("SquadState", { state = "none", members = {} })
    assert.is_false(ctx:click("SquadInviteAccept"))
    assert.equals(2, #sent)
  end)

  it("9-19/9-22 拒绝原因与恢复/解散通知使用配置文案", function()
    local ctx = mount()
    local hud = GameCfg.Squad.HUD
    for _, case in ipairs({
      { ch = "SquadResult", data = { action = "Invite", ok = false, reason = "too-far" }, text = hud.TooFarText },
      { ch = "SquadState", data = snapshot({ member(1, "自己", 300, 300, "alive", true) }, { notice = "full" }), text = hud.RestoreFullText },
      { ch = "SquadState", data = { state = "none", members = {}, notice = "disbanded" }, text = hud.DisbandText },
      { ch = "SquadState", data = snapshot({ member(1, "自己", 300, 300, "alive", true) }, { notice = "restored" }), text = hud.RestoredText },
    }) do
      ctx:ingest(case.ch, case.data)
      assert.equals(case.text, ctx.notices[#ctx.notices])
    end
  end)

  it("队友濒死按距离建抢救气泡，抢救上行，恢复/死亡/退队/超距对称销毁", function()
    local sent = {}
    local target = { UserId = 2, Character = { Position = { x = 1, y = 0, z = 0 } } }
    local ctx = mount({ send_interact = function(payload) sent[#sent + 1] = payload end, next_seq = function() return 41 end })
    ctx.players[#ctx.players + 1] = target
    ctx:spatial({ x = 0, y = 0, z = 0 })

    local function push_member2(hp, phase)
      ctx:ingest("SquadState", snapshot({ member(1, "自己", 300, 300, "alive", true), member(2, "甲", hp, 300, phase) }))
    end

    push_member2(1, "downed")
    ctx:advance(0.05)
    local button = ctx:child("BtnSquadRescue2")
    assert.equals(GameCfg.Rescue.PromptText, ctx:btn_text(button))
    assert.is_true(Eui.click(button))
    assert.same({ target = GameCfg.Rescue.Target, action = GameCfg.Rescue.Action, targetUserId = 2, seq = 41 }, sent[1])

    push_member2(1, "rescuing")
    ctx:advance(0.05)
    assert.equals(button, ctx:child("BtnSquadRescue2"), "濒死到抢救中不得重建同一气泡")
    push_member2(30, "alive")
    assert.is_nil(ctx:child("BtnSquadRescue2"))

    push_member2(1, "downed")
    ctx:advance(0.05)
    assert.is_not_nil(ctx:child("BtnSquadRescue2"))
    target.Character.Position.x = GameCfg.Rescue.Range + 1
    ctx:advance(0.05)
    assert.is_nil(ctx:child("BtnSquadRescue2"))
    target.Character.Position.x = 1
    ctx:advance(0.05)
    assert.is_not_nil(ctx:child("BtnSquadRescue2"))
    ctx:ingest("SquadState", { state = "none", members = {} })
    assert.is_nil(ctx:child("BtnSquadRescue2"))

    push_member2(0, "dead")
    ctx:advance(0.05)
    assert.is_nil(ctx:child("BtnSquadRescue2"))
  end)

  it("根 UI 销毁后行动节点、气泡与点击连接全部回收", function()
    local target = { UserId = 2, Character = { Position = { x = 1, y = 0, z = 0 } } }
    local ctx = mount({ players = { { UserId = 1 }, target } })
    ctx:spatial({ x = 0, y = 0, z = 0 })
    ctx:ingest("SquadState", snapshot(
      { member(1, "自己", 300, 300, "alive", true), member(2, "甲", 1, 300, "downed") },
      { invite = { fromUserId = 3, fromName = "玩家3", expiresInSec = 10, expiresAt = 110 } }
    ))
    ctx:advance(0.05)
    local row, accept, rescue = ctx:child("SquadMember2"), ctx:child("SquadInviteAccept"), ctx:child("BtnSquadRescue2")
    ctx.root:Destroy()
    ctx:assert_cleaned({ row, rescue }, false, "根 UI 销毁")
    assert.equals(0, accept.OnClicked:Count())
  end)

  it("队友全员存活时零 on_frame 扫描，且分辨率通过 get_device_resolution 注入", function()
    local reads = 0
    local me = { UserId = 1 }
    local teammate = { UserId = 2, Character = { Position = { x = 1, y = 0, z = 0 } } }
    local ctx = mount({
      width = 1280, height = 720, me = me,
      get_players = function() reads = reads + 1 return { me, teammate } end,
    })
    local squad_hud = ctx:child("SquadHud")
    assert.is_true(squad_hud.Position.x - squad_hud.Size.x / 2 >= 0 and squad_hud.Position.x + squad_hud.Size.x / 2 <= 1280)
    assert.is_true(squad_hud.Position.y - squad_hud.Size.y / 2 >= 0 and squad_hud.Position.y + squad_hud.Size.y / 2 <= 720)

    ctx:spatial({ x = 0, y = 0, z = 0 })
    ctx:ingest("SquadState", snapshot({ member(1, "自己", 300, 300, "alive", true), member(2, "甲", 100, 100, "alive") }))
    local baseline = reads
    ctx:advance(0.05)
    ctx:advance(0.05)
    assert.equals(baseline, reads)
    ctx.root:Destroy()
  end)
end)
