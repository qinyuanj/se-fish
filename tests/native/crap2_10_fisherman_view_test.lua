-- slice-10 定向用例：钉住 `client/views/fisherman_view.lua` 拆分出的辅助路径。
-- 覆盖点：交付结果文案的四条成功分支与三条失败分支、抢救忙碌提示、
-- 交付事件的通道/载荷/失败守卫、喂食脉冲的帧递减与结束复位、
-- 模型缩放失败后摘除、清理时还原基准缩放（跳过无 unit/baseScale 的模型）、
-- 气泡条目的邻近与独占过滤、气泡键格式、选项归一。
-- 只挂载 spec（假 scope + 假 ctx），真 State 与真 ViewUtil 参与，不复制 RootView 脚手架。
local ZoneMarkers = require('common.zone_markers')
local GameCfg = require('common.game_cfg')
local FishermanView = require('client.views.fisherman_view')

local function vec(x, y, z) return { x = x, y = y, z = z } end

local function has(text, part)
  return type(text) == 'string' and text:find(part, 1, true) ~= nil
end

--- 只实现 spec 用到的三项作用域能力：事件订阅、相位帧、清理。
local function fake_scope()
  local scope = { events = {}, phases = {}, cleanups = {} }
  function scope:subscribe(_, fn) self.events[#self.events + 1] = fn end
  function scope:phase(name, _, body)
    local phase = { frames = {} }
    function phase:subscribe(_, fn) self.frames[#self.frames + 1] = fn end
    body(phase)
    self.phases[name] = phase
  end
  function scope:on_cleanup(fn) self.cleanups[#self.cleanups + 1] = fn end
  function scope:fire(event)
    for _, fn in ipairs(self.events) do fn(event) end
  end
  function scope:frame()
    for _, phase in pairs(self.phases) do
      for _, fn in ipairs(phase.frames) do fn() end
    end
  end
  function scope:cleanup()
    for _, fn in ipairs(self.cleanups) do fn() end
  end
  return scope
end

describe('钓鱼佬视图（slice-10 拆分路径）', function()
  local old_vector, old_print, saved_ready, saved_positions, logs
  before_each(function()
    old_vector, old_print = rawget(_G, 'Vector3'), rawget(_G, 'print')
    saved_ready, saved_positions = ZoneMarkers.ready, ZoneMarkers.anchor_positions
    _G.Vector3 = { New = function(x, y, z) return vec(x, y, z) end }
    logs = {}
    _G.print = function(...) logs[#logs + 1] = table.concat({ ... }, ' ') end
    ZoneMarkers.ready = true
    ZoneMarkers.anchor_positions = {}
  end)
  after_each(function()
    ZoneMarkers.ready, ZoneMarkers.anchor_positions = saved_ready, saved_positions
    _G.Vector3, _G.print = old_vector, old_print
  end)

  local function mount_presentation(options, notify)
    local toasts = {}
    local ctx = {
      store = {},
      clock = {},
      services = { notify = notify or function(text) toasts[#toasts + 1] = text end },
    }
    local scope = fake_scope()
    FishermanView.presentation_spec(options).mount(scope, ctx)
    return scope, toasts
  end

  it('test_feeding_result_texts', function()
    local cases = {
      { payload = { ok = true, achievement = { id = 1 } }, expect = '交付完成：解锁新成果' },
      { payload = { ok = true, exchange = { from = '小鱼', to = '小鱼干' } }, expect = '交付完成：小鱼 → 小鱼干' },
      { payload = { ok = true, coins = 3 }, expect = '喂食成功，获得 3 金币' },
      { payload = { ok = true, coins = 0 }, expect = nil },
      { payload = { ok = true }, expect = nil },
      { payload = { ok = false, reason = 'nothing' }, expect = '未选中可喂食物品' },
      { payload = { ok = false, reason = 'full' }, expect = '交付失败：产物需要背包空位' },
      { payload = { ok = false, reason = 'other' }, expect = nil },
    }
    for _, case in ipairs(cases) do
      local scope, toasts = mount_presentation({})
      scope:fire({ channel = 'InteractResult', payload = case.payload })
      if case.expect == nil then
        assert.same(0, #toasts, '不该出文案：' .. tostring(case.payload.reason))
      else
        assert.same(case.expect, toasts[1])
        assert.same(1, #toasts)
      end
    end
  end)

  it('test_rescue_busy_notice_comes_first', function()
    local scope, toasts = mount_presentation({})
    scope:fire({ channel = 'InteractResult', payload = { ok = false, action = GameCfg.Rescue.Action, reason = 'busy' } })
    assert.same({ '正在抢救中' }, toasts)
    scope:fire({ channel = 'InteractResult', payload = { ok = false, action = 'Feed', reason = 'busy' } })
    assert.same(1, #toasts) -- 喂食忙碌没有专属文案
  end)

  it('test_interact_event_guards_and_pulse_start', function()
    local shared = {}
    local scope = mount_presentation({ shared = shared })
    scope:fire({ channel = 'Other', payload = { ok = true, coins = 5 } })
    scope:fire({ channel = 'InteractResult', payload = 'not-a-table' })
    scope:fire({ channel = 'InteractResult' })
    assert.is_nil(shared.pulse_left)
    scope:fire({ channel = 'InteractResult', payload = { ok = false, reason = 'nothing' } })
    assert.is_nil(shared.pulse_left) -- 失败事件不起脉冲
    scope:fire({ channel = 'InteractResult', payload = { ok = true, coins = 1 } })
    assert.same(20, shared.pulse_left)
  end)

  it('test_pulse_frames_scale_and_settle_back', function()
    local unit = { Scale = vec(2, 2, 2) }
    local models = { [3] = { unit = unit, baseScale = vec(2, 2, 2) } }
    local shared = { last_feed_index = 3 }
    local scope = mount_presentation({ shared = shared, models = models })
    scope:frame() -- 空闲帧只复位，不缩放
    assert.same(vec(2, 2, 2), unit.Scale)
    shared.pulse_left = 20
    local peak = 0
    for _ = 1, 20 do
      scope:frame()
      peak = math.max(peak, unit.Scale.x)
    end
    assert.is_true(peak > 2.05)
    assert.is_true(math.abs(unit.Scale.x - 2) < 1e-6) -- 走满 20 帧回到基准
    assert.same(0, shared.pulse_left)
    scope:frame() -- 再来的空闲帧仍只复位
    assert.is_true(math.abs(unit.Scale.x - 2) < 1e-6)
  end)

  it('test_pulse_uses_default_base_scale_and_skips_missing_model', function()
    local unit = { Scale = vec(1, 1, 1) }
    local models = { [1] = { unit = unit } } -- 没有 baseScale 时按 1 倍基准
    local shared = { last_feed_index = 1, pulse_left = 2 }
    local scope = mount_presentation({ shared = shared, models = models })
    scope:frame()
    assert.is_true(unit.Scale.x > 1)
    shared.last_feed_index = 2 -- 缺模型：只递减剩余帧数
    shared.pulse_left = 2
    scope:frame()
    assert.same(1, shared.pulse_left)
  end)

  it('test_pulse_drops_model_when_scale_write_fails', function()
    local unit = setmetatable({}, {
      __index = function() return vec(1, 1, 1) end,
      __newindex = function() error('locked') end,
    })
    local models = { [1] = { unit = unit, baseScale = vec(1, 1, 1) } }
    local scope = mount_presentation({ shared = { last_feed_index = 1, pulse_left = 5 }, models = models })
    scope:frame()
    assert.is_nil(models[1])
    assert.is_true(#logs >= 1)
    assert.is_true(has(logs[1], '模型缩放失败'))
  end)

  it('test_cleanup_restores_scales_and_skips_incomplete_models', function()
    local first = { Scale = vec(5, 5, 5) }
    local broken = setmetatable({}, {
      __index = function() return vec(1, 1, 1) end,
      __newindex = function() error('locked') end,
    })
    local models = {
      [1] = { unit = first, baseScale = vec(1, 1, 1) },
      [2] = { unit = { Scale = vec(5, 5, 5) } }, -- 无 baseScale：跳过
      [3] = { baseScale = vec(3, 3, 3) }, -- 无 unit：跳过
      [4] = { unit = broken, baseScale = vec(2, 2, 2) }, -- 写失败只打日志
    }
    mount_presentation({ models = models }):cleanup()
    assert.same(vec(1, 1, 1), first.Scale)
    assert.same(vec(5, 5, 5), models[2].unit.Scale)
    assert.is_true(#logs >= 1)
    assert.is_true(has(logs[1], '模型缩放恢复失败'))
  end)

  it('test_spec_without_options_still_mounts', function()
    local spec = FishermanView.presentation_spec(nil)
    assert.same('FishermanPresentation', spec.name)
    local scope = fake_scope()
    local ctx = { store = {}, clock = {}, services = {} }
    spec.mount(scope, ctx) -- 没有 notify/shared/models 也不炸
    scope:fire({ channel = 'InteractResult', payload = { ok = true, coins = 2 } })
    scope:frame()
    scope:cleanup()
    local bubble = FishermanView.bubble_spec(nil)
    assert.same({}, bubble.items({ d = function(_, value) return value end }, {}))
  end)

  it('test_bubble_entries_need_near_npc_and_exclusive_prompt', function()
    -- 仲裁器只认真实设施锚点，所以用配置里的前两个渔民锚点名
    local first = GameCfg.Interact.Fishermen[1].AnchorNames[1]
    local second = GameCfg.Interact.Fishermen[2].AnchorNames[1]
    ZoneMarkers.anchor_positions = { [first] = vec(0, 0, 0) } -- 只有第一个拿到提示权
    local spec = FishermanView.bubble_spec({
      anchors = {
        { npc = { ZoneId = 1 }, name = first, index = 1, position = vec(0, 0, 0) },
        { name = second, index = 2, position = vec(0, 0, 0) }, -- 无 npc
        { npc = { ZoneId = 1 }, name = second, index = 3, position = vec(900, 0, 0) }, -- 太远
        { npc = { ZoneId = 1 }, name = second, index = 4, position = vec(0, 0, 0) }, -- 未导出锚点
      },
    })
    local es = { d = function(_, value) return value end }
    local store = { position = vec(0, 0, 0), local_character = {} }
    local items = spec.items(es, store)
    assert.same(1, #items)
    assert.same(first, items[1].name)
    assert.same('fisherman:1:' .. first, spec.key_of(items[1]))
    ZoneMarkers.ready = false -- 场景未就绪：全部收起
    assert.same(0, #spec.items(es, store))
  end)
end)
