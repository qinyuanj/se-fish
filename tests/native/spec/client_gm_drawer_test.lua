-- 开发试玩左侧可折叠 GM 抽屉行为与生命周期契约测试：
-- 覆盖安全门禁、折叠/展开、首次展开自动同步、4 个 Tab 全量交互、子 dock 卸载零泄漏、回显高亮、角标计数与销毁零残留。

local Eui = require("tests.support.eui_double")
local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local MainHudLayout = require("client.rules.main_hud_layout")
local Layout = require("client.ui.layout")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GMView = require("client.views.gm_view")

local function btn_text(node)
  assert.is_not_nil(node)
  assert.equals("", node.ButtonText or "")
  local sub = node:FindFirstChild("LabelButtonText", false)
  assert.is_not_nil(sub, tostring(node.Name) .. " 缺少子 LabelButtonText")
  return sub.Text
end

local function make_env(opts)
  opts = opts or {}
  local store, writer = ClientStore.new({ initial_now = 100 })
  local root = Eui.node({ Name = "UIRoot" })
  local created = {}
  local sent_gm, opened_modals = {}, {}

  local view = RootView.mount(root, store, {
    services = {
      get_device_resolution = function() return { x = 1920, y = opts.height or 1080 } end,
      send_gm = function(payload) sent_gm[#sent_gm + 1] = payload end,
      open_modal = function(id, payload)
        opened_modals[#opened_modals + 1] = id
        writer:open_modal(id, payload)
      end,
      close_modal = function(id) writer:close_modal(id) end,
    },
    hud = { GMView.hud_spec(opts.spec_opts) },
    modals = { gm = GMView.modal_spec() },
    create_node = function(kind, props)
      props = props or {}
      local node = Eui.node({
        Kind = kind,
        Name = props.Name,
        Parent = props.Parent,
        Visible = props.Visible,
        Text = props.Text,
        Position = props.Position,
        Size = props.Size,
        Opacity = props.Opacity,
        LocalZOrder = props.LocalZOrder,
        TouchEnabled = props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton"),
        SwallowTouchEnabled = props.SwallowTouchEnabled,
      })
      for k, v in pairs(props) do
        if k ~= "Parent" and k ~= "Name" and k ~= "Visible" and k ~= "Position" and k ~= "Size"
            and k ~= "Opacity" and k ~= "LocalZOrder" and k ~= "TouchEnabled" and k ~= "SwallowTouchEnabled" then
          node[k] = v
        end
      end
      created[#created + 1] = node
      return node
    end,
  })
  assert.is_nil(view.root.fault)
  return {
    root = root,
    store = store,
    writer = writer,
    view = view,
    created = created,
    sent_gm = sent_gm,
    opened_modals = opened_modals,
    find = function(name) return root:FindFirstChild(name, true) end,
  }
end

describe("开发试玩左侧悬浮 GM 抽屉（GmDrawerView）", function()
  local saved_globals

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Vector4 = rawget(_G, "Vector4"),
      Color = rawget(_G, "Color"),
      debug_enabled = GameCfg.Debug.Enabled,
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_globals.Vector2
    _G.Vector4 = saved_globals.Vector4
    _G.Color = saved_globals.Color
    GameCfg.Debug.Enabled = saved_globals.debug_enabled
  end)

  it("安全门禁：debug_enabled 不为 true 时零节点挂载", function()
    GameCfg.Debug.Enabled = false
    local env = make_env({})
    assert.equals(0, #env.created)
    assert.is_nil(env.find("BtnGMDrawerToggle"))
    env.view:dispose()

    GameCfg.Debug.Enabled = true
    local env_override = make_env({ spec_opts = { debug_enabled = false } })
    assert.equals(0, #env_override.created)
    env_override.view:dispose()
  end)

  it("入口按钮避让 StatusTopLeft，首次展开自动 GetState，折叠显示锁计数角标", function()
    local env = make_env({ height = 886, spec_opts = { debug_enabled = true } })
    local layout = MainHudLayout.from_resolution({ x = 1920, y = 886 }, GameCfg.Items.ItemBarSlots)
    local toggle = env.find("BtnGMDrawerToggle")
    assert.is_not_nil(toggle)
    assert.equals(42, toggle.LocalZOrder)
    assert.equals("GM ▶", btn_text(toggle))
    assert.is_nil(env.find("PanelGMDrawer"))

    local toggle_rect = Layout.rect(toggle.Position.x, toggle.Position.y, toggle.Size.x, toggle.Size.y)
    assert.is_false(Layout.overlaps(toggle_rect, layout.regions.StatusTopLeft.bounds))
    assert.is_false(Layout.overlaps(toggle_rect, layout.regions.HintTop.bounds))
    assert.is_false(Layout.overlaps(toggle_rect, layout.regions.QuestLeft.bounds))

    -- 首次展开自动发 GetState
    assert.is_true(Eui.click(toggle))
    assert.same({ action = "GetState" }, env.sent_gm[1])
    assert.equals("GM ◀", btn_text(toggle))
    local panel = env.find("PanelGMDrawer")
    assert.is_not_nil(panel)
    assert.equals(40, panel.LocalZOrder)
    assert.equals(0.92, panel.Opacity)
    assert.is_true(panel.TouchEnabled)
    assert.is_true(panel.SwallowTouchEnabled)

    -- 服务端回包开启 2 个属性锁 -> 折叠后显示 GM(2) ▶
    env.writer:ingest_event("GMResult", {
      ok = true, action = "SetAttrLock",
      locks = { god_mode = true, speed_mult = 2 },
    })
    assert.is_true(Eui.click(env.find("BtnGMDrawerCollapse")))
    assert.is_true(panel.Destroyed)
    assert.equals("GM(2) ▶", btn_text(toggle))

    -- 二次展开不重复发初始 GetState，点刷新显式发 GetState
    local count_before = #env.sent_gm
    assert.is_true(Eui.click(toggle))
    assert.equals(count_before, #env.sent_gm)
    assert.is_true(Eui.click(env.find("BtnGMDrawerRefresh")))
    assert.same({ action = "GetState" }, env.sent_gm[#env.sent_gm])

    env.view:dispose()
  end)

  it("属性 Tab：属性锁切换与回显高亮、移速倍率、生存/攻击/货币按钮全量发包", function()
    local env = make_env({ spec_opts = { debug_enabled = true } })
    Eui.click(env.find("BtnGMDrawerToggle"))

    -- 初始未开启 -> 点击无敌与锁血
    assert.equals("○ 无敌", btn_text(env.find("BtnGMLock_god_mode")))
    Eui.click(env.find("BtnGMLock_god_mode"))
    assert.same({ action = "SetAttrLock", key = "god_mode", value = true }, env.sent_gm[#env.sent_gm])

    Eui.click(env.find("BtnGMLock_lock_health"))
    assert.same({ action = "SetAttrLock", key = "lock_health", value = true }, env.sent_gm[#env.sent_gm])

    -- 服务端确认开启后文案变 ✓，再点发送 false 关闭
    env.writer:ingest_event("GMResult", {
      ok = true, action = "SetAttrLock", attackBonus = 50,
      locks = { god_mode = true, lock_health = 80, speed_mult = 2 },
    })
    assert.equals("✓ 无敌", btn_text(env.find("BtnGMLock_god_mode")))
    assert.equals("✓ 锁血", btn_text(env.find("BtnGMLock_lock_health")))
    Eui.click(env.find("BtnGMLock_lock_health"))
    assert.same({ action = "SetAttrLock", key = "lock_health", value = false }, env.sent_gm[#env.sent_gm])

    -- 移速、生存、攻击、货币
    Eui.click(env.find("BtnGMSpeed_1_5"))
    assert.same({ action = "SetAttrLock", key = "speed_mult", value = 1.5 }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMFullRestore"))
    assert.same({ action = "FullRestore" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMKillSelf"))
    assert.same({ action = "KillSelf" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMResetLocks"))
    assert.same({ action = "ResetAttrLocks" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMAtkAdd"))
    assert.same({ action = "AddAttack" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMAtkBig"))
    assert.same({ action = "SetAttack", value = 150 }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMAtkReset"))
    assert.same({ action = "SetAttack", value = 0 }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMQuickCoinSmall"))
    assert.same({ action = "Coin", amount = 100 }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMQuickCoinLarge"))
    assert.same({ action = "Coin", amount = 6300 }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMQuickCoinSub"))
    assert.same({ action = "Coin", amount = -1000 }, env.sent_gm[#env.sent_gm])

    env.view:dispose()
  end)

  it("切 Tab 经子 dock 销毁旧页面节点并断开连接，物品/存档/钓鱼 Tab 交互正常", function()
    local env = make_env({ spec_opts = { debug_enabled = true } })
    Eui.click(env.find("BtnGMDrawerToggle"))
    local old_attr_btn = env.find("BtnGMLock_god_mode")
    assert.equals(1, old_attr_btn.OnClicked:Count())

    -- 切到物品 Tab：旧属性节点彻底销毁且连接归零
    Eui.click(env.find("BtnGMTabItem"))
    assert.is_true(old_attr_btn.Destroyed)
    assert.equals(0, old_attr_btn.OnClicked:Count())

    local catalog = GmFramework.build_item_catalog()
    Eui.click(env.find("BtnGMItemCat_bait"))
    Eui.click(env.find("BtnGMItemQty_5"))
    Eui.click(env.find("BtnGMItemSlot_1"))
    local first_bait = catalog.by_category.bait[1]
    assert.same({ action = "Item", itemId = first_bait.id, count = 5 }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMClearBar"))
    assert.same({ action = "ClearInventory", scope = "itemBar" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMClearBackpack"))
    assert.same({ action = "ClearInventory", scope = "backpack" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMClearAll"))
    assert.same({ action = "ClearInventory", scope = "all" }, env.sent_gm[#env.sent_gm])

    -- 切到存档 Tab
    local old_item_btn = env.find("BtnGMClearAll")
    Eui.click(env.find("BtnGMTabSave"))
    assert.is_true(old_item_btn.Destroyed)
    assert.equals(0, old_item_btn.OnClicked:Count())

    env.writer:ingest_event("GMResult", {
      ok = true, action = "GetState",
      status = { currentSlot = "qa1", nextSlot = "qa2", autosavePaused = true, revision = 7 },
    })
    assert.matches("qa1", env.find("LabelGMSaveInfo").Text, 1, true)
    assert.matches("qa2", env.find("LabelGMSaveInfo").Text, 1, true)
    assert.matches("已暂停", env.find("LabelGMSaveInfo").Text, 1, true)
    assert.equals("恢复自动存", btn_text(env.find("BtnGMDrawerAutosave")))

    Eui.click(env.find("BtnGMDrawerAutosave"))
    assert.same({ action = "SetAutosavePaused", paused = false }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMPreset_combat"))
    assert.same({ action = "ApplySavePreset", preset = "combat" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMDrawerSave"))
    assert.same({ action = "SaveState" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMDrawerRead"))
    assert.same({ action = "ReadState" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMDrawerResetSave"))
    assert.same({ action = "ResetSave" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMSlot_qa1"))
    assert.same({ action = "SelectSaveSlot", slot = "qa1" }, env.sent_gm[#env.sent_gm])

    -- 切到钓鱼 Tab 并验证高级弹窗入口
    Eui.click(env.find("BtnGMTabFish"))
    Eui.click(env.find("BtnGMDrawerFish_1"))
    assert.same({ action = "NextFish", fishId = "eel" }, env.sent_gm[#env.sent_gm])
    Eui.click(env.find("BtnGMDrawerFishNext"))
    assert.matches("2/", env.find("LabelGMDrawerFishPage").Text, 1, true)
    Eui.click(env.find("BtnGMOpenAdvanced"))
    assert.equals("gm", env.opened_modals[#env.opened_modals])
    assert.is_nil(env.find("PanelGMDrawer"))

    -- 根 UI 销毁零残留
    env.root:Destroy()
    for _, node in ipairs(env.created) do
      assert.is_true(node.Destroyed, "销毁后不得残留: " .. tostring(node.Name))
      if node.OnClicked then assert.equals(0, node.OnClicked:Count()) end
    end
  end)
end)
