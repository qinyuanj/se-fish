local GameCfg = require("common.rules.game_cfg")
local Tokens = require("client.ui.tokens")
local GrillView = require("client.views.grill")
local ReelOverlayView = require("client.views.reel_overlay")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

describe("客户端烧烤视图宿主入口（#310）", function()
  Host.use_globals()
  local arbiter

  before_each(function()
    arbiter = InteractPromptArbiter.new(nil, {
      snapshot = { ready = true, AnchorPositions = { [GameCfg.Grill.Points[1].AnchorName] = { x = 10, y = 0, z = 10 } } },
    })
  end)

  after_each(function() arbiter = nil end)

  local function mount(opts)
    opts = opts or {}
    local sent, shared = {}, GrillView.new_shared()
    return Host.mount({
      initial_now = 1000,
      sent = sent,
      ui_coord = { interact_arbiter = opts.arbiter },
      hud = { GrillView.spec({ shared = shared }) },
      overlays = opts.with_reel and { reel = ReelOverlayView.spec() } or nil,
      docks = opts.anchors and { grill = GrillView.bubble_spec({ shared = shared, anchors = opts.anchors }) } or nil,
      services = {
        send_grill = function(payload) sent[#sent + 1] = payload end,
        send_reel = function() end,
        send_close = function() end,
      },
    })
  end

  it("烤制中显示两位小数倍率、最佳出锅金色高亮段且原地刷新，取出携带正整数 seq，结束后零残留", function()
    local env = mount()
    assert.is_nil(env:child("GrillPanel"))

    env:ingest("GrillState", { state = "cooking", itemId = "carp", mult = 1.5, startedAt = 1000 })
    local panel, rate, time = env:child("GrillPanel"), env:child("GrillRate"), env:child("GrillTime")
    local progress, sweet_spot = env:child("GrillProgress"), env:child("GrillSweetSpot")
    assert.is_true(panel.Visible and panel.Size.x > 0 and panel.Size.y > 0)
    assert.equals("EUILoadingBar", progress.Kind)
    assert.equals(Tokens.ASSET.BLOCK, sweet_spot.Image)
    assert.same(Tokens.COLOR.GOLD, sweet_spot.Color)
    assert.is_false(sweet_spot.TouchEnabled or sweet_spot.SwallowTouchEnabled)
    assert.is_true(sweet_spot.Size.x >= 12)
    assert.equals("倍率 1.00", rate.Text)
    assert.equals("已烤 0.00 秒", time.Text)

    env:advance(1)
    assert.equals(panel, env:child("GrillPanel"))
    assert.equals("倍率 1.25", rate.Text)
    assert.equals("已烤 1.00 秒", time.Text)
    assert.is_true(progress.Percent > 0)

    local takeout = env:child("GrillTakeout")
    assert.equals(GameCfg.Grill.TakeoutText, env:btn_text(takeout))
    assert.is_true(Eui.click(takeout))
    assert.same({ action = "Takeout", seq = 1 }, env.sent[#env.sent])
    assert.is_true(Eui.click(takeout))
    assert.same({ action = "Takeout", seq = 2 }, env.sent[#env.sent])

    env:ingest("GrillState", { state = "burnt" })
    assert.is_nil(env:child("GrillPanel"))
    assert.equals(0, takeout.OnClicked:Count())

    env:ingest("GrillState", { state = "cooking", itemId = "carp", startedAt = 1001 })
    panel, takeout = env:child("GrillPanel"), env:child("GrillTakeout")
    assert.is_not_nil(panel)
    env.root:Destroy()
    env:assert_cleaned({ panel, takeout }, false, "根销毁")
    env:ingest("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })
    assert.is_nil(env:child("GrillPanel"))
  end)

  it("场景气泡触发投入、信物内联确认条（烤/算了）、关闭重开与 GrillResult 提示", function()
    local env = mount({
      arbiter = arbiter,
      anchors = { { index = 1, name = GameCfg.Grill.Points[1].AnchorName, position = { x = 10, y = 0, z = 10 } } },
    })
    env:spatial({ x = 50, y = 0, z = 50 })
    assert.is_nil(env:child("BtnGrill1"))

    env:spatial({ x = 10, y = 0, z = 10 })
    local bubble = env:child("BtnGrill1")
    assert.equals("烧烤架 · 烧烤", env:btn_text(bubble))
    assert.is_true(Eui.click(bubble))
    assert.same({ action = "Start", seq = 1 }, env.sent[#env.sent])

    -- 信物警告：点「算了」关闭不发 confirm；再触发点「烤」发 confirm=true
    env:ingest("GrillResult", { ok = false, reason = "token-warn" })
    assert.is_not_nil(env:child("GrillPanel"))
    assert.is_true(env:child("GrillTokenConfirmText").Visible)
    assert.equals("这是信物，确定要烤吗？", env:child("GrillTokenConfirmText").Text)
    assert.equals("烤", env:btn_text("GrillTokenConfirmYes"))
    assert.equals("算了", env:btn_text("GrillTokenConfirmNo"))
    assert.is_true(env:click("GrillTokenConfirmNo"))
    assert.is_nil(env:child("GrillPanel"))
    assert.equals(1, #env.sent)

    env:ingest("GrillResult", { ok = false, reason = "token-warn" })
    assert.is_true(env:click("GrillTokenConfirmYes"))
    assert.same({ action = "Start", seq = 2, confirm = true }, env.sent[#env.sent])
    assert.is_nil(env:child("GrillPanel"))

    env:ingest("GrillState", { state = "cooking", itemId = "carp", startedAt = 1002 })
    assert.is_false(env:child("GrillTokenConfirmText").Visible)
    assert.is_true(env:click("GrillClose"))
    assert.is_nil(env:child("GrillPanel"))
    assert.is_true(Eui.click(bubble))
    assert.same({ action = "Query", seq = 3 }, env.sent[#env.sent])
    assert.is_not_nil(env:child("GrillPanel"))

    env:ingest("GrillResult", { ok = true, action = "Takeout", itemId = "carp", rate = 1.5 })
    assert.matches("1.50", env.notices[#env.notices], 1, true)
    for _, step in ipairs({
      { reason = "no-fish", text = GameCfg.Grill.NoFishText },
      { reason = "full", text = GameCfg.Grill.FullText },
    }) do
      env:ingest("GrillResult", { ok = false, reason = step.reason })
      assert.equals(step.text, env.notices[#env.notices])
    end

    env:spatial({ x = 50, y = 0, z = 50 })
    assert.is_nil(env:child("BtnGrill1"))
    assert.equals(0, bubble.OnClicked:Count())
    env.root:Destroy()
  end)

  it("GrillPanel 与 ReelPanel 互斥：收线进行中隐藏烧烤面板，结束收线后恢复显示", function()
    local env = mount({ with_reel = true })
    env:ingest("GrillState", { state = "cooking", itemId = "carp", startedAt = 1000 })
    assert.is_not_nil(env:child("GrillPanel"))
    assert.is_nil(env:child("ReelPanel"))

    env:ingest("CastState", { phase = "hooked", reelSession = "reel-1", castId = 1 })
    assert.is_not_nil(env:child("ReelPanel"))
    assert.is_nil(env:child("GrillPanel"))

    assert.is_true(env:click("BtnReelClose"))
    assert.is_nil(env:child("ReelPanel"))
    assert.is_not_nil(env:child("GrillPanel"))

    env:ingest("CastState", { phase = "hooked", reelSession = "reel-2", castId = 2 })
    assert.is_not_nil(env:child("ReelPanel"))
    assert.is_nil(env:child("GrillPanel"))

    env:ingest("CastState", { phase = "idle" })
    assert.is_nil(env:child("ReelPanel"))
    assert.is_not_nil(env:child("GrillPanel"))
    env.root:Destroy()
  end)

  it("烤糊提示使用配置文案且不重复弹两次", function()
    local env = mount()
    env:ingest("GrillState", { state = "burnt" })
    env:ingest("GrillResult", { ok = false, reason = "burnt" })
    assert.same({ GameCfg.Grill.BurntText }, env.notices)
  end)
end)
