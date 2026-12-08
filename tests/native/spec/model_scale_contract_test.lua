-- 全仓 3D 模型缩放真源与 BodyScale 挂点联动契约测试（方案 B）：
-- 覆盖：
--   1. FishCustomAssets：四上下文缩放真源、官方占位鱼归一、对数体量与温和个体倍率、Calibration 透传、PrimeVfx 缩放联动；
--   2. BodyScale：scale_of 四级安全回退与 [1, 3] 钳位、scale_offset 保留负号、scale_vec 标量/表/userdata 等比缩放；
--   3. PlaceholderAssets & GameCfg：近战/远程武器实测比例修正、RodVisual 与 Categories['鱼竿'] 单一真源同步；
--   4. SpecialItemPhase：BodyScale 1x/2x/3x 实时联动（保留 z = -0.3 负号）与 godzilla Calibration 透传；
--   5. LiftedPhase：头顶举鱼挂点初始与运行期 BodyScale 联动，绝不改活鱼本体 Scale；
--   6. melee_hit：spawn_weapon 按 BodyScale 缩放挂点与武器模型，绝不改 MeleeHitBox；
--   7. PlayerWeapon / PlayerWeaponThrow：投掷物视觉 TriggerUnit 按爆炸物 Visual.Scale 缩放，轨迹与爆炸判定不变；
--   8. FishCarrier：活体极品鱼 PrimeVfx 缩放随载体实际 Scale（含 Calibration）联动。
local BodyRead = require("server.host.body_read")
local BodyScale = require("common.rules.body_scale")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local GameCfg = require("common.rules.game_cfg")
local PlaceholderAssets = require("common.cfg.placeholder_assets")
local ServerRuntime = require("server.runtime.server_runtime")
local Spoke = require("common.packages.spoke.api")
local Weapon = require("tests.support.weapon_world")

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i = #handlers, 1, -1 do
            if handlers[i] == fn then table.remove(handlers, i) end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function vec(x, y, z)
  return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, {
    __add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end,
  })
end

describe("模型展示缩放单一真源（FishCustomAssets）", function()
  it("活体与四上下文真源、官方占位鱼归一基线与对数体量/温和倍率曲线符合契约", function()
    assert.near(2.0, FishCustomAssets.Scale.LiveScale, 1e-6)
    assert.near(2.4, FishCustomAssets.Scale.LiveEliteScale, 1e-6)
    assert.near(2.8, FishCustomAssets.Scale.LiveBossScale, 1e-6)
    assert.near(3.5, FishCustomAssets.Scale.LiveMaxScale, 1e-6)
    assert.near(1.60, FishCustomAssets.Scale.HeldScale, 1e-6)
    assert.near(2.80, FishCustomAssets.Scale.HeldMaxScale, 1e-6)
    assert.near(1.10, FishCustomAssets.Scale.GroundScale, 1e-6)
    assert.near(2.60, FishCustomAssets.Scale.GroundMaxScale, 1e-6)
    assert.near(1.10, FishCustomAssets.Scale.GrillScale, 1e-6)
    assert.near(2.60, FishCustomAssets.Scale.GrillMaxScale, 1e-6)
    assert.near(1.60, FishCustomAssets.Scale.PreviewScale, 1e-6)
    assert.near(2.70, FishCustomAssets.Scale.PreviewMaxScale, 1e-6)

    assert.near(0.30, FishCustomAssets.official_mesh_scale("official://mesh/7000546"), 1e-6)
    assert.near(0.55, FishCustomAssets.official_mesh_scale("official://mesh/7000552"), 1e-6)
    assert.near(0.20, FishCustomAssets.official_mesh_scale("official://mesh/50227"), 1e-6)
    assert.near(0.30, FishCustomAssets.official_mesh_scale(GameCfg.Fish.item87), 1e-6)
    assert.near(0.55, FishCustomAssets.official_mesh_scale(GameCfg.Fish.fish16Boss), 1e-6)
    assert.near(0.20, FishCustomAssets.official_mesh_scale(GameCfg.Fish.fish48Boss), 1e-6)
    assert.near(1, FishCustomAssets.official_mesh_scale("official://mesh/7000544"), 1e-6)
    assert.near(1, FishCustomAssets.official_mesh_scale(GameCfg.Fish.tilapia), 1e-6)

    -- 100kg 对数体量系数为 1 + log10(10)*0.22 = 1.22，不撞顶
    local w10 = FishCustomAssets.resolve_context_visual("tilapia", { Id = "tilapia", BaseWeight = 10 }, nil, "ground", 1)
    local w100 = FishCustomAssets.resolve_context_visual("tilapia", { Id = "tilapia", BaseWeight = 100 }, nil, "ground", 1)
    local w0 = FishCustomAssets.resolve_context_visual("tilapia", { Id = "tilapia", BaseWeight = -5 }, nil, "ground", 1)
    assert.near(1.10, w10.sx, 1e-4)
    assert.near(1.10, w0.sx, 1e-4)
    assert.near(1.10 * 1.22, w100.sx, 1e-4)
    assert.is_true(w100.sx < FishCustomAssets.Scale.GroundMaxScale)

    -- 个体倍率 mult=2 温和映射为 1.4x，不直接翻倍
    local m2 = FishCustomAssets.resolve_context_visual("tilapia", GameCfg.Fish.tilapia, nil, "ground", 2.0)
    assert.near(1.10 * 1.4, m2.sx, 1e-4)

    -- 官方 50227（风神翼龙过渡）按 0.20 归一，7000546（白头鹰等）按 0.30 归一
    local off_grill = FishCustomAssets.resolve_context_visual("fish48Boss", GameCfg.Fish.fish48Boss, nil, "grill", 1)
    assert.equals("official://mesh/50227", off_grill.mesh)
    assert.near(1.10 * 1.22 * 0.20, off_grill.sx, 1e-4)
    assert.is_false(off_grill.is_custom)
    assert.same(GameCfg.Fish.fish48Boss.VisualColor, off_grill.color)

    local shark_grill = FishCustomAssets.resolve_context_visual("fish47Elite", GameCfg.Fish.fish47Elite, nil, "grill", 1)
    local eagle_weight_factor = 1 + math.log(30 / 10, 10) * 0.22
    assert.equals("official://mesh/7000546", shark_grill.mesh)
    assert.near(1.10 * eagle_weight_factor * 0.30, shark_grill.sx, 1e-4)

    -- 活体鱼 resolve_live_scale：按普通/精英/首领基线 + 温和个体倍率 + 体重曲线，官方占位鱼同步归一并按 LiveMaxScale 钳位
    local lx_norm = FishCustomAssets.resolve_live_scale(GameCfg.Fish.tilapia, 1)
    assert.near(2.0, lx_norm, 1e-4)
    local lx_mult2 = FishCustomAssets.resolve_live_scale(GameCfg.Fish.tilapia, 2.0)
    assert.near(2.0 * 1.4, lx_mult2, 1e-4)
    local lx_elite = FishCustomAssets.resolve_live_scale({ Id = "tilapia", Tier = "elite", BaseWeight = 10 }, 1)
    assert.near(2.4, lx_elite, 1e-4)
    local lx_boss = FishCustomAssets.resolve_live_scale({ Id = "tilapia", Tier = "boss", BaseWeight = 10 }, 1)
    assert.near(2.8, lx_boss, 1e-4)
    local lx_cap = FishCustomAssets.resolve_live_scale({ Id = "tilapia", Tier = "boss", BaseWeight = 10000 }, 5)
    assert.near(3.5, lx_cap, 1e-4)
    local lx_off_7000546 = FishCustomAssets.resolve_live_scale(GameCfg.Fish.item87, 1)
    assert.near(2.0 * 0.30, lx_off_7000546, 1e-4)
    local lx_off_50227 = FishCustomAssets.resolve_live_scale(GameCfg.Fish.fish48Boss, 1)
    assert.near(2.8 * 1.22 * 0.20, lx_off_50227, 1e-4)
    local lx_off_cap = FishCustomAssets.resolve_live_scale(GameCfg.Fish.fish48Boss, 20)
    assert.near(3.5 * 0.20, lx_off_cap, 1e-4)
  end)

  it("apply_calibration_scale、calibration_yaw 与 resolve_prime_vfx_scale 正确计算与钳位", function()
    local temp_entry = { Calibration = { Scale = { x = 1.2, y = 0.8, z = 1.5 }, YawOffset = 180 } }
    local sx, sy, sz = FishCustomAssets.apply_calibration_scale(temp_entry, 2, 2, 2)
    assert.near(2.4, sx, 1e-6)
    assert.near(1.6, sy, 1e-6)
    assert.near(3.0, sz, 1e-6)
    assert.equals(180, FishCustomAssets.calibration_yaw(temp_entry))
    assert.equals(0, FishCustomAssets.calibration_yaw(nil))

    -- 展示倍率受 max_scale 钳位后，Calibration.Scale 仍按原比例叠乘不被上限截平
    local dx, dy, dz = FishCustomAssets.resolve_display_scale(
      temp_entry, { BaseWeight = 10000 }, 2, "HeldScale", 0.75, 1.25
    )
    assert.near(1.25 * 1.2, dx, 1e-6)
    assert.near(1.25 * 0.8, dy, 1e-6)
    assert.near(1.25 * 1.5, dz, 1e-6)

    assert.near(0.8, FishCustomAssets.resolve_prime_vfx_scale("live", 1, 1, 1), 1e-6)
    assert.near(1.6, FishCustomAssets.resolve_prime_vfx_scale("live", 2, 2, 2), 1e-6)
    assert.near(3.5, FishCustomAssets.resolve_prime_vfx_scale("live", 10, 10, 10), 1e-6)
    assert.near(0.35, FishCustomAssets.resolve_prime_vfx_scale("live", 0.1, 0.1, 0.1), 1e-6)
    assert.near(1.40, FishCustomAssets.resolve_prime_vfx_scale("ground", 1.10, 1.10, 1.10), 1e-6)
    assert.near(2.80, FishCustomAssets.resolve_prime_vfx_scale("ground", 2.20, 2.20, 2.20), 1e-4)
  end)
end)

describe("BodyScale 挂点工具与武器配置真源", function()
  it("resolve_scale 与 BodyRead.scale_of 回退钳位，scale_offset 保留负号，scale_vec 等比缩放", function()
    assert.equals(1, BodyScale.resolve_scale(nil, nil))
    assert.near(2.0, BodyScale.resolve_scale(4, 3), 1e-6)
    assert.near(2.5, BodyScale.resolve_scale(nil, 2.5), 1e-6)
    assert.near(3.0, BodyScale.interaction_radius_from_range(4, 1.5), 1e-6)
    assert.equals(1, BodyRead.scale_of(nil))
    assert.near(2.0, BodyRead.scale_of({
      GetAttribute = function(_, k)
        if k == "InteractRange" then return 4 end
      end,
      Scale = { x = 3 },
    }), 1e-6)
    assert.near(2.5, BodyRead.scale_of({ Scale = { x = 2.5 } }), 1e-6)
    assert.equals(3, BodyRead.scale_of({ Scale = { x = 99 } }))
    assert.equals(1, BodyRead.scale_of({ Scale = { x = -1 } }))

    local off = BodyScale.scale_offset({ x = 0, y = 1, z = -0.3 }, 3)
    assert.near(0, off.x, 1e-6)
    assert.near(3, off.y, 1e-6)
    assert.near(-0.9, off.z, 1e-6)

    local sv = BodyScale.scale_vec({ x = 0.2, y = 0.16, z = 0.16 }, 2)
    assert.near(0.4, sv.x, 1e-6)
    assert.near(0.32, sv.y, 1e-6)
    assert.near(0.32, sv.z, 1e-6)
    local sc = BodyScale.scale_vec(0.5, 3)
    assert.same({ x = 1.5, y = 1.5, z = 1.5 }, sc)
  end)

  it("正式资产配置与 RodVisual 同源，且全部官方 Mesh/Icon 均在 OfficialAsset.lua 真实存在", function()
    assert.same({ x = 0.55, y = 0.55, z = 0.55 }, PlaceholderAssets.Categories["近战武器"].Scale)
    assert.same({ x = 0.66, y = 0.66, z = 0.66 }, PlaceholderAssets.Categories["远程武器"].Scale)
    local rod = PlaceholderAssets.Categories["鱼竿"]
    assert.equals(rod.Mesh, GameCfg.Items.RodVisual.Mesh)
    assert.equals(rod.Socket, GameCfg.Items.RodVisual.Socket)
    assert.equals(rod.Scale, GameCfg.Items.RodVisual.Scale)

    local oa = dofile("data/OfficialAsset.lua")
    local oa_raw = assert(io.open("data/OfficialAsset.lua", "rb")):read("a")
    local valid_models, valid_icons = {}, {}
    for _, uri in pairs(oa.model) do valid_models[uri] = true end
    for _, uri in pairs(oa.icon) do valid_icons[uri] = true end

    local function check_active_uri(label, uri, set)
      if type(uri) ~= "string" or uri:sub(1, 11) ~= "official://" then return end
      assert.is_true(set[uri] == true, label .. " 引用了 OfficialAsset.lua 不存在的活跃官方资产: " .. uri)
    end
    local function check_raw_uri(label, uri)
      if type(uri) ~= "string" or uri:sub(1, 11) ~= "official://" then return end
      assert.is_truthy(oa_raw:find('"' .. uri .. '"', 1, true), label .. " 引用了 OfficialAsset.lua 不存在的官方资产: " .. uri)
    end
    for cat_name, entry in pairs(PlaceholderAssets.Categories) do
      check_active_uri("Categories." .. cat_name .. ".Mesh", entry.Mesh, valid_models)
      check_raw_uri("Categories." .. cat_name .. ".Icon", entry.Icon)
    end
    for item_id, entry in pairs(PlaceholderAssets.ItemVisuals) do
      assert.is_not_nil(GameCfg.Items.Definitions[item_id], "ItemVisuals 引用了未知物品: " .. item_id)
      check_active_uri("ItemVisuals." .. item_id .. ".Mesh", entry.Mesh, valid_models)
      check_active_uri("ItemVisuals." .. item_id .. ".Icon", entry.Icon, valid_icons)
    end
    check_active_uri("Special.wings.Mesh", PlaceholderAssets.Special.wings.Mesh, valid_models)
    check_active_uri("Flight.ThrowMesh", GameCfg.Ability.Flight.ThrowMesh, valid_models)
    assert.equals("official://mesh/9000228", GameCfg.Ability.Flight.ThrowMesh)
    assert.equals(FishCustomAssets.GodzillaMini, GameCfg.Items.Definitions.item170.Visual.Mesh)
    assert.equals("official://image/14047", GameCfg.Items.Definitions.item170.Icon)
    assert.is_nil(GameCfg.Items.Definitions.item170.Visual.Socket)
  end)
end)

describe("SpecialItemPhase：BodyScale 实时联动与哥斯拉 Calibration 透传", function()
  local saved_vec3, saved_quat, saved_skin, saved_cal, runtime

  before_each(function()
    saved_vec3 = rawget(_G, "Vector3")
    saved_quat = rawget(_G, "Quaternion")
    saved_skin = GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId
    saved_cal = FishCustomAssets.Entries.fish_056.Calibration
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = nil
    _G.Vector3 = { New = vec }
    _G.Quaternion = { FromEulerAngles = function(rx, ry, rz) return { rx = rx, ry = ry, rz = rz } end }
  end)

  after_each(function()
    if runtime then runtime:shutdown() end
    runtime = nil
    FishCustomAssets.Entries.fish_056.Calibration = saved_cal
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = saved_skin
    _G.Vector3 = saved_vec3
    _G.Quaternion = saved_quat
  end)

  it("变大药水 1x/2x/3x 实时更新挂点负偏移与子模型缩放，并透传 fish_056 Calibration", function()
    FishCustomAssets.Entries.fish_056.Calibration = { Scale = 1.2, YawOffset = 180 }
    local created = {}
    local attrs = {}
    local player = {
      UserId = 9901,
      Character = {
        Position = vec(6, 5.01, 40),
        Rotation = { GetForward = function() return vec(0, 0, 1) end },
        Controller = { GravityEnabled = true, WalkSpeed = 6, Health = 300, MaxHealth = 300 },
      },
      GetAttribute = function(_, k) return attrs[k] end,
      SetAttribute = function(_, k, v) attrs[k] = v end,
    }
    local data = {
      Player = player,
      inited = true,
      load_state = "ready",
      data = {
        coin = 0,
        Zone = "fishPond",
        selected_slot = 1,
        containers = {
          [GameCfg.Items.ContainerId.ItemBar] = { [1] = { itemId = "item170", count = 1 } },
          [GameCfg.Items.ContainerId.Backpack] = {},
        },
        Bait = {},
        weapons = {},
      },
      extra = {
        growth = { potions = { item168 = 5, item167 = 0 }, upgrades = {} },
        cooldowns = {},
        survival = { health = 300, hunger = 300 },
      },
    }
    runtime = ServerRuntime.new({
      initial_now = 1000,
      remote = {
        check_recd = function() return false end,
        get_re = function() return { OnServerEvent = signal(), FireClient = function() end, FireAllClients = function() end } end,
      },
      player_data = { get_data_inst = function() return data end },
      create_unit = function(unit_type, props)
        local u = {
          UnitType = unit_type,
          Name = props and props.Name,
          SocketOffset = props and props.SocketOffset,
          SocketRotation = props and props.SocketRotation,
          Scale = props and props.Scale,
          Destroy = function(self) self.Destroyed = true end,
        }
        if type(u.Name) == "string" and u.Name:sub(1, 18) == "SpecialPlaceholder" then
          created[#created + 1] = u
        end
        return u
      end,
    })
    runtime:start()
    runtime:mark_started()
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)

    assert.equals(2, #created)
    local mount, model = created[1], created[2]
    -- 5 瓶变大药水 -> body_scale = 2；Offset (0, 1, -0.3) -> (0, 2, -0.6)；Scale 0.58 * 1.2 * 2 = 1.392
    assert.near(2.0, mount.SocketOffset.y, 1e-5)
    assert.near(-0.6, mount.SocketOffset.z, 1e-5)
    assert.is_table(mount.SocketRotation)
    assert.near(math.rad(180), mount.SocketRotation.ry, 1e-5)
    assert.near(1.392, model.Scale.x, 1e-5)

    -- 升至 10 瓶 -> body_scale = 3：实时更新不重建单位
    local tree = runtime:get_player_tree(player.UserId)
    tree.states.potion_big_count:set(10)
    assert.equals(2, #created)
    assert.near(3.0, mount.SocketOffset.y, 1e-5)
    assert.near(-0.9, mount.SocketOffset.z, 1e-5)
    assert.near(2.088, model.Scale.x, 1e-5)
  end)
end)

describe("LiftedPhase：头顶举鱼挂点随 BodyScale 缩放且不改活鱼本体尺寸", function()
  local saved, Carrier, Fish

  before_each(function()
    saved = {
      game = rawget(_G, "game"),
      Vector3 = rawget(_G, "Vector3"),
      Color = rawget(_G, "Color"),
      Quaternion = rawget(_G, "Quaternion"),
    }
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Quaternion = { FromEulerAngles = function() return { x = 0, y = 0, z = 0 } end }
    Carrier = assert(loadfile("server/host/fish_carrier.lua"))()
    package.loaded["server.host.fish_carrier"] = Carrier
    Fish = assert(loadfile("server/gameplay/fish.lua"))()
  end)

  after_each(function()
    _G.game, _G.Vector3 = saved.game, saved.Vector3
    _G.Color, _G.Quaternion = saved.Color, saved.Quaternion
    package.loaded["server.host.fish_carrier"] = nil
    package.loaded["server.gameplay.fish"] = nil
    Carrier.carriers = {}
  end)

  it("举鱼建点按 BodyScale 缩放 SocketOffset，变大时实时同步且活鱼 body.Scale 保持不变", function()
    local next_id = 0
    local function create_unit(kind, props)
      next_id = next_id + 1
      local u = { UnitId = next_id, UnitType = kind, Destroyed = false }
      for k, v in pairs(props or {}) do u[k] = v end
      u.OnLiftedBegin, u.OnLiftedEnd = signal(), signal()
      u.Destroy = function(self) self.Destroyed = true end
      u.SetPosition = function(self, pos) self.Position = pos end
      if props and props.EnableController then
        local hc, died = signal(), signal()
        u.Controller = { Health = 100, MaxHealth = 100, HealthChanged = hc, Died = died, TakeDamage = function() end }
      end
      return u
    end

    local body_scale_state = Spoke.State.new("body_scale", 2)
    local holder_tree = {
      session_alive = Spoke.State.new("session_alive", true),
      memos = { is_alive = Spoke.State.new("is_alive", true), body_scale = body_scale_state },
    }
    local character = {
      Position = vec(10, 2, 20),
      Rotation = { GetForward = function() return vec(0, 0, 1) end },
      Controller = { Lift = function() end, LiftedEnabled = true },
    }
    local player = { UserId = 7701, Character = character, CharacterAdded = signal(), CharacterRemoving = signal() }
    Fish.clock = { now = function() return 100 end, on_frame = Spoke.Trigger.new("TestLiftScale") }
    Fish.World = { GetServerTime = function() return 100 end, CreateUnit = function(_, k, p) return create_unit(k, p) end }
    Fish.CreateUnit = create_unit
    Fish.cast = { PushState = function() end }
    Fish.get_player_tree = function() return holder_tree end
    _G.game = {
      GetService = function(_, name)
        if name == "World" then return Fish.World end
        if name == "Players" then return { GetPlayers = function() return { player } end } end
      end,
    }

    local fish = assert(Fish:spawn_landed(player, { fishId = "tilapia", mult = 1.0 }, vec(10, 2, 18)))
    local initial_body_scale = fish.carrier.body.Scale
    fish.carrier.body.OnLiftedBegin:Fire(character)
    assert.is_not_nil(fish.mount)
    assert.near(GameCfg.FishUnit.LiftSocketOffset.y * 2, fish.mount.SocketOffset.y, 1e-5)

    -- 举鱼期间变大到 3x：实时更新挂点偏移，绝不修改活鱼本体 Scale
    body_scale_state:set(3)
    assert.near(GameCfg.FishUnit.LiftSocketOffset.y * 3, fish.mount.SocketOffset.y, 1e-5)
    assert.same(initial_body_scale, fish.carrier.body.Scale)

    Fish:remove(fish)
  end)
end)

describe("melee_hit：武器挂点随 BodyScale 缩放且 MeleeHitBox 绝不改变", function()
  local saved, behaviour

  before_each(function()
    saved = {
      game = rawget(_G, "game"),
      Vector3 = rawget(_G, "Vector3"),
      Quaternion = rawget(_G, "Quaternion"),
      swing = package.loaded["server.rules.swing_registry"],
    }
    _G.Vector3 = { New = vec }
    _G.Quaternion = { FromEulerAngles = function(rx, ry, rz) return { rx = rx, ry = ry, rz = rz } end }
  end)

  after_each(function()
    if behaviour then behaviour:dispose() end
    behaviour = nil
    _G.game, _G.Vector3, _G.Quaternion = saved.game, saved.Vector3, saved.Quaternion
    package.loaded["server.rules.swing_registry"] = saved.swing
  end)

  it("owner 体型 3x 时缩放 ToolMount.SocketOffset 与 weapon_unit.Scale，MeleeHitBox 维持原尺寸", function()
    local owner = {
      UnitId = 11,
      Position = vec(0, 1, 0),
      Rotation = { GetForward = function() return vec(0, 0, 1) end },
      GetAttribute = function(_, k)
        if k == "InteractRange" then return GameCfg.Ability.BodyScale.InteractRange * 3 end
      end,
    }
    local player = { UserId = 6001, Character = owner }
    local swing = { damage = 15, range = 3 }
    package.loaded["server.rules.swing_registry"] = {
      take_swing = function()
        local s = swing
        swing = nil
        return s
      end,
    }
    local anchor_start = signal()
    local attrs = {
      Duration = 0.3,
      ABILITY_ANOSTATE_USE_PERFAB = "official://preset/mock_sword",
      ABILITY_ANOSTATE_BINDSOCKET = "r_weapon",
      ABILITY_ANOSTATE_OFFSET = vec(0.1, 0.2, -0.3),
      ABILITY_ANOSTATE_SCALE = vec(0.2, 0.16, 0.16),
    }
    local anchor = {
      Destroying = signal(),
      Parent = { Parent = { Parent = owner } },
      GetAttribute = function(_, k) return attrs[k] end,
      FindFirstChild = function(_, name) return name == "AnchorStart" and anchor_start or nil end,
    }
    local created_mount, created_weapon, created_hitbox
    _G.game = {
      GetService = function(_, name)
        if name == "RunService" then return { IsServer = function() return true end } end
        if name == "Players" then
          return { GetPlayerFromCharacter = function(_, u) return u == owner and player or nil end }
        end
        if name == "World" then
          return {
            CreateUnit = function(_, kind, props)
              if kind == "SkeletalSocketMount" then
                created_mount = { UnitId = 501, Props = props, Destroy = function() end }
                return created_mount
              elseif kind == "TriggerUnit" then
                created_hitbox = { UnitId = 502, Props = props, OnTriggerEnter = signal(), Destroy = function() end }
                return created_hitbox
              end
            end,
            CreateAsset = function()
              created_weapon = { UnitId = 503, ModelVisible = true, Destroy = function() end }
              return { created_weapon }
            end,
          }
        end
        if name == "PhysicsService" then return { GetPartsInPart = function() return {} end } end
      end,
    }

    local melee = assert(loadfile("server/host/ability_behaviors/melee_hit.lua"))()
    behaviour = melee.Attach(anchor, {
      Vitals = { new_hit = function() return { id = 1 } end, apply_hit = function() return true end },
      FishCarrier = { carriers = {}, resolve_carrier = function() return nil end },
      GM = { get_melee_damage = function(_, _, dmg) return dmg end },
      Modifier = {},
    })
    anchor_start:Fire()

    assert.is_not_nil(created_mount)
    assert.near(0.3, created_mount.Props.SocketOffset.x, 1e-5)
    assert.near(0.6, created_mount.Props.SocketOffset.y, 1e-5)
    assert.near(-0.9, created_mount.Props.SocketOffset.z, 1e-5)
    assert.is_not_nil(created_weapon)
    assert.near(0.6, created_weapon.Scale.x, 1e-5)
    assert.near(0.48, created_weapon.Scale.y, 1e-5)
    assert.near(0.48, created_weapon.Scale.z, 1e-5)

    -- 绝不改 MeleeHitBox 尺寸与位置（仍为 range=3 对应 (2, 2, 3) 与 (0, 2, 1.5)）
    assert.is_not_nil(created_hitbox)
    assert.same({ x = 2, y = 2, z = 3 }, created_hitbox.Props.Scale)
    assert.near(1.5, created_hitbox.Props.Position.z, 1e-5)
  end)
end)

describe("PlayerWeaponThrow：投掷物视觉按爆炸物 Visual.Scale 缩放", function()
  local ctx

  before_each(function()
    ctx = Weapon.new()
    ctx:set_up()
  end)

  after_each(function()
    ctx:tear_down()
  end)

  it("投掷爆炸物创建无碰撞 WorldUnit 并按物品 Visual.Mesh 与 Scale 渲染，缺视觉时安全兜底手榴弹且不改爆炸结算", function()
    local created_props = {}
    ctx.create_unit = function(unit_type, values)
      local unit = { destroyCount = 0, Position = values and values.Position or { x = 0, y = 0, z = 0 } }
      unit.Destroy = function() unit.destroyCount = unit.destroyCount + 1 end
      created_props[#created_props + 1] = { unitType = unit_type, values = values, unit = unit }
      return unit
    end
    local slot143 = ctx:give_explosive(ctx.player, "item143", 1)
    ctx.other.Character.Position = { x = 0, y = 2, z = 8 }
    assert.is_true(ctx:throw(ctx.player, slot143, { x = 0, y = 2, z = 10 }).ok)
    assert.equals(1, #created_props)
    local p143 = created_props[1]
    assert.equals("WorldUnit", p143.unitType)
    assert.equals("official://mesh/7000524", p143.values.RenderMeshId)
    assert.is_nil(p143.values.PhysicsMeshId)
    assert.is_false(p143.values.PhysicsActive)
    assert.is_false(p143.values.GravityEnabled)
    assert.is_false(p143.values.CanCollide)
    assert.is_false(p143.values.CanTouch)
    assert.is_false(p143.values.CanTrigger)
    assert.is_false(p143.values.CanQuery)
    assert.is_false(p143.values.Liftable)
    assert.is_true(p143.values.ModelVisible)
    assert.near(0.55, p143.values.Scale.x, 1e-5)
    assert.near(0.55, p143.values.Scale.y, 1e-5)
    assert.near(0.55, p143.values.Scale.z, 1e-5)

    local slot144 = ctx:give_explosive(ctx.player, "item144", 1)
    assert.is_true(ctx:throw(ctx.player, slot144, { x = 0, y = 2, z = 10 }).ok)
    assert.equals("WorldUnit", created_props[2].unitType)
    assert.equals("official://mesh/400814", created_props[2].values.RenderMeshId)

    local slot145 = ctx:give_explosive(ctx.player, "item145", 1)
    assert.is_true(ctx:throw(ctx.player, slot145, { x = 0, y = 2, z = 10 }).ok)
    assert.equals("WorldUnit", created_props[3].unitType)
    assert.equals("official://mesh/400810", created_props[3].values.RenderMeshId)

    -- 物品与分类均缺 Mesh 时，安全兜底官方手榴弹 official://mesh/400814
    local def145 = GameCfg.Items.Definitions.item145
    local cat_exp = PlaceholderAssets.Categories["爆炸物"]
    local saved_v, saved_cat_mesh = def145.Visual, cat_exp.Mesh
    def145.Visual = nil
    cat_exp.Mesh = nil
    local ok_fallback, err_fallback = pcall(function()
      local slot_fb = ctx:give_explosive(ctx.player, "item145", 1)
      assert.is_true(ctx:throw(ctx.player, slot_fb, { x = 0, y = 2, z = 10 }).ok)
      assert.equals("WorldUnit", created_props[4].unitType)
      assert.equals("official://mesh/400814", created_props[4].values.RenderMeshId)
    end)
    def145.Visual, cat_exp.Mesh = saved_v, saved_cat_mesh
    assert.is_true(ok_fallback, tostring(err_fallback))

    ctx:advance(GameCfg.Ability.Throw.FlightSec + 0.01)
    assert.equals(4, #ctx.applied)
    -- step_flights 倒序结算 4 发：item145(150), item145(150), item144(100), item143(50)
    assert.same({ 150, 150, 100, 50 }, {
      ctx.applied[1].amount,
      ctx.applied[2].amount,
      ctx.applied[3].amount,
      ctx.applied[4].amount,
    })
  end)
end)

describe("FishCarrier：活体极品特效缩放随载体 Scale 联动", function()
  local saved, Carrier, saved_cal

  before_each(function()
    saved = {
      game = rawget(_G, "game"),
      Vector3 = rawget(_G, "Vector3"),
      Color = rawget(_G, "Color"),
      Quaternion = rawget(_G, "Quaternion"),
    }
    saved_cal = FishCustomAssets.Entries.fish_001.Calibration
    _G.Vector3 = { New = vec }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
    _G.Quaternion = { FromEulerAngles = function(rx, ry, rz) return { rx = rx, ry = ry, rz = rz } end }
    Carrier = assert(loadfile("server/host/fish_carrier.lua"))()
    Carrier.carriers = {}
  end)

  after_each(function()
    FishCustomAssets.Entries.fish_001.Calibration = saved_cal
    _G.game, _G.Vector3 = saved.game, saved.Vector3
    _G.Color, _G.Quaternion = saved.Color, saved.Quaternion
    Carrier.carriers = {}
  end)

  it("活体极品鱼按默认活体缩放与 Calibration.Scale 联动缩放 PrimeVfx，显式 opts.Scale 与 mult 均生效", function()
    local next_id = 0
    local function create_unit(kind, props)
      next_id = next_id + 1
      local u = { UnitId = next_id, UnitType = kind, Destroy = function() end }
      for k, v in pairs(props or {}) do u[k] = v end
      if props and props.EnableController then
        u.Controller = { Health = 100, MaxHealth = 100, HealthChanged = signal(), Died = signal() }
      end
      return u
    end
    FishCustomAssets.Entries.fish_001.Calibration = { Scale = 2.0 }
    local carrier = assert(Carrier:spawn({
      CreateUnit = create_unit,
      fish_id = "item7",
      Position = vec(0, 2, 0),
      GravityEnabled = false,
    }))
    assert.is_not_nil(carrier.body.Scale)
    -- LiveScale(2.0) * Calibration(2.0) = 4.0 -> PrimeVfx = 0.8 * 4.0 = 3.2
    assert.near(4.0, carrier.body.Scale.x, 1e-5)
    assert.is_not_nil(carrier.prime_vfx)
    assert.near(3.2, carrier.prime_vfx.Scale.x, 1e-5)
    Carrier:despawn(carrier)

    -- 显式传入 opts.Scale 优先于默认活体缩放，仍叠乘 Calibration.Scale
    local custom_scale = assert(Carrier:spawn({
      CreateUnit = create_unit,
      fish_id = "item7",
      Scale = vec(1.5, 1.5, 1.5),
      Position = vec(0, 2, 0),
      GravityEnabled = false,
    }))
    assert.near(3.0, custom_scale.body.Scale.x, 1e-5)
    assert.near(2.4, custom_scale.prime_vfx.Scale.x, 1e-5)
    Carrier:despawn(custom_scale)

    -- 未配 Calibration 时传入 mult=2.0 -> 2.0 * 1.4 = 2.8
    FishCustomAssets.Entries.fish_001.Calibration = nil
    local mult_carrier = assert(Carrier:spawn({
      CreateUnit = create_unit,
      fish_id = "item7",
      mult = 2.0,
      Position = vec(0, 2, 0),
      GravityEnabled = false,
    }))
    assert.near(2.8, mult_carrier.body.Scale.x, 1e-5)
    assert.near(2.24, mult_carrier.prime_vfx.Scale.x, 1e-5)
    Carrier:despawn(mult_carrier)
  end)
end)
