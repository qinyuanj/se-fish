-- 弹窗可见性与内部布局：
-- #276/#378 守住面板落在界面中心、面板与按钮带不透明底色；
-- #379 守住六个弹窗内部可见控件按 EUI 中心语义（原点左下、Y 向上）落点，除背景节点外，其余同级控件互不重叠且不越出父容器。
local GameCfg = require("common.rules.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local CompendiumView = require("client.views.compendium_view")
local PlatformShopView = require("client.views.platform_shop_view")
local LotteryView = require("client.views.lottery_view")
local BlindboxView = require("client.views.blindbox_view")
local UnifiedMenuView = require("client.views.unified_menu_view")
local GMView = require("client.views.gm_view")
local ShopView = require("client.views.shop_view")
local StoryView = require("client.views.story_view")
local FishermanView = require("client.views.fisherman_view")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function bounds_center(node)
  local pos, size = node.Position, node.Size
  if type(pos) ~= "table" or type(size) ~= "table" then
    return nil
  end
  if type(pos.x) ~= "number" or type(pos.y) ~= "number"
      or type(size.x) ~= "number" or type(size.y) ~= "number" then
    return nil
  end
  if size.x <= 0 or size.y <= 0 then
    return nil
  end
  return pos.x - size.x / 2, pos.x + size.x / 2, pos.y - size.y / 2, pos.y + size.y / 2
end

local function is_background_node(node)
  return tostring(node.Name or ""):match("^ShopRowBackground") ~= nil
end

local function has_single_source_button_label(node)
  -- ShopRow 为多子标签商品卡片（icon_only），由 ShopRowName/Price/State 构成；官方独立图标关闭键 10011 无文字
  if tostring(node.Name or ""):match("^ShopRow%d+$") or node.NormalImage == "official://image/10011" then
    return true
  end
  for _, child_node in pairs(node.children) do
    if child_node.Kind == "EUITextLabel" and child_node.Visible ~= false and (child_node.FontSize or 0) > 0 then
      return true
    end
  end
  return false
end

local function assert_tree_layout_valid(parent, modal_label)
  if parent == nil then error(modal_label .. " 缺少容器节点") end
  local psize = parent.Size
  if type(psize) ~= "table" then
    error(modal_label .. " 容器缺少 Size: " .. tostring(parent.Name))
  end
  if not (psize.x > 0 and psize.y > 0) then
    error(modal_label .. " 容器尺寸非法: " .. tostring(parent.Name))
  end

  local siblings = {}
  for _, node in pairs(parent.children) do
    if node.Visible ~= false then
      local l, r, b, t = bounds_center(node)
      if l == nil then
        error(string.format("%s 可见子节点 %s 缺少合法 Position/Size", modal_label, tostring(node.Name)))
      end
      if l < -0.01 or r > psize.x + 0.01 or b < -0.01 or t > psize.y + 0.01 then
        error(string.format(
          "%s 子节点 %s 越出父容器 %s (%.1f..%.1f, %.1f..%.1f) vs (0..%.1f, 0..%.1f)",
          modal_label, tostring(node.Name), tostring(parent.Name), l, r, b, t, psize.x, psize.y))
      end
      if not is_background_node(node) then
        siblings[#siblings + 1] = { node = node, l = l, r = r, b = b, t = t }
      end
      if node.Kind == "EUIButton" then
        if type(node.ButtonText) == "string" and node.ButtonText ~= "" then
          error(string.format("%s 按钮 %s 违规写入原生 ButtonText=%q（应清空防双字重影）",
            modal_label, tostring(node.Name), node.ButtonText))
        end
        if not has_single_source_button_label(node) then
          error(string.format("%s 按钮 %s 缺少可见子标签", modal_label, tostring(node.Name)))
        end
      end
      if next(node.children) ~= nil then
        assert_tree_layout_valid(node, modal_label)
      end
    end
  end

  table.sort(siblings, function(a, b) return tostring(a.node.Name) < tostring(b.node.Name) end)
  for i = 1, #siblings do
    for j = i + 1, #siblings do
      local a, b = siblings[i], siblings[j]
      if a.l < b.r - 0.01 and a.r > b.l + 0.01 and a.b < b.t - 0.01 and a.t > b.b + 0.01 then
        error(string.format(
          "%s 同级节点重叠: %s (%.1f..%.1f, %.1f..%.1f) 与 %s (%.1f..%.1f, %.1f..%.1f)",
          modal_label,
          tostring(a.node.Name), a.l, a.r, a.b, a.t,
          tostring(b.node.Name), b.l, b.r, b.b, b.t))
      end
    end
  end
end

describe("弹窗定位与配色", function()
  local root, store, writer, view, oldVector, oldColor

  before_each(function()
    oldVector, oldColor = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    store, writer = ClientStore.new()
    root = Eui.node({ Name = "UIRoot", Size = { x = 2280, y = 1080 } })
    view = RootView.mount(root, store, {
      services = {
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
        clear_red_dot = function(key) writer:clear_red_dot(key) end,
        request_compendium = function() end,
        request_records = function() end,
        request_blindbox_state = function() end,
        send_platform = function() end,
        send_lottery = function() end,
        send_blindbox = function() end,
        send_gm = function() end,
        send_shop = function() end,
        get_device_resolution = function() return { x = 2280, y = 1080 } end,
      },
      hud = { CompendiumView.entry_spec() },
      modals = {
        menu = UnifiedMenuView.modal_spec(),
        compendium = CompendiumView.modal_spec(),
        platform = PlatformShopView.modal_spec(),
        lottery = LotteryView.modal_spec(),
        blindbox = BlindboxView.modal_spec(),
        gm = GMView.modal_spec(),
        shop = ShopView.modal_spec(),
        shop_keeper = ShopView.keeper_dialogue_spec(),
        story = StoryView.modal_spec(),
        fisherman = FishermanView.modal_spec(),
        confirm = FishermanView.confirm_modal_spec(),
      },
      create_node = function(kind, props)
        local node = Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible,
          Text = props and props.Text,
          Position = props and props.Position,
          Size = props and props.Size,
          Opacity = props and props.Opacity,
          TouchEnabled = kind == "EUIButton",
        })
        node.FontSize = props and props.FontSize
        if props and props.Image ~= nil then node.Image = props.Image end
        if props and props.ButtonText ~= nil then
          node.ButtonText = props.ButtonText
        end
        return node
      end,
    })
  end)

  after_each(function()
    if view then view:dispose() end
    _G.Vector2, _G.Color = oldVector, oldColor
  end)

  it("面板落在水平居中安全区并挂载 14588 半透遮罩，不再钉在左下角", function()
    Eui.click(child(root, "BtnCompendiumEntry"))
    local panel = child(root, "PanelUnifiedMenu")
    local backdrop = child(root, "PanelUnifiedMenu_backdrop")
    assert.is_not_nil(panel)
    assert.are.equal(1140, panel.Position.x)
    assert.is_true(panel.Position.y > 400 and panel.Position.y < 700)
    assert.is_not_nil(backdrop)
    assert.are.equal("official://image/14588", backdrop.Image)
    assert.is_true(backdrop.Opacity > 0.3 and backdrop.Opacity < 0.9)
  end)

  it("面板与入口按钮都带不透明底色", function()
    local entry = child(root, "BtnCompendiumEntry")
    assert.is_not_nil(entry)
    assert.is_not_nil(entry.ButtonNormalColor)
    assert.is_true(entry.ButtonNormalColor.a > 200)
    assert.are.equal("", entry.ButtonText)
    assert.is_not_nil(entry:FindFirstChild("LabelButtonText", false))

    Eui.click(entry)
    local panel = child(root, "PanelUnifiedMenu")
    assert.is_not_nil(panel)
    assert.is_not_nil(panel.Color)
    assert.is_true(panel.Color.a > 200)
  end)

  it("图鉴页内部控件按中心语义自上而下排布、列表行在可滚动容器内且零重叠", function()
    Eui.click(child(root, "BtnCompendiumEntry"))
    local panel = child(root, "PanelUnifiedMenu")
    assert_tree_layout_valid(panel, "统一菜单(图鉴页)")

    local content = child(panel, "UnifiedMenuContent")
    local page1 = child(content, "BtnCompendiumPage_1")
    local grade1 = child(content, "BtnCompendiumGrade_normal")
    local summary = child(content, "LabelCompendiumSummary")
    local detail_card = child(content, "CompendiumDetailCard")
    local scroll_list = child(content, "CompendiumScrollList")
    local fish_btn = child(content, "BtnCompendiumFish_bass")
    assert.are.equal("EUIListView", scroll_list.Kind)
    assert.are.equal("EUILayout", fish_btn.Parent.Kind)
    assert.is_true(page1.Position.y > grade1.Position.y)
    assert.is_true(grade1.Position.y > summary.Position.y)
    assert.is_true(summary.Position.y > detail_card.Position.y)
    assert.is_true(summary.Position.y > scroll_list.Position.y)
    assert.is_true(fish_btn.Position.x > 0 and fish_btn.Position.y > 0)

    Eui.click(child(root, "BtnCompendiumGrade_rare"))
    assert_tree_layout_valid(panel, "图鉴极品页")
    Eui.click(child(root, "BtnCompendiumPage_2"))
    assert_tree_layout_valid(panel, "图鉴第二区极品页")
  end)

  it("统一菜单各页签、抽奖机、GM、钓场商店、店主与钓鱼佬底部对话框、剧情与确认弹窗均零重叠且不越界", function()
    writer:open_modal("menu", { tab = "backpack" })
    assert_tree_layout_valid(child(root, "PanelUnifiedMenu"), "统一菜单(背包页)")

    writer:open_modal("platform")
    writer:ingest_event("PlatformResult", {
      action = "CoinShop",
      ok = true,
      offers = GameCfg.Platform.Placeholder.CoinPage.Offers,
    })
    assert_tree_layout_valid(child(root, "PanelUnifiedMenu"), "统一菜单(商城-地图商店)")

    writer:open_modal("blindbox")
    assert_tree_layout_valid(child(root, "PanelUnifiedMenu"), "统一菜单(商城-盲盒)")

    writer:open_modal("squad")
    assert_tree_layout_valid(child(root, "PanelUnifiedMenu"), "统一菜单(组队页)")

    writer:open_modal("settings")
    assert_tree_layout_valid(child(root, "PanelUnifiedMenu"), "统一菜单(设置帮助页)")

    writer:open_modal("lottery")
    assert_tree_layout_valid(child(root, "ScreenLottery"), "抽奖机")

    writer:open_modal("gm")
    assert_tree_layout_valid(child(root, "ScreenGM"), "GM")

    writer:open_modal("shop", { stand = GameCfg.Shop.Stands[#GameCfg.Shop.Stands] })
    assert_tree_layout_valid(child(root, "PanelShop"), "钓场商店(默认页)")
    Eui.click(child(root, "BtnShopPage3"))
    assert_tree_layout_valid(child(root, "PanelShop"), "钓场商店(升级页)")
    Eui.click(child(root, "BtnShopPage4"))
    assert_tree_layout_valid(child(root, "PanelShop"), "钓场商店(金币页)")

    writer:open_modal("shop_keeper", { stand = GameCfg.Shop.Stands[1] })
    assert_tree_layout_valid(child(root, "PanelShopKeeper"), "店主底部对话框")

    writer:open_modal("story", { title = "开场", lines = { "欢迎来到钓场" }, read_key = "opening" })
    assert_tree_layout_valid(child(root, "ScreenStory"), "剧情底部对话框")

    writer:open_modal("fisherman", { zoneId = GameCfg.Zones[1].Id })
    assert_tree_layout_valid(child(root, "PanelFisherman"), "钓鱼佬底部对话框")

    writer:open_modal("confirm", { msg = "确认交付信物？" })
    assert_tree_layout_valid(child(root, "PanelConfirm"), "确认弹窗")
  end)
end)
