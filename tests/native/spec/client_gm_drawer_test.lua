-- 开发试玩左侧可折叠 GM 抽屉行为与生命周期契约测试：
-- 覆盖安全门禁、折叠/展开、首次展开自动同步、4 个 Tab 全量交互、子 dock 卸载零泄漏、回显高亮、角标计数与销毁零残留。

local Host = require("tests.support.client_hud_host")
local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local GMView = require("client.views.gm")

describe("开发试玩左侧悬浮 GM 抽屉（GmDrawerView）", function()
  Host.use_globals({ save_debug = true })

  local function make_env(opts)
    opts = opts or {}
    local sent_gm, opened_modals = {}, {}
    local env
    env = Host.mount({
      initial_now = 100,
      height = opts.height,
      services = {
        send_gm = function(payload) sent_gm[#sent_gm + 1] = payload end,
        open_modal = function(id, payload)
          opened_modals[#opened_modals + 1] = id
          env.writer:open_modal(id, payload)
        end,
      },
      hud = { GMView.hud_spec(opts.spec_opts) },
      modals = { gm = GMView.modal_spec() },
    })
    env.sent_gm, env.opened_modals = sent_gm, opened_modals
    return env
  end

  it("安全门禁：debug_enabled 不为 true 时零节点挂载", function()
    GameCfg.Debug.Enabled = false
    local env = make_env({})
    assert.equals(0, #env.created)
    assert.is_nil(env:child("BtnGMDrawerToggle"))
    env:dispose()

    GameCfg.Debug.Enabled = true
    local env_override = make_env({ spec_opts = { debug_enabled = false } })
    assert.equals(0, #env_override.created)
    env_override:dispose()
  end)

  it("入口按钮避让 StatusTopLeft，首次展开自动 GetState，折叠显示锁计数角标", function()
    local env = make_env({ height = 886, spec_opts = { debug_enabled = true } })
    local layout = MainHudLayout.from_resolution({ x = 1920, y = 886 }, GameCfg.Items.ItemBarSlots)
    local toggle = env:child("BtnGMDrawerToggle")
    assert.equals(42, toggle.LocalZOrder)
    assert.equals("GM ▶", env:btn_text(toggle))
    assert.is_nil(env:child("PanelGMDrawer"))

    local toggle_rect = Host.rect_of(toggle)
    assert.is_false(Layout.overlaps(toggle_rect, layout.regions.StatusTopLeft.bounds))
    assert.is_false(Layout.overlaps(toggle_rect, layout.regions.HintTop.bounds))
    assert.is_false(Layout.overlaps(toggle_rect, layout.regions.QuestLeft.bounds))

    assert.is_true(env:click(toggle))
    assert.same({ action = "GetState" }, env.sent_gm[1])
    assert.equals("GM ◀", env:btn_text(toggle))
    local panel = env:child("PanelGMDrawer")
    assert.equals(40, panel.LocalZOrder)
    assert.equals(0.92, panel.Opacity)
    assert.is_true(panel.TouchEnabled and panel.SwallowTouchEnabled)

    env:ingest("GMResult", { ok = true, action = "SetAttrLock", locks = { god_mode = true, speed_mult = 2 } })
    assert.is_true(env:click("BtnGMDrawerCollapse"))
    assert.is_true(panel.Destroyed)
    assert.equals("GM(2) ▶", env:btn_text(toggle))

    local count_before = #env.sent_gm
    assert.is_true(env:click(toggle))
    assert.equals(count_before, #env.sent_gm)
    assert.is_true(env:click("BtnGMDrawerRefresh"))
    assert.same({ action = "GetState" }, env.sent_gm[#env.sent_gm])
    env:dispose()
  end)

  it("属性 Tab：属性锁切换与回显高亮、移速倍率、生存/攻击/货币按钮全量发包", function()
    local env = make_env({ spec_opts = { debug_enabled = true } })
    env:click("BtnGMDrawerToggle")

    assert.equals("○ 无敌", env:btn_text("BtnGMLock_god_mode"))
    env:click("BtnGMLock_god_mode")
    assert.same({ action = "SetAttrLock", key = "god_mode", value = true }, env.sent_gm[#env.sent_gm])
    env:click("BtnGMLock_lock_health")
    assert.same({ action = "SetAttrLock", key = "lock_health", value = true }, env.sent_gm[#env.sent_gm])

    env:ingest("GMResult", {
      ok = true, action = "SetAttrLock", attackBonus = 50,
      locks = { god_mode = true, lock_health = 80, speed_mult = 2 },
    })
    assert.equals("✓ 无敌", env:btn_text("BtnGMLock_god_mode"))
    assert.equals("✓ 锁血", env:btn_text("BtnGMLock_lock_health"))

    for _, step in ipairs({
      { "BtnGMLock_lock_health", { action = "SetAttrLock", key = "lock_health", value = false } },
      { "BtnGMSpeed_1_5", { action = "SetAttrLock", key = "speed_mult", value = 1.5 } },
      { "BtnGMFullRestore", { action = "FullRestore" } },
      { "BtnGMKillSelf", { action = "KillSelf" } },
      { "BtnGMResetLocks", { action = "ResetAttrLocks" } },
      { "BtnGMAtkAdd", { action = "AddAttack" } },
      { "BtnGMAtkBig", { action = "SetAttack", value = 150 } },
      { "BtnGMAtkReset", { action = "SetAttack", value = 0 } },
      { "BtnGMQuickCoinSmall", { action = "Coin", amount = 100 } },
      { "BtnGMQuickCoinLarge", { action = "Coin", amount = 6300 } },
      { "BtnGMQuickCoinSub", { action = "Coin", amount = -1000 } },
    }) do
      env:click(step[1])
      assert.same(step[2], env.sent_gm[#env.sent_gm], step[1])
    end
    env:dispose()
  end)

  it("切 Tab 经子 dock 销毁旧页面节点并断开连接，物品/存档/钓鱼 Tab 交互正常", function()
    local env = make_env({ spec_opts = { debug_enabled = true } })
    env:click("BtnGMDrawerToggle")
    local old_attr_btn = env:child("BtnGMLock_god_mode")
    assert.equals(1, old_attr_btn.OnClicked:Count())

    -- 物品 Tab
    env:click("BtnGMTabItem")
    env:assert_cleaned({ old_attr_btn }, false, "切物品 Tab")
    local first_bait = GmFramework.build_item_catalog().by_category.bait[1]
    env:click("BtnGMItemCat_bait")
    env:click("BtnGMItemQty_5")
    for _, step in ipairs({
      { "BtnGMItemSlot_1", { action = "Item", itemId = first_bait.id, count = 5 } },
      { "BtnGMClearBar", { action = "ClearInventory", scope = "itemBar" } },
      { "BtnGMClearBackpack", { action = "ClearInventory", scope = "backpack" } },
      { "BtnGMClearAll", { action = "ClearInventory", scope = "all" } },
    }) do
      env:click(step[1])
      assert.same(step[2], env.sent_gm[#env.sent_gm], step[1])
    end

    -- 存档 Tab
    local old_item_btn = env:child("BtnGMClearAll")
    env:click("BtnGMTabSave")
    env:assert_cleaned({ old_item_btn }, false, "切存档 Tab")

    env:ingest("GMResult", {
      ok = true, action = "GetState",
      status = { currentSlot = "qa1", nextSlot = "qa2", autosavePaused = true, revision = 7 },
    })
    local save_info = env:child("LabelGMSaveInfo").Text
    assert.matches("qa1", save_info, 1, true)
    assert.matches("qa2", save_info, 1, true)
    assert.matches("已暂停", save_info, 1, true)
    assert.equals("恢复自动存", env:btn_text("BtnGMDrawerAutosave"))

    for _, step in ipairs({
      { "BtnGMDrawerAutosave", { action = "SetAutosavePaused", paused = false } },
      { "BtnGMPreset_combat", { action = "ApplySavePreset", preset = "combat" } },
      { "BtnGMDrawerSave", { action = "SaveState" } },
      { "BtnGMDrawerRead", { action = "ReadState" } },
      { "BtnGMDrawerResetSave", { action = "ResetSave" } },
      { "BtnGMDrawerWipeSave", { action = "WipeSave" } },
      { "BtnGMSlot_qa1", { action = "SelectSaveSlot", slot = "qa1" } },
    }) do
      env:click(step[1])
      assert.same(step[2], env.sent_gm[#env.sent_gm], step[1])
    end

    -- 钓鱼 Tab 与高级弹窗入口
    env:click("BtnGMTabFish")
    env:click("BtnGMDrawerFish_1")
    assert.same({ action = "NextFish", fishId = "eel" }, env.sent_gm[#env.sent_gm])
    env:click("BtnGMDrawerFishNext")
    assert.matches("2/", env:child("LabelGMDrawerFishPage").Text, 1, true)
    env:click("BtnGMOpenAdvanced")
    assert.equals("gm", env.opened_modals[#env.opened_modals])
    assert.is_nil(env:child("PanelGMDrawer"))

    env.root:Destroy()
    env:assert_cleaned(env.created, false, "销毁后")
  end)
end)
