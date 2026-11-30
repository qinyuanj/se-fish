-- CRAP 第 2 轮 slice-23：client/views/ground_loot_view.lua 拆分后的行为回归。
-- 拆分出的局部函数与驱动用例的对应关系：
--   nearest_id / rows_near / slice_now / effective_radius ← "pick_nearest 只取半径内最近一条"
--   aim_overlay_active / set_aim_flag / aim_pick         ← "蒙版点击优先走 on_pick 回调"
--   has_nearby_loot                                      ← 同两条用例里瞄准按钮的显隐
--   on_loot_result                                       ← "只有满包 LootResult 才提示"

local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local GroundLootView = require("client.views.ground_loot_view")

local function row(id, x, z)
  return { id = id, kind = "item", itemId = "tilapia", x = x, y = 0, z = z, warn = false }
end

local function slice(value)
  return { now = function() return value end }
end

local function node_named(env, name)
  for _, node in ipairs(env.created) do
    if not node.Destroyed and node.Name == name then return node end
  end
  return nil
end

local function mount(opts)
  opts = opts or {}
  local store, writer = ClientStore.new({ initial_now = 10 })
  local created, sent, notices, picked = {}, {}, {}, {}
  local services = {
    notify = function(text) notices[#notices + 1] = text end,
  }
  if not opts.no_overlay then
    services.set_overlay = function(id, active) writer:set_overlay(id, active) end
  end
  local view = RootView.mount(Eui.node({ Name = "UIRoot" }), store, {
    services = services,
    create_node = function(kind, props)
      local node = Eui.node(props or {})
      node.UnitType = kind
      created[#created + 1] = node
      return node
    end,
    hud = { GroundLootView.aim_toggle_spec({ radius = 2 }) },
    overlays = {
      aim_pickup = GroundLootView.aim_spec({
        send = opts.send and function(payload) sent[#sent + 1] = payload end or nil,
        on_pick = function(ctx) picked[#picked + 1] = GroundLootView.pick_nearest(ctx.store, 2) end,
        radius = 2,
      }),
    },
  })
  return {
    store = store, writer = writer, view = view,
    created = created, sent = sent, notices = notices, picked = picked,
  }
end

describe("地面掉落取最近（#CRAP slice-23）", function()
  it("pick_nearest 只取半径内最近一条，缺坐标或非法入参一律返回 nil", function()
    local store = {
      position = slice({ x = 0, y = 0, z = 0 }),
      loot = slice({ list = { row("far", 1.8, 0), row("near", 0.5, 0) } }),
    }
    -- 两条都在半径内：取最近而不是列表第一条
    assert.equals("near", GroundLootView.pick_nearest(store, 2))
    -- 收半径到只容得下最近一条
    assert.equals("near", GroundLootView.pick_nearest(store, 0.6))
    -- 再收半径到谁都不在范围内：best_id 保持 nil
    assert.is_nil(GroundLootView.pick_nearest(store, 0.4))
    -- 非表 store、缺位置、缺掉落、缺坐标的行
    assert.is_nil(GroundLootView.pick_nearest(nil, 2))
    assert.is_nil(GroundLootView.pick_nearest({}, 2))
    store.position = slice(nil)
    assert.is_nil(GroundLootView.pick_nearest(store, 2))
    store.position = slice({ x = 0, y = 0, z = 0 })
    store.loot = slice({ list = { row("no_position", nil, nil) } })
    assert.is_nil(GroundLootView.pick_nearest(store, 2))
  end)

  it("蒙版点击优先走 on_pick 回调并收起瞄准层，未配置 send 时不发协议消息", function()
    local env = mount()
    env.writer:ingest_event("LootState", { list = { row("far", 1.8, 0), row("near", 0.5, 0) } })
    env.writer:update_spatial({ x = 0, y = 0, z = 0 }, {})

    local toggle = node_named(env, "BtnAimPickup")
    assert.is_not_nil(toggle)
    assert.is_true(Eui.click(toggle))
    local mask = node_named(env, "AimPickupMask")
    assert.is_not_nil(mask)

    assert.is_true(Eui.click(mask))
    assert.same({ "near" }, env.picked)
    assert.equals(0, #env.sent)
    assert.is_nil(node_named(env, "AimPickupMask"))

    env.view:dispose()
  end)

  it("瞄准可用性跟随主 HUD 可见性与范围，离场后按钮与蒙版零残留", function()
    local env = mount()
    env.writer:update_spatial({ x = 0, y = 0, z = 0 }, {})
    -- 没有掉落：瞄准按钮不出现（has_nearby_loot 空列表分支）
    assert.is_nil(node_named(env, "BtnAimPickup"))

    env.writer:ingest_event("LootState", { list = { row("near", 0.5, 0) } })
    assert.is_not_nil(node_named(env, "BtnAimPickup"))

    -- 主 HUD 关屏：瞄准按钮收起（has_nearby_loot 的 hud_visible 分支）
    env.writer:set_hud_visible(false)
    assert.is_nil(node_named(env, "BtnAimPickup"))

    env.writer:set_hud_visible(true)
    assert.is_not_nil(node_named(env, "BtnAimPickup"))
    env.writer:set_overlay("aim_pickup", true)
    assert.is_not_nil(node_named(env, "AimPickupMask"))

    -- 离场：范围外清空掉落，按钮与蒙版同时消失
    env.writer:update_spatial({ x = 40, y = 0, z = 40 }, {})
    assert.is_nil(node_named(env, "BtnAimPickup"))
    assert.is_nil(node_named(env, "AimPickupMask"))

    env.view:dispose()
  end)

  it("只有满包 LootResult 才提示，其它频道与结果一律忽略", function()
    local env = mount()
    assert.is_true(env.writer:ingest_event("LootResult", { ok = true }))
    assert.is_true(env.writer:ingest_event("LootResult", { ok = false, reason = "gone" }))
    assert.is_true(env.writer:ingest_event("LootState", { list = {} }))
    assert.equals(0, #env.notices)

    assert.is_true(env.writer:ingest_event("LootResult", { ok = false, reason = "full" }))
    assert.same({ "背包已满" }, env.notices)

    env.view:dispose()
  end)
end)
