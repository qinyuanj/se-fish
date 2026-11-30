-- CRAP 切片 38：server/gameplay/fish_ai_target.lua 的 Mgr:set_focus 拆出
-- apply_priority_rows / register_focus 后的行为契约（纯重构，公开 API 与日志消息不变）。
-- 失败方式先列：
--   1. 登记后不回读官方状态，或状态未落地时仍返回 true（register_focus 的成功/失败两条路）；
--   2. 状态未落地时不回滚焦点（clearFocus 未调用），旧焦点残留在官方侧；
--   3. 候选权重逐行登记把没有载体角色的行也写进官方预留接口（apply_priority_rows 的空分支）；
--   4. 缺 receiver 或缺官方 API 时抛异常而不是记日志返回 false；
--   5. 拆分后 pcall 不再包住登记动作，异常直接冒泡到调用方；或回滚缺失。
-- 隔离：替身只装进本文件 require 出来的那份 fish_ai_target 副本（它有自己的加载缓存），
-- 用完把 package.loaded 还原，避免同进程里后续测试文件拿到替身。

local GameCfg = require('common.game_cfg')

local API_PATH = 'server.packages.official_ai_feature.api'
local RUNTIME_PATH = 'server.packages.official_ai_feature.behavior_runtime'
local TARGET_PATH = 'server.gameplay.fish_ai_target'

describe('官方 AI 焦点登记（crap2_38_fish_ai_target）', function()
  local calls = {}
  local runtime_state = nil

  local function record(tag, ...)
    calls[#calls + 1] = { tag, ... }
  end

  -- 官方包替身：函数体只经模块级 calls / runtime_state 观察。
  local api_module = {
    Funcs = {
      SetSearchEnemyPriorityMode = function(unit, mode) record('mode', unit, mode) end,
      SetSearchEnemyPriorityValue = function(unit, character, damage)
        record('value', unit, character, damage)
      end,
      SetSearchEnemyFocusTarget = function(unit, target) record('focus', unit, target) end,
    },
  }
  local runtime_module = {
    getState = function(unit)
      record('state', unit)
      return runtime_state
    end,
  }

  local saved = {
    api = package.loaded[API_PATH],
    runtime = package.loaded[RUNTIME_PATH],
    target = package.loaded[TARGET_PATH],
  }

  -- 先装替身再另取一份 fish_ai_target 副本，随后立刻还原：替身只留在副本的加载缓存里。
  package.loaded[API_PATH] = api_module
  package.loaded[RUNTIME_PATH] = runtime_module
  package.loaded[TARGET_PATH] = nil
  local FishAiTarget = require(TARGET_PATH)
  package.loaded[API_PATH] = saved.api
  package.loaded[RUNTIME_PATH] = saved.runtime
  package.loaded[TARGET_PATH] = saved.target

  local unit = { UnitId = 'receiver-1' }
  local character = { Id = 'player-char' }

  local function fish_with_carrier()
    return { Id = 'fish-1', carrier = { receiver = unit } }
  end

  before_each(function()
    calls = {}
    runtime_state = nil
    package.loaded[API_PATH] = api_module
    package.loaded[RUNTIME_PATH] = runtime_module
  end)

  after_each(function()
    package.loaded[API_PATH] = saved.api
    package.loaded[RUNTIME_PATH] = saved.runtime
  end)

  it('登记优先级模式 / 权重 / 焦点，回读状态落地后返回 true', function()
    runtime_state = { focusTarget = character }
    local ranked = {
      { player = { Character = character }, damage = 12 },
      { player = { Character = { Id = 'other-char' } }, damage = 5 },
    }

    assert.is_true(FishAiTarget:set_focus(fish_with_carrier(), { UserId = 1, Character = character }, ranked))

    assert.equals('mode', calls[1][1])
    assert.equals(unit, calls[1][2])
    assert.equals(GameCfg.Ability.AiTarget.PriorityMode, calls[1][3])
    assert.equals('value', calls[2][1])
    assert.equals(character, calls[2][3])
    assert.equals(12, calls[2][4])
    assert.equals('value', calls[3][1])
    assert.equals(5, calls[3][4])
    assert.equals('focus', calls[4][1])
    assert.equals(character, calls[4][3])
    assert.equals('state', calls[5][1])
    assert.equals(5, #calls)
  end)

  it('权重行缺载体角色时跳过该行，只登记有角色的行', function()
    runtime_state = { focusTarget = character }
    local ranked = {
      { player = {}, damage = 7 },
      { player = { Character = character }, damage = 3 },
    }

    assert.is_true(FishAiTarget:set_focus(fish_with_carrier(), { UserId = 2, Character = character }, ranked))

    local values = {}
    for _, call in ipairs(calls) do
      if call[1] == 'value' then values[#values + 1] = call end
    end
    assert.equals(1, #values)
    assert.equals(character, values[1][3])
    assert.equals(3, values[1][4])
  end)

  it('官方状态未落到目标时返回 false 并回滚焦点', function()
    runtime_state = { focusTarget = { Id = 'stale-target' } }

    assert.is_false(FishAiTarget:set_focus(fish_with_carrier(), { UserId = 3, Character = character }, {}))

    local last = calls[#calls]
    assert.equals('focus', last[1])
    assert.is_nil(last[3])
  end)

  it('玩家没有角色时登记空焦点，官方状态一致即成功', function()
    runtime_state = { focusTarget = nil }

    assert.is_true(FishAiTarget:set_focus(fish_with_carrier(), nil, nil))

    local focus_calls = 0
    for _, call in ipairs(calls) do
      if call[1] == 'focus' then
        focus_calls = focus_calls + 1
        assert.is_nil(call[3])
      end
    end
    assert.equals(1, focus_calls)
  end)

  it('缺 receiver 时只记日志返回 false，不触碰官方接口', function()
    assert.is_false(FishAiTarget:set_focus({ Id = 'fish-no-carrier' }, { UserId = 4 }, {}))
    assert.equals(0, #calls)
  end)

  it('缺官方 API 时只记日志返回 false，不触碰官方接口', function()
    local saved_funcs = api_module.Funcs
    api_module.Funcs = nil
    local result = FishAiTarget:set_focus(fish_with_carrier(), { UserId = 5, Character = character }, {})
    api_module.Funcs = saved_funcs

    assert.is_false(result)
    assert.equals(0, #calls)
  end)

  it('登记过程抛异常时返回 false 且回滚焦点', function()
    runtime_state = { focusTarget = character }
    local saved_mode = api_module.Funcs.SetSearchEnemyPriorityMode
    api_module.Funcs.SetSearchEnemyPriorityMode = function() error('boom in official api') end

    local result = FishAiTarget:set_focus(fish_with_carrier(), { UserId = 6, Character = character }, {})

    api_module.Funcs.SetSearchEnemyPriorityMode = saved_mode
    assert.is_false(result)
    local last = calls[#calls]
    assert.equals('focus', last[1])
    assert.is_nil(last[3])
  end)
end)
