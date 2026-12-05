-- 第 4 节 钓鱼系统（抛竿、扣饵、上钩提示、收线与上岸）黑盒行为断言。
-- 覆盖条款：4-01, 4-02, 4-03, 4-04, 4-05, 4-08, 4-09, 4-10, 4-12, 4-27。

local GameCfg = require("common.rules.game_cfg")
local Host = require("tests.support.fishing_host")
local ReelViewHost = require("tests.support.reel_view_host")
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")
local ReelOverlayView = require("client.views.reel_overlay")
local SpokeClock = require("common.rules.spoke_clock")

local WORM = GameCfg.Items.Id.Worm

local function bait_count(data, id)
  return (data.data.Bait and data.data.Bait[id]) or 0
end

local function mount_hook_hud()
  local clock = SpokeClock.new(100)
  local store, writer = ClientStore.new({ clock = clock })
  local root = Eui.node({ Name = "UIRoot" })
  local nodes, sent_reel, closed_reel = {}, {}, {}
  local reel_coord = {}

  local function create_node(kind, props)
    props = props or {}
    local node = Eui.node({
      Name = props.Name,
      Kind = kind,
      Parent = props.Parent,
      Visible = props.Visible,
      Text = props.Text or props.ButtonText or "",
      Position = props.Position,
      Size = props.Size,
      TouchEnabled = props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
      SwallowTouchEnabled = props.SwallowTouchEnabled,
    })
    if kind == "EUIButton" then
      node.OnTouchBegan = Eui.Signal()
      node.OnTouchEnded = Eui.Signal()
    end
    for k, v in pairs(props) do
      if k ~= "Parent" and k ~= "Name" then node[k] = v end
    end
    if node.Name then nodes[node.Name] = node end
    return node
  end

  local view = RootView.mount(root, store, {
    ui_coord = { reel = reel_coord },
    services = {
      now = function() return clock.now() end,
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
      send_reel = function(payload) sent_reel[#sent_reel + 1] = payload end,
      send_close = function(payload) closed_reel[#closed_reel + 1] = payload end,
    },
    create_node = create_node,
    hud = {
      MainHudActionButtonsView.spec({
        get_resolution = function() return { x = 1920, y = 1080 } end,
        on_reel_click = function(session_id)
          if reel_coord.click then reel_coord.click(session_id) end
        end,
      }),
    },
    overlays = { reel = ReelOverlayView.spec() },
  })
  assert.is_nil(view.root.fault)
  return {
    clock = clock,
    store = store,
    writer = writer,
    root = root,
    view = view,
    nodes = nodes,
    sent_reel = sent_reel,
    closed_reel = closed_reel,
    reel_coord = reel_coord,
  }
end

describe("第 4 节 钓鱼系统：抛竿、上钩与收线黑盒断言", function()
  local env
  local saved_vector2, saved_color

  before_each(function()
    saved_vector2, saved_color = rawget(_G, "Vector2"), rawget(_G, "Color")
  end)

  after_each(function()
    if env then
      if env.dispose then env:dispose() elseif env.view then env.view:dispose() end
      env = nil
    end
    _G.Vector2, _G.Color = saved_vector2, saved_color
  end)

  it("4-01 抛竿落点不在可钓水域时服务端拒绝、不扣鱼饵并保持可抛竿 idle 态", function()
    env = Host.new({ position = { x = 9999, y = 2, z = 9999 }, bait_count = 3 })
    local before = bait_count(env.data, WORM)
    assert.is_true(before >= 3)

    env:cast()
    local state = env:last_state()
    assert.are.equal("idle", state.phase)
    assert.is_table(state.result)
    assert.are.equal("invalidLanding", state.result.reason)
    assert.are.equal(before, bait_count(env.data, WORM))
    assert.are.equal(0, env:alive_units("CastLine_"))

    -- 移动到水边有效落点后立即可以再次抛竿
    env.player.Character.Position = { x = -11.75, y = 2, z = -20 }
    env:cast()
    assert.are.equal("cast", env:last_state().phase)
    assert.are.equal(before - 1, bait_count(env.data, WORM))
  end)

  it("4-02 有效落水扣一次鱼饵，上钩与收线多次点击过程不再扣饵", function()
    env = Host.new({ bait_count = 4 })
    local before = bait_count(env.data, WORM)
    assert.is_true(before >= 4)

    env:cast()
    assert.are.equal("cast", env:last_state().phase)
    assert.are.equal(before - 1, bait_count(env.data, WORM))

    env:hook()
    local state = env:last_state()
    assert.are.equal("hooked", state.phase)
    assert.are.equal(before - 1, bait_count(env.data, WORM))

    local session = state.reelSession
    for q = 1, 5 do
      env:click(session, 2, q)
    end
    assert.are.equal("landed", env:last_state().phase)
    assert.are.equal(before - 1, bait_count(env.data, WORM))
  end)

  it("4-03 有效落水后约 3 秒由服务端按配置抽鱼并下发上钩结果", function()
    assert.are.equal(3, GameCfg.Casting.HookDelaySec)
    env = Host.new({ bait_count = 2 })
    env:cast()
    assert.are.equal("cast", env:last_state().phase)

    -- 2.9 秒时尚未上钩
    env:advance(2.9)
    assert.are.equal("cast", env:last_state().phase)

    -- 达到 3 秒后服务端抽出配置内的鱼并切入 hooked
    env:advance(0.15)
    local state = env:last_state()
    assert.are.equal("hooked", state.phase)
    assert.is_string(state.fishId)
    assert.is_table(GameCfg.Fish[state.fishId])
    assert.is_string(state.reelSession)
  end)

  it("4-04 抽取未抽到鱼时本次钓鱼结束、提示 noFish 且已扣鱼饵不返还", function()
    local empty_snapshot = require("tests.support.zone_fixtures").snapshot(GameCfg)
    empty_snapshot.Casting = { ["fishPond.water"] = {}, WaterCircle2 = {} }
    env = Host.new({ zone_snapshot = empty_snapshot, bait_count = 2 })
    local before = bait_count(env.data, WORM)
    assert.is_true(before >= 2)

    env:cast()
    assert.are.equal("cast", env:last_state().phase)
    assert.are.equal(before - 1, bait_count(env.data, WORM))

    env:hook()
    local state = env:last_state()
    assert.are.equal("idle", state.phase)
    assert.is_table(state.result)
    assert.are.equal("noFish", state.result.reason)
    assert.are.equal(before - 1, bait_count(env.data, WORM))
    assert.are.equal(0, env:alive_units("CastLine_"))
  end)

  it("4-05 上钩时给出文字提示、收线按钮呼吸高亮且配置了提示音", function()
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(r, g, b, a) return { r, g, b, a } end }
    env = mount_hook_hud()

    env.writer:ingest_event("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    env.writer:ingest_event("ReelState", { action = "started", session = "s1", progress = 50 })

    -- 文字提示
    local hint = env.root:FindFirstChild("HookHint", true)
    assert.is_not_nil(hint)
    assert.are.equal(GameCfg.HookAlert.Text, hint.Text)

    -- 收线按钮文案与呼吸高亮随帧变化
    local btn = env.nodes.ItemAction2
    assert.are.equal("点击收线", env.nodes.BtnItemActionLabel.Text)
    local c0 = btn.ButtonNormalColor
    local quarter = GameCfg.HookAlert.BreathPeriodSec / 4
    env.writer:step_clock(quarter, 100 + quarter)
    local c1 = btn.ButtonNormalColor
    assert.is_not.same(c0, c1)

    -- 提示音配置有效
    assert.is_string(GameCfg.HookAlert.Sound)
    assert.is_true(#GameCfg.HookAlert.Sound > 0)
    assert.is_true((GameCfg.HookAlert.Volume or 0) > 0)
  end)

  it("4-08 普通鱼与首领鱼共用同一套收线难度（均 50% 起步、每秒 -5%、每击 +5%）", function()
    -- 普通鱼（蚯蚓钓出）
    local normal_env = Host.new({ bait = WORM, bait_count = 2 })
    normal_env:cast()
    normal_env:hook()
    local normal_session = normal_env:last_state().reelSession
    assert.are.equal(50, normal_env:reel_replies()[1].progress)
    normal_env:advance(1)
    assert.are.equal(45, normal_env:reel_replies()[#normal_env:reel_replies()].progress)
    normal_env:click(normal_session, 1, 1)
    assert.are.equal(50, normal_env:reel_replies()[#normal_env:reel_replies()].progress)
    normal_env:dispose()

    -- 首领鱼（核废料桶钓出哥斯拉）
    env = Host.new({ bait = "item126", bait_count = 1 })
    env:cast()
    env:hook()
    local boss_state = env:last_state()
    assert.are.equal("fish56Boss", boss_state.fishId)
    assert.are.equal(50, env:reel_replies()[1].progress)
    env:advance(1)
    assert.are.equal(45, env:reel_replies()[#env:reel_replies()].progress)
    env:click(boss_state.reelSession, 1, 1)
    assert.are.equal(50, env:reel_replies()[#env:reel_replies()].progress)
  end)

  it("4-09 收线进度条本身不可点击，只有收线按钮能推进进度", function()
    env = ReelViewHost.new()
    env:hook("s1", 1)

    local bar = env:child("ReelBar")
    local panel = env:child("ReelPanel")
    assert.is_not_nil(bar)
    assert.is_false(bar.TouchEnabled == true)
    -- 面板吞噬点击，避免点击进度条穿透到全屏触发收线
    assert.is_true(panel.SwallowTouchEnabled == true)
    assert.is_false(Eui.click(bar))
    env.clock:advance(0.1)
    assert.are.equal(0, #env.sent)
    assert.near(49.5, bar.Percent, 0.05)

    -- 通过收线按钮回调推进进度并上报
    assert.is_true(env.reel.click("s1"))
    env.clock:advance(0.1)
    assert.are.equal(1, #env.sent)
    assert.are.same({ s = "s1", n = 1, q = 1 }, env.sent[1])
    assert.is_true(bar.Percent > 53)
  end)

  it("4-10 收线中被商店、背包、图鉴遮挡时进度照常下降，关闭界面不触发脱钩", function()
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(r, g, b, a) return { r, g, b, a } end }
    env = mount_hook_hud()

    env.writer:ingest_event("CastState", { phase = "hooked", reelSession = "s1", castId = 1 })
    env.writer:ingest_event("ReelState", { action = "started", session = "s1", progress = 50 })

    -- 依次打开并关闭商店、背包、图鉴模态，期间推进时间
    for _, modal_name in ipairs({ "shop", "menu", "compendium" }) do
      env.writer:open_modal(modal_name)
      env.clock:advance(1)
      env.writer:close_modal(modal_name)
    end

    -- 关闭界面未发送 CloseReel 脱钩请求，收线会话仍活跃且进度按每秒 5% 正常衰减
    assert.are.equal(0, #env.closed_reel)
    assert.is_true(env.reel_coord.active("s1"))
    assert.near(35, env.reel_coord.progress(), 0.5)
  end)

  it("4-12 进度到 100% 播放上岸动作、生成上岸活鱼，且客户端举鱼态操作按钮变为「放下」", function()
    env = Host.new({ bait_count = 2 })
    env:cast()
    env:hook()
    local state = env:last_state()
    local before_tracks = #env.player.Character.played_tracks

    env:click(state.reelSession, 10, 1)
    assert.are.equal("landed", env:last_state().phase)
    -- 播放了上岸动作
    assert.is_true(#env.player.Character.played_tracks > before_tracks)
    local last_track = env.player.Character.played_tracks[#env.player.Character.played_tracks]
    assert.are.equal(GameCfg.Casting.LandedAnimation, last_track.anim)
    -- 生成了上岸活鱼
    assert.are.equal(1, env:alive_units("LandedFish_"))
    env:dispose()
    env = nil

    -- 客户端进入举鱼态（holding 非空）后主动作按钮变为「放下」
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(r, g, b, a) return { r, g, b, a } end }
    env = mount_hook_hud()
    env.writer:ingest_event("CastState", { phase = "idle", holding = { fishId = GameCfg.Items.Id.Tilapia } })
    assert.is_true(env.nodes.ItemAction2.Visible)
    assert.is_true(env.nodes.ItemAction2.TouchEnabled)
    assert.are.equal("放下", env.nodes.BtnItemActionLabel.Text)
  end)

  it("4-27 同一玩家同时只能有一次进行中的抛竿，重复抛竿被拒绝且不产生第二条鱼", function()
    env = Host.new({ bait_count = 3 })
    local before = bait_count(env.data, WORM)
    env:cast()
    local first = env:last_state()
    assert.are.equal("cast", first.phase)
    local first_id = first.castId
    assert.are.equal(before - 1, bait_count(env.data, WORM))
    assert.are.equal(1, env:alive_units("CastLine_"))

    -- 抛竿进行中再次抛竿：被拒绝（alreadyCasting），不扣第二次饵、不改 castId、不建第二条钓线
    env:cast()
    local dup = env:last_state()
    assert.are.equal("cast", dup.phase)
    assert.are.equal(first_id, dup.castId)
    assert.is_table(dup.result)
    assert.are.equal("alreadyCasting", dup.result.reason)
    assert.are.equal(before - 1, bait_count(env.data, WORM))
    assert.are.equal(1, env:alive_units("CastLine_"))

    -- 上钩后收线上岸只产生一条活鱼
    env:hook()
    env:click(env:last_state().reelSession, 10, 1)
    assert.are.equal(1, env:alive_units("LandedFish_"))
  end)
end)
