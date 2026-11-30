-- 切片 15：shop_view 拆分后新增分支（限购拦截、升级已购、扩容回执、名字回退）的行为锁。
local GameCfg = require("common.game_cfg")
local ZoneMarkers = require("common.zone_markers")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local ShopView = require("client.views.shop_view")
local Eui = require("tests.support.eui_double")

local function child(root, name) return root:FindFirstChild(name, true) end

describe("商店限购、升级与回执文案（切片 15）", function()
  local ctx
  local old_vector3, old_vector2, saved_ready, saved_positions

  local function page_rows(page)
    return GameCfg.Shop.list_for_page(ctx.stand.Level, page or GameCfg.Shop.Pages[1], true)
  end

  local function goods_of(number, page)
    for _, row in ipairs(page_rows(page)) do
      if row.Number == number then return row end
    end
  end

  local function select_number(number, page)
    if page then
      for index, name in ipairs(GameCfg.Shop.Pages) do
        if name == page then assert.is_true(Eui.click(child(ctx.root, "BtnShopPage" .. index))) end
      end
    end
    local target
    for index, row in ipairs(page_rows(page)) do
      if row.Number == number then target = index end
    end
    assert.is_not_nil(target)
    return Eui.click(child(ctx.root, "ShopRow" .. target))
  end

  before_each(function()
    old_vector3, old_vector2 = rawget(_G, "Vector3"), rawget(_G, "Vector2")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    saved_ready, saved_positions = ZoneMarkers.ready, ZoneMarkers.anchor_positions
    ctx = { sent = {}, notices = {}, seq = 10, stand = GameCfg.Shop.Stands[2] }
    ZoneMarkers.ready = true
    ZoneMarkers.anchor_positions = { [ctx.stand.AnchorName] = { x = 0, y = 0, z = 0 } }
    ctx.store, ctx.writer = ClientStore.new({ initial_now = 1000 })
    ctx.root = Eui.node({ Name = "UIRoot" })
    RootView.mount(ctx.root, ctx.store, {
      modals = { shop = ShopView.modal_spec() },
      docks = { shop = ShopView.bubble_spec({ anchors = { {
        stand = ctx.stand, name = ctx.stand.AnchorName, position = { x = 0, y = 0, z = 0 },
      } } }) },
      hud = { ShopView.presentation_spec() },
      services = {
        next_seq = function() ctx.seq = ctx.seq + 1 return ctx.seq end,
        send_shop = function(payload) ctx.sent[#ctx.sent + 1] = payload end,
        notify = function(message) ctx.notices[#ctx.notices + 1] = message end,
        open_modal = function(id, payload) ctx.writer:open_modal(id, payload) end,
        close_modal = function(id) ctx.writer:close_modal(id) end,
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
          Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or "",
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    ctx.writer:set_coin(77)
    ctx.writer:update_spatial({ x = 0, y = 0, z = 0 }, {})
    assert.is_true(Eui.click(child(ctx.root, "BtnShopEnter_" .. ctx.stand.AnchorName)))
  end)

  after_each(function()
    ctx.root:Destroy()
    ZoneMarkers.ready, ZoneMarkers.anchor_positions = saved_ready, saved_positions
    _G.Vector3, _G.Vector2 = old_vector3, old_vector2
  end)

  it("限购买满后行转已购、详情禁用，点购买只给上限提示", function()
    local goods = goods_of(41, "升级")
    assert.is_not_nil(goods)
    assert.same(1, goods.PurchaseLimit)
    assert.is_true(select_number(41, "升级"))
    assert.same(string.format(ShopView.shop_text.limit_text, 0, 1), child(ctx.root, "LabelShopDetailLimit").Text)
    ctx.writer:ingest_event("ShopResult", {
      ok = true, action = "Buy", number = 41, name = "弹容量升级1", price = 30, coinAfter = 47,
    })
    assert.same("购买成功：弹容量升级1，花费 30 金币", ctx.notices[#ctx.notices])
    assert.same("47", child(ctx.root, "LabelCurCoin").Text)
    -- 详情随商店状态自动刷新：限购计数上涨、购买按钮转已购并禁用
    assert.same(string.format(ShopView.shop_text.limit_text, 1, 1), child(ctx.root, "LabelShopDetailLimit").Text)
    assert.same(ShopView.shop_text.owned, child(ctx.root, "LabelShopBuyDetail").Text)
    assert.is_true(child(ctx.root, "BtnShopBuyDetail").Disabled)
    local sent = #ctx.sent
    assert.is_true(Eui.click(child(ctx.root, "BtnShopBuyDetail")))
    assert.same(sent, #ctx.sent)
    assert.same(ShopView.fail_text.limit, ctx.notices[#ctx.notices])
  end)

  it("升级类买满显示已购文案并拦住重复购买", function()
    local goods = goods_of(41, "升级")
    assert.is_not_nil(goods)
    assert.same("magazine", goods.Upgrade.kind)
    assert.is_true(select_number(41, "升级"))
    assert.same(string.format(ShopView.shop_text.upgrade_target, 0, 1), child(ctx.root, "LabelShopDetailUpgrade").Text)
    ctx.writer:ingest_event("ShopResult", {
      ok = true, action = "Buy", number = 41, kind = "magazine", level = 1,
      name = "弹容量升级1", price = 30, coinAfter = 47,
    })
    assert.same(string.format(ShopView.shop_text.upgrade_owned, 1), child(ctx.root, "LabelShopDetailUpgrade").Text)
    assert.is_true(child(ctx.root, "BtnShopBuyDetail").Disabled)
    local sent = #ctx.sent
    assert.is_true(Eui.click(child(ctx.root, "BtnShopBuyDetail")))
    assert.same(sent, #ctx.sent)
    assert.same(ShopView.fail_text.level, ctx.notices[#ctx.notices])
  end)

  it("扩容回执按等级换算格子并同步金币", function()
    assert.is_true(select_number(33, "升级"))
    ctx.writer:ingest_event("ShopResult", { ok = true, action = "UpgradeStorage", level = 2, coinAfter = 50 })
    local expected = "扩容成功：道具栏 " .. tostring(GameCfg.Items.InitialItemBarSlots + 2)
      .. " 格，背包 " .. tostring(GameCfg.Items.InitialBackpackSlots + 2 * GameCfg.Items.BackpackSlotsPerUpgrade) .. " 格"
    assert.same(expected, ctx.notices[#ctx.notices])
    assert.same("50", child(ctx.root, "LabelCurCoin").Text)
    assert.same(string.format(ShopView.shop_text.upgrade_owned, 2), child(ctx.root, "LabelShopDetailUpgrade").Text)
  end)

  it("未限购商品显示不限购，回执文案按道具定义与兜底原因", function()
    local goods = goods_of(12, "钓具")
    assert.is_not_nil(goods)
    assert.same(0, goods.PurchaseLimit or 0)
    assert.is_true(select_number(12, "钓具"))
    assert.same(ShopView.shop_text.no_limit, child(ctx.root, "LabelShopDetailLimit").Text)
    ctx.writer:ingest_event("ShopResult", { ok = false, reason = "nope" })
    assert.same("购买失败", ctx.notices[#ctx.notices])
    local itemId, definition
    for id, item in pairs(GameCfg.Items.Definitions) do
      if item.Name then itemId, definition = id, item break end
    end
    assert.is_not_nil(itemId)
    ctx.writer:ingest_event("ShopResult", { ok = true, action = "Buy", itemId = itemId, price = 7, coinAfter = 70 })
    assert.same("购买成功：" .. definition.Name .. "，花费 7 金币", ctx.notices[#ctx.notices])
  end)
end)
