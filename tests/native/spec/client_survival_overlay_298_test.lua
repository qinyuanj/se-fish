local GameCfg = require("common.rules.game_cfg")
local SurvivalOverlayView = require("client.views.survival_overlay")
local Layout = require("client.ui.layout")
local Tokens = require("client.ui.tokens")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

describe("客户端生存蒙版宿主入口（#298）", function()
  Host.use_globals()

  local function mount()
    local sent = {}
    return Host.mount({
      initial_now = 100,
      sent = sent,
      overlays = { survival = SurvivalOverlayView.spec() },
      services = {
        send_survival = function(payload) sent[#sent + 1] = payload end,
        notify = function(text) sent[#sent + 1] = { notice = text } end,
      },
    })
  end

  it("濒死、死亡与平台挂起按旧蒙版名与显隐矩阵建拆，按钮上行 SurvivalAction", function()
    local env = mount()
    env:ingest("SurvivalState", { phase = "downed", endsAt = 115 })
    local banner, title = env:child("SurvivalBanner"), env:child("SurvivalTitle")
    local adrenaline, ad, paid, weak = env:child("SurvivalAdrenaline"), env:child("SurvivalAdRevive"), env:child("SurvivalPaidRevive"), env:child("SurvivalWeak")
    assert.is_nil(env:child("SurvivalBanner_divider"))
    assert.is_true(banner.Visible and title.Visible and adrenaline.Visible and ad.Visible and paid.Visible)
    assert.is_false(weak.Visible)
    assert.equals(GameCfg.Survival.DownedTitle .. "（15 秒）", title.Text)

    local backdrop = env:child("SurvivalBanner_backdrop")
    assert.equals(Tokens.ASSET.MODAL_MASK, backdrop.Image)
    assert.same({ x = 960, y = 540 }, { x = backdrop.Position.x, y = backdrop.Position.y })
    assert.equals("", adrenaline.ButtonText)
    assert.equals("", ad.ButtonText)
    assert.equals("", paid.ButtonText)

    local r_adr, r_ad, r_paid = Host.rect_of(adrenaline), Host.rect_of(ad), Host.rect_of(paid)
    assert.is_false(Layout.overlaps(r_adr, r_ad) or Layout.overlaps(r_ad, r_paid) or Layout.overlaps(r_adr, r_paid))
    assert.is_true(adrenaline.Position.x < ad.Position.x and ad.Position.x < paid.Position.x)

    for _, step in ipairs({
      { btn = adrenaline, expect = { action = "UseAdrenaline", seq = 1 } },
      { btn = ad, expect = { action = "FullRevive", mode = "ad", seq = 2 } },
      { btn = paid, expect = { action = "FullRevive", mode = "goods", seq = 3 } },
    }) do
      assert.is_true(Eui.click(step.btn))
      assert.same(step.expect, env.sent[#env.sent])
    end

    env:ingest("SurvivalState", { phase = "downed", endsAt = 115, platformPending = "goods" })
    assert.equals(GameCfg.Survival.PlatformWaitText, title.Text)
    assert.is_false(adrenaline.Visible or ad.Visible or paid.Visible)

    env:ingest("SurvivalState", { phase = "dead", endsAt = 130 })
    assert.is_true(paid.Visible and ad.Visible)
    assert.is_false(adrenaline.Visible)
    assert.is_false(Layout.overlaps(Host.rect_of(ad), Host.rect_of(paid)))
    assert.is_true(paid.Position.x > ad.Position.x)
    assert.equals(GameCfg.Survival.DeadTitle .. "（30 秒）", title.Text)
    assert.equals(GameCfg.Survival.CallHelpText, env.sent[#env.sent].notice)
    assert.is_true(Eui.click(paid))
    assert.same({ action = "FullRevive", mode = "goods", seq = 4 }, env.sent[#env.sent])

    env:step(1)
    assert.equals(GameCfg.Survival.DeadTitle .. "（29 秒）", title.Text)

    env:ingest("SurvivalState", { phase = "alive", weakUntil = env.store.clock.now() + 60 })
    assert.is_nil(env:child("SurvivalBanner"))
    assert.is_true(env:child("SurvivalWeak").Visible)
    assert.equals(GameCfg.Survival.WeakText .. "（60 秒）", env:child("SurvivalWeak").Text)

    env:ingest("SurvivalState", { phase = "alive" })
    assert.is_nil(env:child("SurvivalWeak"))
    assert.equals(0, adrenaline.OnClicked:Count())
  end)

  it("虚弱倒计时随 clock.second 超时后自动卸载覆盖相位并销毁节点", function()
    local env = mount()
    env:ingest("SurvivalState", { phase = "alive", weakUntil = 103 })
    local weak = env:child("SurvivalWeak")
    assert.equals(GameCfg.Survival.WeakText .. "（3 秒）", weak.Text)
    env:advance(2)
    assert.equals(GameCfg.Survival.WeakText .. "（1 秒）", env:child("SurvivalWeak").Text)
    env:advance(1)
    assert.is_true(weak.Destroyed)
    assert.is_nil(env:child("SurvivalWeak"))
    env.root:Destroy()
  end)

  it("根节点销毁后蒙版子节点与点击连接零残留", function()
    local env = mount()
    env:ingest("SurvivalState", { phase = "downed", endsAt = 115 })
    local adrenaline = env:child("SurvivalAdrenaline")
    assert.is_not_nil(adrenaline)
    env.root:Destroy()
    env:assert_cleaned({ adrenaline }, false, "根销毁")
    env:ingest("SurvivalState", { phase = "dead", endsAt = 140 })
    assert.is_nil(env:child("SurvivalBanner"))
  end)
end)
