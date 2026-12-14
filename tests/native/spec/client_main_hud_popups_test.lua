-- #297-B3a 客户端主 HUD 武器栏/鱼饵栏及其展开浮层 Spoke 视图黑盒契约测试。
-- 失败方式先列：
--   1. 武器栏/鱼饵栏未按 MainHudLayout 排版或未随 ItemBarState 实时更新文案，或 EUIButton 误写 Color 属性；
--   2. 点击武器栏/鱼饵栏不能展开浮层、切换另一栏未互斥销毁旧候选格，或点击遮罩/再次点击自身无法关闭；
--   3. 点击浮层候选格未经 ItemBarAction 发送正确上行协议（operate attack / SelectBait / EatBait），或禁用项可被误触；
--   4. 重连重置或根 UI 销毁后遗留浮层/栏位节点，或按钮 OnClicked 信号连接未归零。

local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local Tokens = require("client.ui.tokens")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")

local WEAPON_KNIFE = "item135"
local WEAPON_PISTOL = "item137"

describe("Spoke 主 HUD 武器栏/鱼饵栏与展开浮层视图（#297-B3a）", function()
  Host.use_globals()

  local function mount_popups(opts)
    opts = opts or {}
    local res_fn = opts.get_resolution or function() return { x = 1920, y = opts.height or 1080 } end
    return Host.mount({
      initial_now = 100,
      height = opts.height,
      get_resolution = res_fn,
      touch_default = false,
      services = opts.services,
      hud = {
        MainHudEquipPopups.spec({
          get_resolution = res_fn,
          send_action = opts.send_action,
          send_operate = opts.send_operate,
        }),
      },
    })
  end

  it("武器栏与鱼饵栏按 MainHudLayout 排版并随 ItemBarState 实时渲染，且 EUIButton 不写 Color 属性", function()
    local env = mount_popups({})
    local ids = GameCfg.Items.Id

    assert.is_truthy(env.nodes.BaitBarLabel.Text:find("不挂", 1, true))
    assert.equals("", env.nodes.WeaponBarLabel.Text)
    assert.is_nil(env.nodes.WeaponBar.Color)
    assert.is_nil(env.nodes.BaitBar.Color)
    assert.is_true(env.nodes.WeaponBarLabel.LocalZOrder > env.nodes.WeaponBar.LocalZOrder)
    assert.is_true(env.nodes.BaitBarLabel.LocalZOrder > env.nodes.BaitBar.LocalZOrder)

    env:ingest("ItemBarState", {
      slotCount = 5, slots = {},
      weapons = { [WEAPON_KNIFE] = 1, [WEAPON_PISTOL] = 1 },
      selectedWeapon = WEAPON_KNIFE, held = { kind = "weapon", id = WEAPON_PISTOL },
      bait = { [ids.Worm] = 7, [ids.Sausage] = 2 }, selectedBait = ids.Worm,
    })

    local layout = MainHudLayout.compute({ width = 1920, height = 1080, itemBarSlots = 5 })
    Host.assert_at(env.nodes.WeaponBar, layout.rects.WeaponBar, "WeaponBar")
    Host.assert_at(env.nodes.WeaponBarLabel, Layout.inset(layout.rects.WeaponBar, 8, 8, 0), "WeaponBarLabel")
    Host.assert_at(env.nodes.BaitBar, layout.rects.BaitBar, "BaitBar")
    Host.assert_at(env.nodes.BaitBarLabel, Layout.inset(layout.rects.BaitBar, 8, 8, 0), "BaitBarLabel")

    assert.is_truthy(env.nodes.WeaponBarLabel.Text:gsub("\n", ""):find(GameCfg.Items.Definitions[WEAPON_PISTOL].Name, 1, true))
    assert.is_truthy(env.nodes.BaitBarLabel.Text:gsub("\n", ""):find(GameCfg.Items.Definitions[ids.Worm].Name, 1, true))
    assert.is_truthy(env.nodes.BaitBarLabel.Text:find("×7", 1, true))
    env:dispose()
  end)

  it("展开浮层、互斥切换与遮罩关闭均由 Phase+Dock 干净销毁旧节点", function()
    local env = mount_popups({})
    local ids = GameCfg.Items.Id
    env:ingest("ItemBarState", {
      slotCount = 8, slots = {},
      weapons = { [WEAPON_KNIFE] = 1, [WEAPON_PISTOL] = 0 }, selectedWeapon = WEAPON_KNIFE,
      bait = { [ids.Worm] = 3, [ids.Sausage] = 0, [ids.Duck] = 1 }, selectedBait = ids.Worm,
    })

    assert.is_nil(env.nodes.PopupDismiss)
    assert.is_nil(env.nodes.WeaponPopup)

    -- 1. 展开武器浮层（全屏收起层必须为纯 EUILayout）
    assert.is_true(Eui.click(env.nodes.WeaponBar))
    local dismiss = env.nodes.PopupDismiss
    local knife_btn, pistol_btn = env.nodes["WeaponPopupCell_" .. WEAPON_KNIFE], env.nodes["WeaponPopupCell_" .. WEAPON_PISTOL]
    assert.is_not_nil(dismiss)
    assert.equals("EUILayout", dismiss.Kind)
    assert.equals(Tokens.Z.HUD_POPUP_MASK, dismiss.LocalZOrder)
    assert.equals(Tokens.Z.HUD_POPUP_BG, env.nodes.WeaponPopup.LocalZOrder)
    assert.equals(Tokens.Z.HUD_POPUP_CONTENT, knife_btn.LocalZOrder)
    assert.equals("", knife_btn.ButtonText)
    assert.is_true(env.nodes.WeaponPopup.Visible and knife_btn.TouchEnabled)
    assert.is_false(env.nodes.BaitPopup.Visible or pistol_btn.TouchEnabled)
    assert.is_nil(knife_btn.Color)

    -- 2. 直接点击鱼饵栏：互斥切换，武器候选格立即销毁并断开连接
    assert.is_true(Eui.click(env.nodes.BaitBar))
    env:assert_cleaned({ knife_btn, pistol_btn }, false, "互斥切换")
    assert.is_false(env.nodes.WeaponPopup.Visible)
    assert.is_true(env.nodes.BaitPopup.Visible)
    local worm_btn, no_bait_btn, eat_worm_btn = env.nodes["BaitPopupCell_" .. ids.Worm], env.nodes.BaitPopupCell_NoBait, env.nodes.BaitPopupCell_EatWorm
    assert.is_true(worm_btn.TouchEnabled and no_bait_btn.TouchEnabled and eat_worm_btn.TouchEnabled)

    -- 3. 点击透明遮罩关闭浮层
    assert.is_true(Eui.click(dismiss))
    env:assert_cleaned({ dismiss, worm_btn, no_bait_btn, eat_worm_btn }, false, "遮罩关闭")

    -- 4. 再次点击武器栏展开，再点自身收起
    assert.is_true(Eui.click(env.nodes.WeaponBar))
    local dismiss2 = env.nodes.PopupDismiss
    assert.is_nil(dismiss2.Destroyed)
    assert.is_true(Eui.click(env.nodes.WeaponBar))
    assert.is_true(dismiss2.Destroyed)
    env:dispose()
  end)

  it("点击浮层候选格经默认 ItemBarAction 上行 RE 发送正确协议并自动收起，禁用项不触发", function()
    local services, sent = Host.mock_remote_services()
    local env = mount_popups({ services = services })
    local ids = GameCfg.Items.Id
    env:ingest("ItemBarState", {
      slotCount = 8, slots = {},
      weapons = { [WEAPON_KNIFE] = 1, [WEAPON_PISTOL] = 0 }, selectedWeapon = WEAPON_KNIFE,
      bait = { [ids.Worm] = 2, [ids.Sausage] = 0, [ids.Duck] = 1 }, selectedBait = ids.Worm,
    })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    assert.is_false(Eui.click(env.nodes["WeaponPopupCell_" .. WEAPON_PISTOL]))
    assert.equals(0, #sent)

    local weapon_dismiss = env.nodes.PopupDismiss
    assert.is_true(Eui.click(env.nodes["WeaponPopupCell_" .. WEAPON_KNIFE]))
    assert.same({ name = "ItemBarAction", payload = { action = "EquipWeapon", weapon = WEAPON_KNIFE } }, sent[1])
    assert.is_true(weapon_dismiss.Destroyed)

    for idx, step in ipairs({
      { cell = "BaitPopupCell_" .. ids.Duck, payload = { action = "SelectBait", value = ids.Duck } },
      { cell = "BaitPopupCell_NoBait", payload = { action = "SelectBait" } },
      { cell = "BaitPopupCell_EatWorm", payload = { action = "EatBait", value = ids.Worm } },
    }) do
      assert.is_true(Eui.click(env.nodes.BaitBar))
      assert.is_true(Eui.click(env.nodes[step.cell]))
      assert.same({ name = "ItemBarAction", payload = step.payload }, sent[idx + 1])
    end
    env:dispose()
  end)

  it("重连重置与根 UI 销毁后全部节点与信号连接归零", function()
    local env = mount_popups({})
    local ids = GameCfg.Items.Id
    env:ingest("ItemBarState", {
      slotCount = 8, slots = {},
      weapons = { [WEAPON_KNIFE] = 1 }, selectedWeapon = WEAPON_KNIFE,
      bait = { [ids.Worm] = 5 }, selectedBait = ids.Worm,
    })

    assert.is_true(Eui.click(env.nodes.WeaponBar))
    local first_batch = env:snapshot_created()
    assert.is_true(#first_batch >= 6)

    env.writer:reset_session("reconnect")
    env:assert_cleaned(first_batch, false, "重连后")
    assert.is_nil(env.nodes.WeaponBar.Destroyed)
    assert.equals(1, env.nodes.WeaponBar.OnClicked:Count())
    assert.equals(1, env.nodes.BaitBar.OnClicked:Count())

    env:ingest("ItemBarState", { slotCount = 8, slots = {}, weapons = { [WEAPON_KNIFE] = 1 }, bait = { [ids.Worm] = 2 } })
    assert.is_true(Eui.click(env.nodes.BaitBar))
    assert.is_nil(env.nodes.PopupDismiss.Destroyed)

    env.root_node:Destroy()
    env:assert_cleaned(env.created, false, "根 UI 销毁后")
  end)
end)
