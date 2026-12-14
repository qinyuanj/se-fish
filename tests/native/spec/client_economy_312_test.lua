local LotteryView = require("client.views.lottery")
local BlindboxView = require("client.views.blindbox")
local PlatformShopView = require("client.views.platform_shop")
local UnifiedMenuView = require("client.views.unified_menu")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

describe("客户端抽奖机、盲盒与地图商店模态弹窗（#312）", function()
  Host.use_globals()
  local env, sent

  before_each(function()
    sent = { lottery = {}, blindbox = {}, platform = {} }
    env = Host.mount({
      services = {
        send_lottery = function(payload) table.insert(sent.lottery, payload) end,
        send_blindbox = function(payload) table.insert(sent.blindbox, payload) end,
        send_platform = function(payload) table.insert(sent.platform, payload) end,
      },
      hud = { BlindboxView.entry_spec(), PlatformShopView.entry_spec() },
      modals = {
        menu = UnifiedMenuView.modal_spec(),
        lottery = LotteryView.modal_spec(),
        blindbox = BlindboxView.modal_spec(),
        platform = PlatformShopView.modal_spec(),
      },
    })
  end)

  after_each(function()
    if env then env:dispose() env = nil end
  end)

  it("三类弹窗互斥，按钮只上行请求，结果由只读仓库投影", function()
    env:ingest("ItemBarState", { selectedSlot = 1, slots = { { itemId = "item7", count = 1, mult = 1 } } })
    env.writer:open_modal("lottery")
    local lottery = env:child("ScreenLottery")
    assert.is_not_nil(lottery)
    env:click("BtnLotteryDraw")
    assert.same({ action = "Draw", slot = 1, seq = 1 }, sent.lottery[1])
    env:ingest("LotteryResult", { ok = true, recovered = true, axes = { 1, 1, 2 }, outcome = "pair", coins = 8 })
    assert.matches("8", env:child("LabelLotteryResult").Text)

    env.writer:open_modal("blindbox")
    assert.is_true(lottery.Destroyed)
    assert.is_not_nil(env:child("PanelUnifiedMenu"))
    env:click("BtnBlindboxSingle")
    assert.same({ action = "Draw", count = 1, seq = 1 }, sent.blindbox[1])
    env:ingest("BlindboxResult", { ok = true, pityAfter = 1, draws = { { itemKey = "item7" } } })
    assert.matches("item7", env:child("LabelBlindboxResult").Text)

    env.writer:open_modal("platform")
    env:ingest("PlatformResult", {
      ok = true, action = "CoinShop", currency = "元",
      offers = { { key = "coinPouch", name = "金币小袋", price = 6, coin = 600 } },
    })
    local offer_btn = env:child("BtnPlatformOffer_coinPouch")
    assert.equals(1, offer_btn.OnClicked:Count())
    assert.is_true(Eui.click(offer_btn))
    assert.same({ action = "BuyCoin", goods = "coinPouch", seq = 1 }, sent.platform[1])

    local platform_panel = env:child("PanelUnifiedMenu")
    env:click("BtnUnifiedMenuClose")
    assert.is_nil(env.store.active_modal:now())
    assert.is_true(platform_panel.Destroyed)
  end)

  it("常驻入口打开对应弹窗，根 UI 销毁后节点与监听零残留", function()
    local blindbox_entry = env:child("BtnBlindboxEntry")
    Eui.click(blindbox_entry)
    assert.equals("menu", env.store.active_modal:now())
    assert.equals("mall", env.store.menu_tab:now())
    env.writer:open_modal("platform")
    env:click("BtnMapShopEntry")
    assert.same({ action = "OpenCoinShop" }, sent.platform[1])
    local panel, close = env:child("PanelUnifiedMenu"), env:child("BtnUnifiedMenuClose")
    env.root:Destroy()
    env:assert_cleaned({ panel, blindbox_entry, close }, false, "根销毁")
  end)
end)
