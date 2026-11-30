-- 切片 37：client.views.main_hud_backpack_panel 的 on_slot_touch_ended 拆分后的行为测试。
-- 失败方式先列：
--   1. HUD 不可见或拖拽源已失效时仍发 MoveSlot；
--   2. 拖拽源指向别的容器 / 别的格位（期间背包被拖动过）时误判为同一次拖拽；
--   3. 抬起坐标读不到、或起点坐标缺失时越界取字段；
--   4. 位移未越过 10px 阈值（只抖了一下）就当成拖拽，或落点没做查询；
--   5. 落点为 nil、或落点就是原格位时发 MoveSlot；
--   6. 命中时 drag_handled 没记录、MoveSlot 参数（from/index/target/slot）写错。

local GameCfg = require("common.game_cfg")
local MainHudBackpackPanel = require("client.views.main_hud_backpack_panel")

local BACKPACK = GameCfg.Items.ContainerId.Backpack
local OTHER_CONTAINER = "other-container"

-- 视图替身：只补齐 on_slot_touch_ended 用到的三个入口。
local function make_view(opts)
  opts = opts or {}
  local view = {
    sent = {},
    queries = {},
    ctx = {
      store = {
        hud_visible = {
          now = function() return opts.hud_visible ~= false end,
        },
      },
    },
  }
  function view:slot_at_position(pos)
    self.queries[#self.queries + 1] = pos
    return opts.target
  end
  -- 真实视图按点号调用：view.send_action("MoveSlot", payload)
  function view.send_action(name, args)
    view.sent[#view.sent + 1] = { name = name, args = args }
  end
  return view
end

local function make_panel(view)
  return MainHudBackpackPanel.new(view, {}, {})
end

local function item_state(index, calls)
  return {
    now = function()
      if calls then calls[#calls + 1] = index end
      return { index = index }
    end,
  }
end

local function drag_source(overrides)
  local source = { container = BACKPACK, index = 3, began = { x = 100, y = 100 } }
  for key, value in pairs(overrides or {}) do
    source[key] = value
  end
  return source
end

local function touch_at(x, y)
  return { EndedPosition = { x = x, y = y } }
end

describe("背包面板 on_slot_touch_ended：拖拽判定与 MoveSlot（切片 37）", function()
  it("HUD 不可见时直接返回，不发 MoveSlot", function()
    local view = make_view({ hud_visible = false })
    local panel = make_panel(view)
    panel.drag_source = drag_source()
    panel:on_slot_touch_ended(touch_at(300, 300), item_state(3))
    assert.is_true(#view.sent == 0)
    assert.is_nil(panel.drag_source, "拖拽源应被消费掉")
  end)

  it("拖拽源为空时不发 MoveSlot，但仍读取当前格位", function()
    local view = make_view({})
    local panel = make_panel(view)
    local calls = {}
    panel:on_slot_touch_ended(touch_at(300, 300), item_state(3, calls))
    assert.same({ 3 }, calls)
    assert.is_true(#view.sent == 0)
  end)

  it("拖拽源不在背包容器时不发 MoveSlot", function()
    local view = make_view({})
    local panel = make_panel(view)
    panel.drag_source = drag_source({ container = OTHER_CONTAINER })
    panel:on_slot_touch_ended(touch_at(300, 300), item_state(3))
    assert.is_true(#view.sent == 0)
  end)

  it("期间背包发生过变化（索引不同）时不发 MoveSlot", function()
    local view = make_view({})
    local panel = make_panel(view)
    panel.drag_source = drag_source({ index = 3 })
    panel:on_slot_touch_ended(touch_at(300, 300), item_state(4))
    assert.is_true(#view.sent == 0)
  end)

  it("抬起坐标读不到时不发 MoveSlot", function()
    local view = make_view({})
    local panel = make_panel(view)
    panel.drag_source = drag_source()
    panel:on_slot_touch_ended({}, item_state(3))
    assert.is_true(#view.sent == 0)
  end)

  it("起点坐标缺失时不发 MoveSlot", function()
    local view = make_view({})
    local panel = make_panel(view)
    panel.drag_source = drag_source({ began = nil })
    panel:on_slot_touch_ended(touch_at(300, 300), item_state(3))
    assert.is_true(#view.sent == 0)
  end)

  it("位移未越过阈值时不算拖拽，也不查落点", function()
    local view = make_view({ target = { container = OTHER_CONTAINER, index = 1 } })
    local panel = make_panel(view)
    panel.drag_source = drag_source({ began = { x = 100, y = 100 } })
    panel:on_slot_touch_ended(touch_at(109, 109), item_state(3))
    assert.is_true(#view.sent == 0)
    assert.is_true(#view.queries == 0, "未越过阈值不应查询落点")
  end)

  it("横向越过阈值但落点为空时不发 MoveSlot", function()
    local view = make_view({ target = nil })
    local panel = make_panel(view)
    panel.drag_source = drag_source({ began = { x = 100, y = 100 } })
    panel:on_slot_touch_ended(touch_at(110, 100), item_state(3))
    assert.is_true(#view.queries == 1, "越过阈值后应查询落点")
    assert.is_true(#view.sent == 0)
  end)

  it("纵向越过阈值但落点仍是原格位时不发 MoveSlot", function()
    local view = make_view({ target = { container = BACKPACK, index = 3 } })
    local panel = make_panel(view)
    panel.drag_source = drag_source({ began = { x = 100, y = 100 } })
    panel:on_slot_touch_ended(touch_at(100, 125), item_state(3))
    assert.is_true(#view.sent == 0)
  end)

  it("落到别的容器时发 MoveSlot 并记录已处理", function()
    local view = make_view({ target = { container = OTHER_CONTAINER, index = 5 } })
    local panel = make_panel(view)
    panel.drag_source = drag_source({ container = BACKPACK, index = 3, began = { x = 100, y = 100 } })
    panel:on_slot_touch_ended(touch_at(100, 130), item_state(3))
    assert.is_true(#view.sent == 1)
    assert.same("MoveSlot", view.sent[1].name)
    assert.same({ from = BACKPACK, index = 3, target = OTHER_CONTAINER, slot = 5 }, view.sent[1].args)
    assert.same({ index = 3, valid = true }, panel.drag_handled)
  end)

  it("落到背包内另一格位时同样发 MoveSlot", function()
    local view = make_view({ target = { container = BACKPACK, index = 7 } })
    local panel = make_panel(view)
    panel.drag_source = drag_source({ container = BACKPACK, index = 3, began = { x = 100, y = 100 } })
    panel:on_slot_touch_ended(touch_at(130, 100), item_state(3))
    assert.is_true(#view.sent == 1)
    assert.same({ from = BACKPACK, index = 3, target = BACKPACK, slot = 7 }, view.sent[1].args)
    assert.same({ index = 3, valid = true }, panel.drag_handled)
  end)
end)
