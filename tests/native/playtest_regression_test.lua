local BossPhase = require('common.boss_phase')
local CarryMount = require('common.carry_mount')
local FlightPath = require('common.flight_path')
local GarBiteNotice = require('common.gar_bite_notice')
local FishBehaviorKit = require('server.fish_behaviors.kit')
local PlayerData = require('server.data.player_data')
local FishCombatView = require('client.views.fish_combat_view')
local GameCfg = require('common.game_cfg')

describe('真机试玩回归门禁：FVector3 向量归一、招式标签中文化与 isWeapon 空值防御', function()
  it('FishBehaviorKit.read_position 始终返回纯 Lua { x, y, z } 表而非原对象引用', function()
    local engine_vec = setmetatable({ x = -604.5, y = 1.25, z = 58.75 }, { __name = 'FVector3' })
    local pos = FishBehaviorKit.read_position({ Position = engine_vec })
    assert.is_table(pos)
    assert.are_not.equal(engine_vec, pos)
    assert.is_nil(getmetatable(pos))
    assert.are.equal(-604.5, pos.x)
    assert.are.equal(1.25, pos.y)
    assert.are.equal(58.75, pos.z)
  end)

  it('BossPhase / CarryMount / FlightPath / GarBiteNotice 兼容非纯表带有限 x/y/z 的点对象', function()
    -- 模拟 SE 引擎 FVector3（通过自定义 type 钩子验证非 'table' 类型也被接受）
    local orig_type = _G.type
    local fvec = { x = 3, y = 1, z = 4, __is_fvec = true }
    local fpos = { x = 0, y = 1, z = 0, __is_fvec = true }
    _G.type = function(v)
      if v == fvec or v == fpos then return 'FVector3' end
      return orig_type(v)
    end
    local ok, err = pcall(function()
      local bp = BossPhase.new(GameCfg.Ability.BossPhase, 0, fpos)
      bp.cooldown.breath = 0
      bp.cooldown.claw = 99
      bp.cooldown.tail = 99
      bp.cooldown.stomp = 99
      BossPhase.update(bp, 1.0, 0.1, {
        Health = 25000, MaxHealth = 25000, alive = true,
        Target = fvec, pos = fpos,
      })
      assert.is_not_nil(bp.Target)
      assert.are.equal('breath', bp.pending and bp.pending.Name)

      local cm = CarryMount.new(GameCfg.Ability.Carry, fpos, 0, 0)
      assert.is_true(CarryMount.in_range(cm, fpos))

      local bounds = { MinX = -50, MaxX = 50, MinZ = -50, MaxZ = 50, ground_y = 0, ceiling_y = 40, bottom_y = -10, top_y = 60, MaxHeight = 40 }
      local fp = FlightPath.new(bounds, GameCfg.Ability.Flight, {}, fpos, 0)
      FlightPath.set_target(fp, fvec)
      assert.is_not_nil(fp.Target)

      local notice = GarBiteNotice.lock(1, fpos, 0, 1, 10, 0, 1.5)
      assert.is_true(GarBiteNotice.valid(notice))
    end)
    _G.type = orig_type
    assert.is_true(ok, tostring(err))
  end)

  it('FishCombatView 招式标签将英文内部招式名映射为中文文案（jab/swing/sweep）', function()
    local created = {}
    local function fake_node(props)
      local node = { Visible = true, Text = '' }
      for k, v in pairs(props or {}) do node[k] = v end
      created[node.Name] = node
      return node
    end
    local ctx = {
      root_node = { Size = { X = 1920, Y = 1080 } },
      resolution = { x = 1920, y = 1080 },
      clock = { now = function() return 10 end },
      create_node = function(_, _, props) return fake_node(props) end,
      own_node = function() end,
    }
    local current_row = { id = 8, name = '帝王蟹', health = 1200, max_health = 1200, state = 'combat', label = 'jab' }
    local item_sig = { now = function() return current_row end }
    local effects = {}
    local scope
    scope = {
      memo = function(_, _, fn) return { now = function() return fn({ d = function() return current_row end }) end } end,
      effect = function(_, _, fn)
        effects[#effects + 1] = fn
        fn({ d = function() return current_row end })
      end,
      phase = function(_, _, cond, mount_fn)
        if cond:now() then mount_fn(scope) end
      end,
    }
    local spec = FishCombatView.bar_spec()
    spec.mount(scope, ctx, item_sig)
    assert.are.equal('前方乱刺', created['FishTag_8'].Text)

    current_row.label = 'swing'
    for _, fn in ipairs(effects) do fn({ d = function() return current_row end }) end
    assert.are.equal('挥击', created['FishTag_8'].Text)

    current_row.label = 'sweep'
    for _, fn in ipairs(effects) do fn({ d = function() return current_row end }) end
    assert.are.equal('横扫', created['FishTag_8'].Text)
  end)

  it('PlayerData.grant_weapon / grant_item 传入 nil 或非武器 ID 不抛异常', function()
    local pd = PlayerData.new()
    pd:init(nil)
    local ok1, res1 = pcall(function() return pd:grant_weapon(nil, 1) end)
    local ok2, res2 = pcall(function() return pd:grant_item(nil, 1) end)
    assert.is_true(ok1)
    assert.is_false(res1)
    assert.is_true(ok2)
    assert.is_false(res2)
  end)
end)
