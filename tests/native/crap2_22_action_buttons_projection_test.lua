-- slice-22（CRAP 归零）补充测试：主 HUD 动作键投影与交互拆分出来的分支。
-- 锁的行为契约（拆分支前后一致，见 #412）：
--   1. 模式判定优先级：相位（上钩 / 收线中 / 上岸 / 放下）> 特殊道具效果 > 选中格（食物优先于鱼竿）> none；
--   2. 文案：收竿 / 已上岸 / 放下 / 抛竿 / 点击收线 / 长按飞行 / 原子吐息 / 吐息冷却 N秒 / 吃·使用（未手持加「手持」）；
--   3. 点击分发：吐息只在哥斯拉冷却好时发出、收线只在收线窗口内点得动、食物与鱼竿按选中格上行、其余相位直发 Cast。
-- 断言只走公开入口（resolve_mode / Behavior.action_view_state / Behavior.on_action_clicked），不碰文件内局部函数。

local GameCfg = require('common.game_cfg')
local Projection = require('client.views.main_hud_action_buttons_projection')

local resolve_mode = Projection.resolve_mode
local Behavior = Projection.Behavior

-- 样本物品从真实定义表里挑，避免把测试绑死在某个物品 id 上。
local function find_item_id(predicate)
  for item_id, def in pairs(GameCfg.Items.Definitions) do
    if type(def) == "table" and predicate(def) then
      return item_id
    end
  end
  return nil
end

local FOOD_ID = find_item_id(function(def) return type(def.EatPercent) == "number" and type(def.Name) == "string" end)
local POTION_ID = find_item_id(function(def) return GameCfg.Items.is_potion(def) and type(def.Name) == "string" end)
local ROD_ID = find_item_id(function(def) return type(def.Level) == "number" and type(def.Name) == "string" end)

-- 选中格夹具：selectedSlot 指向 slots 里的一格，held 表示手上拿着什么。
local function bar(item_id, options)
  options = options or {}
  local slot = options.slot or 1
  local selected = slot
  if options.select == false then
    selected = nil
  end
  return {
    selectedSlot = selected,
    slots = { [slot] = { itemId = item_id, count = 1, mult = 1 } },
    held = options.held,
  }
end

local function held_on(slot)
  return { kind = "slot", slot = slot }
end

-- 假 handle：只实现投影与点击会用到的那几项。
local function fake_handle(options)
  options = options or {}
  local handle = {
    sent = {},
    interactive = options.interactive ~= false,
    breath = options.breath or 0,
    ctx = {
      store = {
        item_bar = { now = function() return options.item_bar end },
        cast = { now = function() return options.cast end },
        special_item = { now = function() return options.special_item end },
      },
    },
  }
  function handle:is_interactive() return self.interactive end
  function handle:breath_remaining() return self.breath end
  function handle:current_reel_active() return options.reel_active == true end
  -- 生产里 send_* / on_reel_click 是单参闭包字段，这里按同样约定记下发出的消息。
  handle.send_special = function(payload) handle.sent[#handle.sent + 1] = { "special", payload } end
  handle.send_cast = function(action, extra) handle.sent[#handle.sent + 1] = { "cast", action, extra } end
  handle.send_operate = function(payload) handle.sent[#handle.sent + 1] = { "operate", payload } end
  handle.on_reel_click = function(session) handle.sent[#handle.sent + 1] = { "reel", session } end
  return handle
end

describe("主 HUD 动作键投影拆分后的分支", function()
  before_each(function()
    assert.is_true(FOOD_ID ~= nil, "物品表里应有可食用物品")
    assert.is_true(POTION_ID ~= nil, "物品表里应有属性药水")
    assert.is_true(ROD_ID ~= nil, "物品表里应有带 Level 的鱼竿")
  end)

  it("test_resolve_mode_prefers_phase_then_special_then_selection", function()
    local food_bar = bar(FOOD_ID)

    -- 相位优先：上钩 / 收线中（cast、unhooked）/ 上岸，都不看选中格与特殊道具
    local mode, phase = resolve_mode(food_bar, { phase = "hooked" }, { effect = "wings" })
    assert.are.equal("hooked", mode)
    assert.are.equal("hooked", phase)
    assert.are.equal("lineOut", resolve_mode(food_bar, { phase = "cast" }, nil))
    assert.are.equal("lineOut", resolve_mode(food_bar, { phase = "unhooked" }, nil))
    assert.are.equal("landed", resolve_mode(food_bar, { phase = "landed" }, nil))

    -- 放下：idle 且手里拿着东西（holding 为 0 也算）
    assert.are.equal("drop", resolve_mode(food_bar, { phase = "idle", holding = 0 }, nil))

    -- 相位没定论时特殊道具说话，但手里拿着东西时仍然先放下
    local special_mode, special_phase, special_effect = resolve_mode(food_bar, { phase = "idle" }, { effect = "godzilla" })
    assert.are.equal("special", special_mode)
    assert.are.equal("idle", special_phase)
    assert.are.equal("godzilla", special_effect)
    assert.are.equal("drop", resolve_mode(food_bar, { phase = "idle", holding = {} }, { effect = "godzilla" }))

    -- 再退到选中格：食物优先于鱼竿
    assert.are.equal("food", resolve_mode(food_bar, { phase = "idle" }, nil))
    assert.are.equal("rod", resolve_mode(bar(ROD_ID), nil, nil))
    assert.are.equal("none", resolve_mode(nil, nil, nil))
    assert.are.equal("none", resolve_mode(bar(ROD_ID, { select = false }), nil, nil))
  end)

  it("test_action_view_state_maps_simple_modes_and_reel_window", function()
    local handle = fake_handle()

    assert.same({ true, true, "收竿" }, { Behavior.action_view_state(handle, nil, "lineOut", nil, false) })
    assert.same({ true, false, "已上岸" }, { Behavior.action_view_state(handle, nil, "landed", nil, false) })
    assert.same({ true, true, "放下" }, { Behavior.action_view_state(handle, nil, "drop", nil, false) })
    assert.same({ true, true, "抛竿" }, { Behavior.action_view_state(handle, nil, "rod", nil, false) })

    -- 收线：文案恒定，可用态跟收线窗口走
    assert.same({ true, true, "点击收线" }, { Behavior.action_view_state(handle, nil, "hooked", nil, true) })
    assert.same({ true, false, "点击收线" }, { Behavior.action_view_state(handle, nil, "hooked", nil, false) })

    -- 未知模式：整块隐藏，文案仍是默认的「使用」
    assert.same({ false, false, "使用" }, { Behavior.action_view_state(handle, nil, "none", nil, false) })
  end)

  it("test_special_view_state_covers_wings_godzilla_and_others", function()
    local handle = fake_handle()
    assert.same({ true, true, "长按飞行" }, { Behavior.action_view_state(handle, nil, "special", "wings", false) })

    handle.breath = 3.2
    assert.same({ true, false, "吐息冷却 4秒" }, { Behavior.action_view_state(handle, nil, "special", "godzilla", false) })

    handle.breath = 0
    assert.same({ true, true, "原子吐息" }, { Behavior.action_view_state(handle, nil, "special", "godzilla", false) })

    -- 其余特殊效果常亮但不改文案与可用态
    assert.same({ true, nil, nil }, { Behavior.action_view_state(handle, nil, "special", nil, false) })
    assert.same({ true, nil, nil }, { Behavior.action_view_state(handle, nil, "special", "cooldown", false) })
  end)

  it("test_food_view_state_uses_verb_and_held_prefix", function()
    local handle = fake_handle()
    local food_name = GameCfg.Items.Definitions[FOOD_ID].Name
    local potion_name = GameCfg.Items.Definitions[POTION_ID].Name

    local _, _, text = Behavior.action_view_state(handle, bar(FOOD_ID, { held = held_on(1) }), "food", nil, false)
    assert.are.equal("吃" .. food_name, text)

    local _, _, held_text = Behavior.action_view_state(handle, bar(FOOD_ID, { held = held_on(2) }), "food", nil, false)
    assert.are.equal("手持" .. food_name, held_text)

    local _, _, potion_text = Behavior.action_view_state(handle, bar(POTION_ID, { held = held_on(1) }), "food", nil, false)
    assert.are.equal("使用" .. potion_name, potion_text)

    local _, _, potion_held = Behavior.action_view_state(handle, bar(POTION_ID), "food", nil, false)
    assert.are.equal("手持" .. potion_name, potion_held)
  end)

  it("test_on_action_clicked_dispatches_by_resolved_mode", function()
    -- 不可交互时一律不发
    local locked = fake_handle({ interactive = false, item_bar = bar(FOOD_ID), cast = { phase = "cast" } })
    Behavior.on_action_clicked(locked)
    assert.are.equal(0, #locked.sent)

    -- 吐息：哥斯拉且冷却好才发
    local breath = fake_handle({ special_item = { effect = "godzilla" }, breath = 0 })
    Behavior.on_action_clicked(breath)
    assert.same({ { "special", { action = "breath" } } }, breath.sent)

    local cooling = fake_handle({ special_item = { effect = "godzilla" }, breath = 5 })
    Behavior.on_action_clicked(cooling)
    assert.are.equal(0, #cooling.sent)

    local wings = fake_handle({ special_item = { effect = "wings" } })
    Behavior.on_action_clicked(wings)
    assert.are.equal(0, #wings.sent)

    -- 收线：只在窗口内点得动
    local reel = fake_handle({ cast = { phase = "hooked", reelSession = "s1" }, reel_active = true })
    Behavior.on_action_clicked(reel)
    assert.same({ { "reel", "s1" } }, reel.sent)

    local reel_closed = fake_handle({ cast = { phase = "hooked", reelSession = "s1" } })
    Behavior.on_action_clicked(reel_closed)
    assert.are.equal(0, #reel_closed.sent)

    -- 相位直发：收竿 / 放下
    local reel_in = fake_handle({ cast = { phase = "cast" } })
    Behavior.on_action_clicked(reel_in)
    assert.same({ { "cast", "Reel" } }, reel_in.sent)

    local drop = fake_handle({ cast = { phase = "idle", holding = {} } })
    Behavior.on_action_clicked(drop)
    assert.same({ { "cast", "Drop" } }, drop.sent)

    -- 选中格：食物按 eat 上行、鱼竿按 Cast 上行
    local food = fake_handle({ item_bar = bar(FOOD_ID, { slot = 2 }) })
    Behavior.on_action_clicked(food)
    assert.same({ { "operate", { op = "eat", slot = 2 } } }, food.sent)

    local rod = fake_handle({ item_bar = bar(ROD_ID, { slot = 3 }) })
    Behavior.on_action_clicked(rod)
    assert.same({ { "cast", "Cast", { slot = 3, itemId = ROD_ID } } }, rod.sent)

    -- 没有选中格、也不是任何相位：什么都不发
    local idle = fake_handle()
    Behavior.on_action_clicked(idle)
    assert.are.equal(0, #idle.sent)
  end)
end)
