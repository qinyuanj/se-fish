local BossPhase = require('common.rules.boss_phase')
local CarryMount = require('common.rules.carry_mount')
local FlightPath = require('common.rules.flight_path')
local GarBiteNotice = require('common.rules.gar_bite_notice')
local FishBehaviorKit = require('server.gameplay.fish.behaviors.kit')
local PlayerData = require('server.rules.player_data')
local FishCombatView = require('client.views.fish_combat_view')
local WeaponAim = require('client.host.weapon_aim')
local ViewUtil = require('client.views.view_util')
local MgrFishCarrier = require('server.host.fish_carrier')
local GameCfg = require('common.rules.game_cfg')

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

  it('WeaponAim 与 ViewUtil.read_xy 兼容 SE 原生自定义类型 FVector3/FVector2', function()
    local orig_type, orig_game = _G.type, _G.game
    local fvec3 = { X = 0, Y = -0.259, Z = 0.966 }
    local fvec2 = { X = 672, Y = 504 }
    _G.type = function(v)
      if v == fvec3 then return 'FVector3' end
      if v == fvec2 then return 'FVector2' end
      return orig_type(v)
    end
    _G.game = {
      GetService = function(_, name)
        if name == 'CameraService' then
          return {
            LiveCamera = {
              Rotation = { GetForward = function() return fvec3 end },
            },
          }
        end
        return nil
      end,
    }
    local ok, err = pcall(function()
      local payload = WeaponAim:attack_payload()
      assert.is_table(payload.aim)
      assert.are.near(0, payload.aim.x, 1e-6)
      assert.are.near(-0.259, payload.aim.y, 1e-6)
      assert.are.near(0.966, payload.aim.z, 1e-6)

      local xy = ViewUtil.read_xy(fvec2)
      assert.is_table(xy)
      assert.are.equal(672, xy.x)
      assert.are.equal(504, xy.y)
    end)
    _G.type, _G.game = orig_type, orig_game
    assert.is_true(ok, tostring(err))
  end)

  it('FishCarrier:resolve_carrier 对 SE 内部对象不访问未知 key 且支持子部件沿 Parent 链解析', function()
    local orig_carriers = MgrFishCarrier.carriers
    local function strict_engine_unit(fields)
      return setmetatable({}, {
        __index = function(_, k)
          if fields[k] ~= nil then return fields[k] end
          if k == 'Parent' or k == 'UnitId' then return nil end
          error("cannot access an internal table/userdata! (key='" .. tostring(k) .. "')")
        end,
      })
    end
    local body = strict_engine_unit({ UnitId = 7001 })
    local child_mesh = strict_engine_unit({ UnitId = 7002, Parent = body })
    local ground = strict_engine_unit({ UnitId = 9999 })
    local carrier = { body = body, receiver = strict_engine_unit({ UnitId = 7003 }) }
    MgrFishCarrier.carriers = { [7001] = carrier }
    local ok, err = pcall(function()
      assert.is_nil(MgrFishCarrier:resolve_carrier(ground))
      assert.are.equal(carrier, MgrFishCarrier:resolve_carrier(body))
      assert.are.equal(carrier, MgrFishCarrier:resolve_carrier(child_mesh))
    end)
    MgrFishCarrier.carriers = orig_carriers
    assert.is_true(ok, tostring(err))
  end)

  it('WeaponAim 在第三人称高空俯视相机下按相机射线落点向枪口做 TPS 视差收敛', function()
    local orig_game = _G.game
    _G.game = {
      GetService = function(_, name)
        if name == 'CameraService' then
          return {
            LiveCamera = {
              Position = { X = -603.6, Y = 9.5, Z = 68.0 },
              Rotation = { GetForward = function() return { X = -0.866, Y = -0.5, Z = 0 } end },
            },
          }
        elseif name == 'Players' then
          return {
            LocalPlayer = { Character = { Position = { X = -614.7, Y = 1.0, Z = 68.0 } } },
          }
        elseif name == 'PhysicsService' then
          return {
            Raycast = function() return { Position = { X = -618.3, Y = 1.0, Z = 68.0 } } end,
          }
        end
        return nil
      end,
    }
    local ok, err = pcall(function()
      local payload = WeaponAim:attack_payload()
      assert.is_table(payload.aim)
      -- 从枪口 (-614.7, 2.0, 68.0) 指向 (-618.3, 1.0, 68.0)：dx=-3.6, dy=-1.0 → 归一化 (-0.9635, -0.2676, 0)
      assert.are.near(-0.9635, payload.aim.x, 0.01)
      assert.are.near(-0.2676, payload.aim.y, 0.01)
      assert.are.near(0, payload.aim.z, 0.01)
    end)
    _G.game = orig_game
    assert.is_true(ok, tostring(err))
  end)
end)
