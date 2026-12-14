-- 2A 右上角单一紧凑菜单视图（HudMenuView）、1A 任务引导条（GuideView）与顶部胶囊消息（MessageView）契约测试。
-- 失败方式先列：
--   1. BtnMenuEntry 未对齐 MainHudLayout rects.MenuEntry、ButtonText 非空造成双字，或点击不能展开/收起浮层；
--   2. 浮层收起层未用纯 EUILayout（Primitives.dismiss_mask），或点击空白未彻底销毁浮层节点并断开连接；
--   3. 点击图鉴 / 盲盒 / 地图商店 / GM 调试未先收起菜单再调用对应服务，或 Debug=false 时泄漏 GM 项；
--   4. hud_visible=false 或打开任意模态弹窗时未自动收起菜单，或关窗后残留弹开；
--   5. GuideView 未默认折叠或 EUITextLabel 误写 .Color；MessageView 未置于 hint_transient 胶囊或零尺寸停在 (0,0)。

local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Tokens = require("client.ui.tokens")
local Layout = require("client.ui.layout")
local HudMenuView = require("client.views.hud_menu")
local GuideView = require("client.views.guide")
local MessageView = require("client.views.message")

describe("Spoke 2A 主 HUD 菜单视图（HudMenuView）", function()
  Host.use_globals({ save_debug = true })

  local function mount_menu(opts)
    opts = opts or {}
    local calls = { modals = {}, compendium = 0, blindbox = 0, platform = 0 }
    local env
    env = Host.mount({
      initial_now = 100,
      height = opts.height,
      touch_default = false,
      services = {
        open_modal = function(id, payload)
          calls.modals[#calls.modals + 1] = { id = id, payload = payload }
          env.writer:open_modal(id, payload)
        end,
        request_compendium = function() calls.compendium = calls.compendium + 1 end,
        request_blindbox_state = function() calls.blindbox = calls.blindbox + 1 end,
        open_platform_shop = function()
          calls.platform = calls.platform + 1
          env.writer:open_modal("platform")
        end,
      },
      hud = { HudMenuView.spec(opts.spec_opts) },
    })
    env.calls = calls
    return env
  end

  it("右上角单一背包按钮对齐 MenuEntry，带红点徽章，点击直接打开统一菜单背包页（无旧抽屉）", function()
    GameCfg.Debug.Enabled = false
    local env = mount_menu({})
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = GameCfg.Items.ItemBarSlots })

    local entry, dot = env.nodes.BtnMenuEntry, env.nodes.MenuEntryRedDot
    Host.assert_at(entry, layout.rects.MenuEntry, "BtnMenuEntry")
    assert.equals("背包", env:btn_text(entry))
    assert.is_not_nil(dot)
    assert.is_false(dot.Visible)
    assert.is_nil(env.nodes.HudMenuDismiss)
    assert.is_nil(env.nodes.MenuDrawerPanel)

    env.writer:set_red_dot("compendium", true)
    assert.is_true(dot.Visible)

    assert.is_true(Eui.click(entry))
    assert.same({ id = "menu", payload = { tab = "backpack" } }, env.calls.modals[1])
    assert.equals("menu", env.store.active_modal:now())
    assert.equals("backpack", env.store.menu_tab:now())
    assert.is_nil(env.nodes.MenuDrawerPanel)

    env.writer:set_menu_tab("compendium")
    assert.is_false(dot.Visible)
    env:dispose()
  end)

  it("hud_visible=false 或打开任意模态弹窗时禁用入口，根 UI 销毁零残留", function()
    local env = mount_menu({})
    env.writer:open_modal("shop")
    assert.is_false(env.nodes.BtnMenuEntry.TouchEnabled)
    env.writer:close_modal("shop")
    assert.is_true(env.nodes.BtnMenuEntry.TouchEnabled)

    env.writer:set_hud_visible(false)
    assert.is_false(env.nodes.BtnMenuEntry.Visible or env.nodes.BtnMenuEntry.TouchEnabled)
    env.writer:set_hud_visible(true)
    assert.is_true(env.nodes.BtnMenuEntry.Visible and env.nodes.BtnMenuEntry.TouchEnabled)

    env.root_node:Destroy()
    env:assert_cleaned(env.created, false, "根 UI 销毁后")
  end)
end)

describe("Spoke 1A 左侧任务引导条（GuideView）与顶部消息胶囊（MessageView）", function()
  Host.use_globals()

  it("GuideView 默认折叠为单行目标胶囊，点击展开详情卡片，文本用 TextColor 绝不写 Color", function()
    local env = Host.mount({ initial_now = 100, touch_default = false, hud = { GuideView.spec() } })
    env:ingest("QuestState", { text = "新手任务：拾取 5 只蚯蚓并前往鱼塘抛竿" })

    local toggle, toggle_lbl, bg, detail = env.nodes.QuestToggle, env.nodes.QuestToggleLabel, env.nodes.QuestBackground, env.nodes.QuestLabel
    assert.is_true(toggle.Visible)
    assert.equals("", toggle.ButtonText)
    assert.matches("▶ ", toggle_lbl.Text)
    assert.is_false(bg.Visible or detail.Visible or detail.TouchEnabled)
    assert.is_nil(detail.Color)
    assert.is_not_nil(detail.TextColor)
    assert.is_nil(toggle_lbl.Color)
    assert.is_not_nil(toggle_lbl.TextColor)

    assert.is_true(Eui.click(toggle))
    assert.is_true(bg.Visible and detail.Visible)
    assert.matches("▼ ", toggle_lbl.Text)
    assert.matches("拾取", detail.Text)

    assert.is_true(Eui.click(toggle))
    assert.is_false(bg.Visible or detail.Visible)
    env:ingest("QuestState", { text = "新任务：卖鱼赚金币" })
    assert.is_false(detail.Visible)
    assert.matches("卖鱼", toggle_lbl.Text)

    env.writer:set_hud_visible(false)
    assert.is_false(toggle.Visible or bg.Visible or detail.Visible)
    env:dispose()
  end)

  it("MessageView 在顶部安全区 hint_transient 显示半透明深海蓝胶囊 Toast，非零尺寸且穿透触控", function()
    local env = Host.mount({ initial_now = 100, touch_default = false, hud = { MessageView.spec() } })
    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 0, reeling = false })
    local toast, label = env.nodes.MessageToast, env.nodes.LabelMessage

    Host.assert_at(toast, layout.rects.hint_primary, "MessageToast")
    assert.equals(Tokens.Z.TOAST, toast.LocalZOrder)
    assert.is_false(toast.Visible or label.Visible)
    assert.is_false(toast.TouchEnabled or toast.SwallowTouchEnabled or label.TouchEnabled or label.SwallowTouchEnabled)
    assert.is_true(label.Size.x > 0 and label.Size.y > 0)
    assert.is_true(Layout.inside(Host.rect_of(toast), Layout.rect(960, 540, 1920, 1080)))

    env.writer:show_notice("成功钓到一条大鱼！")
    assert.is_true(toast.Visible and label.Visible)
    assert.equals("成功钓到一条大鱼！", label.Text)
    env:dispose()
  end)
end)
