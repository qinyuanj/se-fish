-- CRAP 清理 slice-32：client/views/platform_shop_view.lua 回包投影拆出的分支补行为测试。
-- 覆盖：可买清单分派、动作名（BuyCoin / Purchase）、条目文案回退、旧序号丢弃、
--      金币兑换、购买成功与溢出提示、失败回退三档、未知 action、非表回包。

local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local PlatformShopView = require("client.views.platform_shop_view")
local GameCfg = require("common.game_cfg")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

--- 按钮文案写在唯一子标签 LabelButtonText 上（见 Controls.set_button_text）。
local function button_text(button)
  local label = button and child(button, "LabelButtonText")
  return label and label.Text or nil
end

describe("地图商店回包投影（CRAP slice-32）", function()
  local root, store, writer, view, sent, notices, oldVector, oldColor

  before_each(function()
    oldVector, oldColor = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    sent, notices = {}, {}
    store, writer = ClientStore.new({ initial_now = 100 })
    root = Eui.node({ Name = "UIRoot" })
    view = RootView.mount(root, store, {
      services = {
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        send_platform = function(payload) table.insert(sent, payload) end,
        notify = function(text) table.insert(notices, text) end,
      },
      modals = { platform = PlatformShopView.modal_spec() },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or "",
          Position = props and props.Position,
          Size = props and props.Size,
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    writer:open_modal("platform")
  end)

  after_each(function()
    if view then view:dispose() end
    _G.Vector2, _G.Color = oldVector, oldColor
  end)

  it("可买清单按 CoinShop 分派：动作名、条目文案与提示行", function()
    local result_label = child(root, "LabelPlatformResult")
    assert.is_not_nil(result_label)
    writer:ingest_event("PlatformResult", {
      ok = true,
      action = "CoinShop",
      notice = "限时五折",
      offers = {
        { key = "adrenaline1", name = "肾上腺素（小）", price = 100 },
        { key = "adrenaline5", beans = 500 },
        { key = "no_such_key", name = "幽灵商品" },
      },
    })
    assert.equals("限时五折", result_label.Text)
    local small = child(root, "BtnPlatformOffer_adrenaline1")
    local big = child(root, "BtnPlatformOffer_adrenaline5")
    assert.equals("肾上腺素（小）（100）", button_text(small))
    assert.equals("adrenaline5（500）", button_text(big))
    assert.is_true(small.Visible)
    assert.is_true(big.Visible)
    assert.is_true(Eui.click(small))
    assert.same({ action = "BuyCoin", goods = "adrenaline1", seq = 1 }, sent[1])
  end)

  it("旧序号回包整条丢弃，序号对齐的回包才落到按钮上", function()
    writer:ingest_event("PlatformResult", {
      ok = true,
      action = "AdrenalineShop",
      offers = { { key = "adrenaline1", name = "肾上腺素", price = 200 } },
    })
    local tiny = child(root, "BtnPlatformOffer_adrenaline1")
    assert.equals("请选择商品", child(root, "LabelPlatformResult").Text)
    assert.equals("肾上腺素（200）", button_text(tiny))
    assert.is_true(Eui.click(tiny))
    assert.same({ action = "Purchase", goods = "adrenaline1", seq = 1 }, sent[1])

    writer:ingest_event("PlatformResult", {
      ok = true,
      action = "CoinShop",
      seq = 2,
      offers = { { key = "adrenaline1", name = "旧回包", price = 9 } },
    })
    assert.equals("肾上腺素（200）", button_text(tiny))
    assert.is_false(tiny.Visible)

    writer:ingest_event("PlatformResult", {
      ok = true,
      action = "CoinShop",
      seq = 1,
      offers = { { key = "adrenaline1", name = "新回包", price = 11 } },
    })
    assert.equals("新回包（11）", button_text(tiny))
    assert.is_true(tiny.Visible)
  end)

  it("金币兑换：无序号的成功回包也生效，金币缺省按 0", function()
    writer:ingest_event("PlatformResult", {
      ok = true,
      action = "CoinShop",
      offers = { { key = "adrenaline5", name = "大瓶", price = 500 } },
    })
    assert.is_true(Eui.click(child(root, "BtnPlatformOffer_adrenaline5")))
    writer:ingest_event("PlatformResult", { ok = true, action = "CoinGrant", coin = 12 })
    assert.equals("金币 +12", child(root, "LabelPlatformResult").Text)
    assert.is_true(child(root, "BtnPlatformOffer_adrenaline5").Visible)
    writer:ingest_event("PlatformResult", { ok = true, action = "CoinGrant" })
    assert.equals("金币 +0", child(root, "LabelPlatformResult").Text)
  end)

  it("购买成功：溢出件数与落地交付提示", function()
    local result_label = child(root, "LabelPlatformResult")
    writer:ingest_event("PlatformResult", { ok = true, action = "Grant", goods = "adrenaline5" })
    assert.equals("购买成功：adrenaline5", result_label.Text)
    assert.equals(0, #notices)

    writer:ingest_event("PlatformResult", {
      ok = true, action = "Grant", goods = "adrenaline5", overflow = 2, deliveryPending = true,
    })
    assert.equals("购买成功：adrenaline5；2 件落在面前地上", result_label.Text)
    assert.equals("商品已记录，落地交付待恢复", notices[#notices])

    writer:ingest_event("PlatformResult", {
      ok = true, action = "Grant", goods = "adrenaline5", overflow = 1,
    })
    assert.equals("背包已满，溢出商品落在面前地上", notices[#notices])
  end)

  it("失败回包三档文案都落到结果行并提示", function()
    local result_label = child(root, "LabelPlatformResult")
    writer:ingest_event("PlatformResult", { ok = false, reason = "busy" })
    assert.equals(GameCfg.Platform.ReasonText.busy, result_label.Text)
    assert.equals(result_label.Text, notices[#notices])

    writer:ingest_event("PlatformResult", { ok = false, reason = "unknown" })
    assert.equals(GameCfg.Platform.UnavailableText, result_label.Text)
    assert.equals(result_label.Text, notices[#notices])

    writer:ingest_event("PlatformResult", { ok = false, text = "余额不足", deliveryPending = true })
    assert.equals("余额不足", result_label.Text)
    assert.equals("余额不足", notices[#notices])
  end)

  it("未知 action 与非表回包都不改动结果行", function()
    local result_label = child(root, "LabelPlatformResult")
    writer:ingest_event("PlatformResult", { ok = true, action = "CoinGrant", coin = 3 })
    assert.equals("金币 +3", result_label.Text)
    writer:ingest_event("PlatformResult", { ok = true, action = "Mystery", notice = "不该出现" })
    assert.equals("金币 +3", result_label.Text)
    writer:ingest_event("PlatformResult", "oops")
    assert.equals("金币 +3", result_label.Text)
  end)
end)
