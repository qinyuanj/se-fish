-- 开发 GM 框架跨端端到端闭环测试（Client UI -> GMAction -> PlayerGM -> GMResult -> ClientStore -> UI）：
-- 验证不依赖手工 mock 协议回包，真实串联客户端抽屉与服务端权威状态。

local Eui = require("tests.support.eui_double")
local EconomyWorld = require("tests.support.economy_world")
local GmFramework = require("common.rules.gm_framework")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GMView = require("client.views.gm_view")

local function btn_text(node)
  local sub = node and node:FindFirstChild("LabelButtonText", false)
  return sub and sub.Text or nil
end

local function make_e2e_env()
  local world = EconomyWorld.new()
  local store, writer = ClientStore.new({ initial_now = 100 })
  local root = Eui.node({ Name = "UIRoot" })

  local view = RootView.mount(root, store, {
    services = {
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
      send_gm = function(payload)
        local before = #world.events
        world:request("GMAction", payload)
        for i = before + 1, #world.events do
          local ev = world.events[i]
          if ev.name == "GMResult" then
            writer:ingest_event("GMResult", ev.value)
          end
        end
      end,
      open_modal = function(id, payload) writer:open_modal(id, payload) end,
      close_modal = function(id) writer:close_modal(id) end,
    },
    hud = { GMView.hud_spec({ debug_enabled = true }) },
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
      return node
    end,
  })
  assert.is_nil(view.root.fault)
  return {
    world = world,
    store = store,
    writer = writer,
    view = view,
    root = root,
    find = function(name) return root:FindFirstChild(name, true) end,
  }
end

describe("开发 GM 框架跨端端到端闭环（Client 抽屉 <-> Server 权威）", function()
  local saved_globals, env

  before_each(function()
    saved_globals = {
      Vector2 = rawget(_G, "Vector2"),
      Vector4 = rawget(_G, "Vector4"),
      Color = rawget(_G, "Color"),
    }
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
    _G.Color = { New = function(...) return { ... } end }
    env = make_e2e_env()
  end)

  after_each(function()
    if env and env.view then env.view:dispose() end
    if env and env.world then env.world:tear_down() end
    env = nil
    _G.Vector2 = saved_globals.Vector2
    _G.Vector4 = saved_globals.Vector4
    _G.Color = saved_globals.Color
  end)

  it("抽屉操作真实驱动服务端属性锁、物品生成、存档预设与自动存开关并回显 UI", function()
    local toggle = env.find("BtnGMDrawerToggle")
    assert.equals("GM ▶", btn_text(toggle))

    -- 1. 首次展开自动发 GetState 同步状态
    assert.is_true(Eui.click(toggle))
    local status_label = env.find("LabelGMDrawerStatus")
    assert.is_truthy(status_label.Text:find("成功：", 1, true))

    -- 2. 属性 Tab：开启无敌 + 切换 2x 移速
    assert.is_true(Eui.click(env.find("BtnGMLock_god_mode")))
    assert.is_true(Eui.click(env.find("BtnGMSpeed_2")))
    local tree = env.world.runtime:get_player_tree(env.world.player.UserId)
    assert.is_true(tree.states.gm_locks:now().god_mode)
    assert.equals(2, tree.states.gm_locks:now().speed_mult)
    assert.equals("✓ 无敌", btn_text(env.find("BtnGMLock_god_mode")))

    -- 收起后折叠角标应反映 2 项已激活属性锁
    assert.is_true(Eui.click(env.find("BtnGMDrawerCollapse")))
    assert.equals("GM(2) ▶", btn_text(toggle))
    assert.is_true(Eui.click(toggle))

    -- 3. 物品 Tab：切到鱼饵类、选数量 ×10 并生成第一个鱼饵，随后全清包
    assert.is_true(Eui.click(env.find("BtnGMTabItem")))
    assert.is_true(Eui.click(env.find("BtnGMItemCat_bait")))
    assert.is_true(Eui.click(env.find("BtnGMItemQty_10")))
    local first_slot = env.find("BtnGMItemSlot_1")
    assert.is_true(first_slot.Visible)
    assert.is_true(Eui.click(first_slot))
    local data = env.world.data
    local total_bait = 0
    for _, n in pairs(data.data.Bait) do total_bait = total_bait + n end
    assert.is_true(total_bait >= 10)

    assert.is_true(Eui.click(env.find("BtnGMClearAll")))
    assert.same({}, data.data.Bait)

    -- 4. 存档 Tab：套用“富豪满配”预设，自动暂停自动存并同步文案，随后手动恢复自动存
    assert.is_true(Eui.click(env.find("BtnGMTabSave")))
    assert.is_true(Eui.click(env.find("BtnGMPreset_rich")))
    local rich = GmFramework.get_save_preset("rich")
    assert.equals(rich.coin, data.data.FishCoin)
    assert.equals(rich.upgrade_level, data.data.upgrade_level)
    assert.is_true(env.world.save:status(env.world.player.UserId).autosavePaused)
    assert.equals("恢复自动存", btn_text(env.find("BtnGMDrawerAutosave")))
    assert.is_truthy(env.find("LabelGMSaveInfo").Text:find("已暂停", 1, true))

    assert.is_true(Eui.click(env.find("BtnGMDrawerAutosave")))
    assert.is_false(env.world.save:status(env.world.player.UserId).autosavePaused)
    assert.equals("暂停自动存", btn_text(env.find("BtnGMDrawerAutosave")))
  end)
end)
