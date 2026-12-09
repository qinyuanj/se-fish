-- P3 统一菜单、红点、底部对话框、钓鱼佬一键卖鱼与商店原地刷新/步进器契约测试。

local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local ClientStore = require("client.store.client_store")
local ClientHostAdapter = require("client.host.host_adapter")
local Tokens = require("client.ui.tokens")
local RootView = require("client.views.root")
local DialogueBoxView = require("client.views.dialogue_box")
local HudMenuView = require("client.views.hud_menu")
local UnifiedMenuView = require("client.views.unified_menu")
local StoryView = require("client.views.story")
local FishermanView = require("client.views.fisherman")
local ShopView = require("client.views.shop")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function make_create_node()
  return function(kind, props)
    local node = Eui.node({
      Kind = kind,
      Name = props and props.Name,
      Parent = props and props.Parent,
      Visible = props and props.Visible ~= false,
      Text = props and (props.Text or props.ButtonText) or "",
      Position = props and props.Position,
      Size = props and props.Size,
      TouchEnabled = props and props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
    })
    for k, v in pairs(props or {}) do
      if k ~= "Parent" and k ~= "Name" then node[k] = v end
    end
    return node
  end
end

describe("P3 统一菜单、红点、底部对话框、钓鱼佬一键卖鱼与商店两栏滚动", function()
  local old_v2, old_v3, old_v4, old_color

  before_each(function()
    old_v2, old_v3, old_v4, old_color = rawget(_G, "Vector2"), rawget(_G, "Vector3"), rawget(_G, "Vector4"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
  end)

  after_each(function()
    _G.Vector2, _G.Vector3, _G.Vector4, _G.Color = old_v2, old_v3, old_v4, old_color
  end)

  it("ClientHostAdapter.undo_discard 发送 ItemBarAction UndoDiscard", function()
    local fired = {}
    local fake_re = {
      get_re = function(_, name)
        return { FireServer = function(_, payload) fired[#fired + 1] = { channel = name, payload = payload } end }
      end,
    }
    local services = ClientHostAdapter.new({ remote = fake_re })
    assert.is_false(services.undo_discard(nil))
    assert.is_true(services.undo_discard({ drop_id = 42 }))
    assert.same({ channel = "ItemBarAction", payload = { action = "UndoDiscard", drop_id = 42 } }, fired[1])
  end)

  it("统一菜单不遮挡底部快捷栏，红点按新物品/新鱼亮起并在切页后清除，旧 modal 名平滑重定向", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 886 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
        clear_red_dot = function(key) writer:clear_red_dot(key) end,
      },
      hud = { HudMenuView.spec() },
      modals = { menu = UnifiedMenuView.modal_spec() },
    })

    -- 首次快照不亮红点，后续新增物品/新解锁鱼亮红点
    writer:ingest_event("ItemBarState", { slotCount = 4, backpackCount = 8, slots = {}, backpack = {} })
    writer:ingest_event("CompendiumState", { seq = 1, state = "ready", unlocked = {}, total = 0 })
    assert.is_false(store.red_dots:now().backpack)
    assert.is_false(store.red_dots:now().compendium)
    assert.is_false(child(root, "MenuEntryRedDot").Visible)

    writer:ingest_event("ItemBarState", {
      slotCount = 4, backpackCount = 8, slots = {}, backpack = { { itemId = "bass", count = 1 } },
    })
    writer:ingest_event("CompendiumState", { seq = 2, state = "ready", unlocked = { bass = true }, total = 1 })
    assert.is_true(store.red_dots:now().backpack)
    assert.is_true(store.red_dots:now().compendium)
    assert.is_true(child(root, "MenuEntryRedDot").Visible)

    -- 点击右上「背包」打开统一菜单默认停在背包页，清除背包红点且底边高于底部快捷栏
    assert.is_true(Eui.click(child(root, "BtnMenuEntry")))
    local panel = child(root, "PanelUnifiedMenu")
    assert.is_not_nil(panel)
    assert.is_false(store.red_dots:now().backpack)
    assert.is_true(store.red_dots:now().compendium)

    local layout = MainHudLayout.compute({ width = 1920, height = 886, itemBarSlots = GameCfg.Items.ItemBarSlots })
    local equip = layout.regions.EquipBottom.bounds
    local panel_bottom = panel.Position.y - panel.Size.y / 2
    assert.is_true(panel_bottom >= equip.y + equip.h / 2)

    -- 切到图鉴页后图鉴红点清除
    assert.is_true(Eui.click(child(root, "BtnMenuTab_compendium")))
    assert.is_false(store.red_dots:now().compendium)
    assert.is_false(child(root, "MenuEntryRedDot").Visible)

    -- 旧 modal 名平滑重定向
    writer:open_modal("platform_shop")
    assert.equals("menu", store.active_modal:now())
    assert.equals("mall", store.menu_tab:now())
    view:dispose()
  end)

  it("底部对话框支持逐字推进、点击先补全再下一句、跳过，且剧情 backdrop_dismiss=false", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local read_sent = {}
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        send_story = function(payload) read_sent[#read_sent + 1] = payload end,
      },
      modals = { story = StoryView.modal_spec() },
    })

    writer:open_modal("story", { title = "开场", lines = { "第一句很长的话", "第二句结束语" }, read_key = "opening" })
    local panel = child(root, "ScreenStory")
    local backdrop = child(root, "ScreenStory_backdrop")
    local body = child(root, "DialogueBody")
    assert.is_not_nil(panel)
    assert.is_nil(child(root, "ScreenStory_accent"))
    assert.is_nil(child(root, "DialoguePortrait"))
    assert.is_nil(child(root, "DialoguePortraitGlyph"))
    assert.equals(Tokens.SPACE.PANEL_PAD, body.Position.x - body.Size.x / 2)
    assert.equals(panel.Size.x - Tokens.SPACE.PANEL_PAD, body.Position.x + body.Size.x / 2)
    -- 初始仅显示首个字
    assert.equals("第", body.Text)
    -- clock 驱动逐字推进
    writer:step_clock(0.1)
    assert.is_true(#body.Text > #"第")
    -- 点击框外任意位置先补全当前句，且不关闭剧情
    assert.is_true(Eui.click(backdrop))
    assert.equals("第一句很长的话", body.Text)
    assert.equals("story", store.active_modal:now())
    assert.equals(0, #read_sent)
    -- 再点框外进入下一句，仍不关闭剧情
    assert.is_true(Eui.click(backdrop))
    assert.equals("第", body.Text)
    assert.equals("story", store.active_modal:now())
    -- 补全最后一句后再次点背景：backdrop_dismiss=false 不误关剧情、不误发已读
    assert.is_true(Eui.click(panel))
    assert.equals("第二句结束语", body.Text)
    assert.is_true(Eui.click(backdrop))
    assert.equals("story", store.active_modal:now())
    assert.equals(0, #read_sent)
    -- 点击跳过直接结束并发已读
    assert.is_true(Eui.click(child(root, "BtnDialogueSkip")))
    assert.same({ action = "read", read_key = "opening" }, read_sent[1])
    view:dispose()
  end)

  it("钓鱼佬底部对话框提供四选项，一键卖鱼预计算普通鱼总价与保留稀有鱼/信物，确认框不点背关闭", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local sent, seq = {}, 0
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        next_seq = function() seq = seq + 1; return seq end,
        send_interact = function(payload) sent[#sent + 1] = payload end,
      },
      modals = {
        fisherman = FishermanView.modal_spec(),
        confirm = FishermanView.confirm_modal_spec(),
      },
    })

    local token_id = GameCfg.Content.Exchanges[1].EliteToken
    local rare_fish_id
    for id, f in pairs(GameCfg.Fish) do
      if f.Tier == "rare" then rare_fish_id = id; break end
    end
    writer:ingest_event("ItemBarState", {
      slotCount = 4,
      backpackCount = 8,
      slots = { { itemId = "bass", count = 1, mult = 1 } },
      backpack = {
        { itemId = "bass", count = 1, mult = 1 },
        { itemId = rare_fish_id, count = 1, mult = 1 },
        { itemId = token_id, count = 1 },
      },
    })

    local preview = FishermanView.preview_sell_all(store.item_bar:now())
    assert.equals(2, preview.sold_count)
    assert.equals(2, preview.kept_count)
    assert.is_true(preview.coins > 0)

    writer:open_modal("fisherman", { zoneId = GameCfg.Zones[1].Id })
    -- 跳过对话展现 4 个选项
    assert.is_true(Eui.click(child(root, "BtnDialogueSkip")))
    assert.is_true(child(root, "BtnFishermanSellHeld").Visible)
    assert.is_true(child(root, "BtnFishermanSellAll").Visible)
    assert.is_true(child(root, "BtnFishermanChat").Visible)
    assert.is_true(child(root, "BtnFishermanLeave").Visible)

    assert.is_true(Eui.click(child(root, "BtnFishermanSellAll")))
    assert.equals("confirm", store.active_modal:now())
    assert.equals(0, child(root, "PanelConfirm_backdrop").OnClicked:Count())
    local msg = child(root, "LabelText").Text
    assert.matches("2 条普通鱼", msg, 1, true)
    assert.matches("已保留 2 件", msg, 1, true)

    assert.is_true(Eui.click(child(root, "BtnYes")))
    assert.same({ target = "fisherman", action = "SellAllFish", seq = 1 }, sent[1])
    view:dispose()
  end)

  it("商店行节点在选中与余额变化时原地复用不重建，步进器按数量上行，店主对话提供看看商品", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local sent, seq = {}, 0
    local stand = GameCfg.Shop.Stands[2]
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        next_seq = function() seq = seq + 1; return seq end,
        send_shop = function(payload) sent[#sent + 1] = payload end,
      },
      modals = {
        shop = ShopView.modal_spec(),
        shop_keeper = ShopView.keeper_dialogue_spec(),
      },
    })

    -- 店主对话框提供「看看商品」并进入商店
    writer:open_modal("shop_keeper", { stand = stand })
    assert.is_true(Eui.click(child(root, "BtnDialogueSkip")))
    assert.is_true(Eui.click(child(root, "BtnShopKeeperBrowse")))
    assert.equals("shop", store.active_modal:now())
    assert.equals("EUIListView", child(root, "ShopList").Kind)
    assert.equals("商店 · 看看", InteractPromptArbiter.facility_prompt("shop"))
    assert.equals("钓鱼佬 · 交谈", InteractPromptArbiter.facility_prompt("fisherman"))

    local row1 = child(root, "ShopRow1")
    local row2 = child(root, "ShopRow2")
    writer:set_coin(500)
    assert.is_true(Eui.click(row2))
    assert.equals(row1, child(root, "ShopRow1"))
    assert.equals(row2, child(root, "ShopRow2"))

    -- 余额变化不重建行节点
    writer:set_coin(400)
    assert.equals(row1, child(root, "ShopRow1"))
    assert.equals(row2, child(root, "ShopRow2"))

    -- 步进器 +1 / +1 / -1 / 1 与单条批量购买（带 count）
    assert.equals("1", child(root, "LabelShopQtyValue").Text)
    assert.is_true(Eui.click(child(root, "BtnShopQtyPlus")))
    assert.is_true(Eui.click(child(root, "BtnShopQtyPlus")))
    assert.equals("3", child(root, "LabelShopQtyValue").Text)
    assert.is_true(Eui.click(child(root, "BtnShopQtyMinus")))
    assert.equals("2", child(root, "LabelShopQtyValue").Text)
    assert.is_true(Eui.click(child(root, "BtnShopBuyDetail")))
    assert.equals(1, #sent)
    assert.equals("Buy", sent[1].action)
    assert.equals(2, sent[1].count)
    assert.equals(1, sent[1].seq)

    assert.is_true(Eui.click(child(root, "BtnShopQtyReset")))
    assert.equals("1", child(root, "LabelShopQtyValue").Text)
    view:dispose()
  end)

  it("底部对话框仅在传入 portrait_image 时渲染头像，且无贴图时正文与选项铺满且不越界", function()
    local store, writer = ClientStore.new({ initial_now = 10 })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
      },
      modals = {
        with_portrait = function(scope, ctx)
          DialogueBoxView.mount(scope, ctx, {
            name = "PanelWithPortrait",
            speaker = "向导",
            portrait_image = Tokens.ASSET.COIN,
            lines = { "有正式立绘时保留头像区域" },
            instant = true,
            choices = {
              { name = "BtnP1", text = "一" },
              { name = "BtnP2", text = "二" },
              { name = "BtnP3", text = "三" },
              { name = "BtnP4", text = "四" },
              { name = "BtnP5", text = "五" },
            },
          })
        end,
      },
    })

    writer:open_modal("with_portrait")
    local panel = child(root, "PanelWithPortrait")
    local portrait = child(root, "DialoguePortrait")
    local body = child(root, "DialogueBody")
    local last_btn = child(root, "BtnP5")
    assert.is_not_nil(panel)
    assert.is_nil(child(root, "PanelWithPortrait_accent"))
    assert.is_not_nil(portrait)
    assert.equals(Tokens.ASSET.COIN, portrait.Image)
    assert.is_nil(child(root, "DialoguePortraitGlyph"))
    assert.is_true((body.Position.x - body.Size.x / 2) > (portrait.Position.x + portrait.Size.x / 2))
    assert.is_true((body.Position.x + body.Size.x / 2) <= panel.Size.x - Tokens.SPACE.PANEL_PAD)
    assert.is_true((last_btn.Position.x + last_btn.Size.x / 2) <= panel.Size.x - Tokens.SPACE.PANEL_PAD)
    view:dispose()
  end)

  it("统一菜单帮助页去空壳、图鉴去重复翻页与加载态、组队附近优先显示昵称且不暴露 userId", function()
    local Spoke = require("common.packages.spoke.api")
    local store, writer = ClientStore.new({ initial_now = 10 })
    local root = Eui.node({ Name = "UIRoot" })
    local invite_rows = Spoke.State.new("TestInviteRows", {
      { userId = 10086, name = "钓鱼大师" },
      { userId = 9527 },
    })
    local view = RootView.mount(root, store, {
      create_node = make_create_node(),
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
        clear_red_dot = function(key) writer:clear_red_dot(key) end,
      },
      modals = {
        menu = UnifiedMenuView.modal_spec({
          debug_enabled = true,
          invite_state = { rows = invite_rows },
        }),
      },
    })

    writer:open_modal("menu", { tab = "backpack" })
    -- 空背包显示简洁空态
    assert.equals("背包是空的", child(root, "BackpackDetailTitle").Text)
    assert.equals("", child(root, "BackpackDetailDesc").Text)

    -- 帮助页签精简为「帮助」，移除空壳 SettingsOptionCard，保留 GM 按钮
    local help_tab = child(root, "BtnMenuTab_settings")
    assert.equals("帮助", help_tab:FindFirstChild("LabelButtonText", false).Text)
    assert.is_true(Eui.click(help_tab))
    assert.equals("帮助", child(root, "LabelUnifiedMenuTitle").Text)
    assert.is_not_nil(child(root, "SettingsHelpCard"))
    assert.is_nil(child(root, "SettingsOptionCard"))
    assert.is_not_nil(child(root, "BtnMenuGM"))

    -- 图鉴页无底部翻页控件，快照未 ready 时显示「通关成就：加载中…」
    assert.is_true(Eui.click(child(root, "BtnMenuTab_compendium")))
    assert.is_nil(child(root, "BtnCompendiumPrevPage"))
    assert.is_nil(child(root, "BtnCompendiumNextPage"))
    assert.is_nil(child(root, "LabelCompendiumPageInfo"))
    assert.equals("通关成就：加载中…", child(root, "LabelCompendiumAchievement").Text)

    -- 组队页附近玩家优先昵称、无昵称兜底「附近玩家」，绝不拼 userId
    assert.is_true(Eui.click(child(root, "BtnMenuTab_squad")))
    assert.equals("钓鱼大师", child(root, "LabelSquadNearby_1").Text)
    assert.equals("附近玩家", child(root, "LabelSquadNearby_2").Text)
    view:dispose()
  end)
end)
