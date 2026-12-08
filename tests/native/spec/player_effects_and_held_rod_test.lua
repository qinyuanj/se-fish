-- #297-A1a 契约测试：PlayerEffects（属性派生与持续效果计时/层数主权）与 HeldItemProjection（左手持竿投影）。
-- 失败方式先列：
--   1. AttrModel/BodyScale 派生公式漂移，或药水/武器升级超限时未封顶，或角色重建未重新捕获基准移速；
--   2. poison/burn 叠层超 5 层、刷新清零层数或丢失 DoT 跳伤相位/末次来源、来源离场后仍继续扣血；
--   3. frost 叠加衰减超过 30%，或 weak + frost 未正确叠乘（0.5 * 0.7 = 0.35）；
--   4. paralyze 0.5s 亚秒到期失灵，或麻痹错误退出外层 alive 相位；
--   5. weak 在角色空窗期继续流失或角色重建后丢失剩余秒数；
--   6. HeldItemProjection 在切槽/角色重建/树 dispose 后未逆序销毁模型与挂点，或模型创建失败时泄漏挂点。

local GameCfg = require("common.rules.game_cfg")
local BodyScale = require("common.rules.body_scale")
local SpokeClock = require("common.rules.spoke_clock")
local spoke = require("common.packages.spoke.api")
local Player = require("server.gameplay.player")
local PlayerEffects = require("server.gameplay.player.effects")
local HeldItemProjection = require("server.host.held_item_projection")

local State = spoke.State
local Effect = spoke.Effect
local SpokeTree = spoke.SpokeTree

local function make_ready_data(player, overrides)
  overrides = overrides or {}
  return {
    Player = player,
    inited = true,
    load_state = "ready",
    data = {
      coin = overrides.coin or 0,
      Zone = overrides.zone or "fishPond",
      selected_slot = overrides.selected_slot,
    },
    extra = {
      growth = {
        potions = {
          item168 = overrides.body_potions or 0,
          item167 = overrides.speed_potions or 0,
        },
        upgrades = overrides.upgrades or {},
      },
      survival = {
        health = overrides.health or GameCfg.Vitals.MaxHealth,
        hunger = overrides.hunger or GameCfg.Vitals.MaxHunger,
        downed = false,
        dead = false,
        weakRemaining = overrides.weak_remaining or 0,
      },
    },
  }
end

local function make_character(walk_speed)
  return {
    Name = "EggyCharacter",
    Controller = { WalkSpeed = walk_speed or 7 },
  }
end

local function spawn_with_effects(opts)
  opts = opts or {}
  local clock = opts.clock or SpokeClock.new(100)
  local player = opts.player or { UserId = opts.user_id or 7001, Character = opts.character }
  local data = make_ready_data(player, opts.data_overrides)
  local dot_ticks = {}
  local leaf_events = {}

  local pt = Player.spawn({
    player = player,
    data = data,
    clock = clock,
    mounts = {
      attributes = function(s2, tree)
        PlayerEffects.mount(s2, tree, {
          on_dot_tick = function(target_tree, kind, damage, source, stacks)
            dot_ticks[#dot_ticks + 1] = {
              user_id = target_tree.user_id,
              kind = kind,
              damage = damage,
              source = source,
              stacks = stacks,
              now = clock.now(),
            }
          end,
          on_mount_modifier_leaf = function(es, _, kind, entry)
            leaf_events[#leaf_events + 1] = "mount:" .. kind .. ":stacks=" .. tostring(entry.stacks)
            es:on_cleanup(function()
              leaf_events[#leaf_events + 1] = "cleanup:" .. kind
            end)
          end,
        })
      end,
    },
  })

  return pt, clock, dot_ticks, leaf_events
end

describe("PlayerEffects：确定性属性派生（AttrModel / BodyScale）", function()
  it("药水成长、武器升级与基准移速变更时确定性重算且正确封顶", function()
    local char1 = make_character(8)
    local pt = spawn_with_effects({
      character = char1,
      data_overrides = {
        body_potions = 2,
        speed_potions = 3,
        upgrades = { melee = 2, ranged = 1, explosive = 3 },
      },
    })

    assert.equals(420, pt.memos.max_health:now())
    assert.near(1.4, pt.memos.body_scale:now(), 1e-9)
    assert.is_false(pt.memos.body_scale_capped:now())
    assert.near(BodyScale.derive(1.4).CameraDistance, pt.memos.body_derived:now().CameraDistance, 1e-9)
    assert.near(BodyScale.derive(1.4).InteractRange, pt.memos.body_derived:now().InteractRange, 1e-9)
    assert.near(8 * 1.3, pt.memos.walk_speed:now(), 1e-9)
    assert.near(1.2, pt.memos.weapon_damage_scales:now().melee, 1e-9)

    -- 封顶成长：10 变大（900 血、3 倍体型）、20 加速（3 倍速）
    spoke.batch(function()
      pt.states.potion_big_count:set(99)
      pt.states.potion_speed_count:set(99)
      pt.states.shop_upgrades:set({ melee = 5, ranged = 2, explosive = 1 })
    end)
    assert.equals(900, pt.memos.max_health:now())
    assert.near(3, pt.memos.body_scale:now(), 1e-9)
    assert.is_true(pt.memos.body_scale_capped:now())
    assert.near(8 * 3, pt.memos.walk_speed:now(), 1e-9)
    assert.near(GameCfg.Shop.damage_scale("melee", 5), pt.memos.weapon_damage_scales:now().melee, 1e-9)

    -- 角色重建后重新捕获新角色基准移速
    local char2 = make_character(10)
    pt.states.character:set(char2)
    assert.near(10 * 3, pt.memos.walk_speed:now(), 1e-9)

    pt:dispose()
  end)
end)

describe("PlayerEffects：持续效果计时与层数主权", function()
  it("poison 与 burn 叠层上限 5、刷新保留跳伤相位与末次来源、来源离场与到期清空零残留", function()
    local pt, clock, dot_ticks, leaf_events = spawn_with_effects({
      character = make_character(7),
    })
    local src1 = { UserId = 9001 }
    local src2 = { UserId = 9002 }

    assert.is_true(pt:apply_modifier("poison", { source = src1 }))
    clock:advance(0.5)
    assert.is_true(pt:apply_modifier("poison", { source = src2 }))
    assert.equals(2, pt:get_modifier_stacks("poison"))
    assert.near(3, pt:get_modifier_remaining("poison"), 1e-9)

    -- 100.0 -> 101.0 第一跳：2 层 × 1 = 2，来源为末次命中 src2
    clock:advance(0.5)
    assert.equals(1, #dot_ticks)
    assert.equals("poison", dot_ticks[1].kind)
    assert.equals(2, dot_ticks[1].damage)
    assert.equals(src2, dot_ticks[1].source)

    -- 叠到超上限 6 次仍钳制在 5 层
    for _ = 1, 6 do
      pt:apply_modifier("poison", { source = src2 })
    end
    assert.equals(5, pt:get_modifier_stacks("poison"))

    -- 再推进 3 秒：102、103、104 各跳 5 点，并在 104.0 到期注销叶子
    clock:advance(3)
    assert.equals(4, #dot_ticks)
    assert.equals(5, dot_ticks[2].damage)
    assert.equals(5, dot_ticks[4].damage)
    assert.equals(0, pt:get_modifier_stacks("poison"))
    assert.equals(0, pt:get_modifier_remaining("poison"))
    assert.same({ "mount:poison:stacks=1", "cleanup:poison" }, leaf_events)

    -- 到期后不再产生跳伤
    clock:advance(2)
    assert.equals(4, #dot_ticks)

    -- burn（每层 4 点）在来源离场时被清除，不再跳伤
    assert.is_true(pt:apply_modifier("burn", { source = src1 }))
    assert.is_true(pt:apply_modifier("burn", { source = src1 }))
    clock:advance(1)
    assert.equals(5, #dot_ticks)
    assert.equals("burn", dot_ticks[5].kind)
    assert.equals(8, dot_ticks[5].damage)

    pt:clear_modifiers_by_source(src1)
    assert.equals(0, pt:get_modifier_stacks("burn"))
    clock:advance(2)
    assert.equals(5, #dot_ticks)

    pt:dispose()
  end)

  it("paralyze 0.5s 亚秒由 SpokeClock.on_frame 驱动，仅关 can_act 与移速归零、不退出 alive 相位", function()
    local pt, clock = spawn_with_effects({
      character = make_character(7),
    })

    local alive_mounts, alive_cleanups = 0, 0
    pt:mount_phase("alive", "ParalyzeSafetyProbe", function(s)
      alive_mounts = alive_mounts + 1
      s:on_cleanup(function()
        alive_cleanups = alive_cleanups + 1
      end)
    end)

    assert.is_true(pt.memos.is_alive:now())
    assert.is_true(pt.memos.can_act:now())
    assert.near(7, pt.memos.walk_speed:now(), 1e-9)

    assert.is_true(pt:apply_modifier("paralyze"))
    assert.is_true(pt.memos.is_alive:now())
    assert.is_false(pt.memos.can_act:now())
    assert.equals(0, pt.memos.move_multiplier:now())
    assert.equals(0, pt.memos.walk_speed:now())
    assert.equals(1, alive_mounts)
    assert.equals(0, alive_cleanups)

    -- 推进 0.3s 刷新麻痹（不叠加，仍为 0.5s）
    clock:advance(0.3)
    assert.is_false(pt.memos.can_act:now())
    assert.is_true(pt:apply_modifier("paralyze"))
    assert.near(0.5, pt:get_modifier_remaining("paralyze"), 1e-9)

    -- 推进 0.5s 亚秒精确到期恢复
    clock:advance(0.5)
    assert.is_true(pt.memos.can_act:now())
    assert.equals(1, pt.memos.move_multiplier:now())
    assert.near(7, pt.memos.walk_speed:now(), 1e-9)
    assert.equals(1, alive_mounts)
    assert.equals(0, alive_cleanups)

    pt:dispose()
  end)

  it("frost 不可叠加且与 weak 叠乘（0.35），weak 在角色空窗期暂停并在重建后保留剩余秒数", function()
    local char1 = make_character(10)
    local pt, clock = spawn_with_effects({
      character = char1,
      data_overrides = { weak_remaining = 40 },
    })

    assert.is_true(pt.states.is_weak:now())
    assert.near(40, pt:get_modifier_remaining("weak"), 1e-9)
    assert.near(0.5, pt.memos.move_multiplier:now(), 1e-9)

    -- 叠加 frost（30% 减速）→ 0.5 * 0.7 = 0.35；重复施加 frost 不叠加只刷新
    assert.is_true(pt:apply_modifier("frost"))
    assert.near(0.35, pt.memos.move_multiplier:now(), 1e-9)
    assert.near(3.5, pt.memos.walk_speed:now(), 1e-9)
    clock:advance(1)
    assert.is_true(pt:apply_modifier("frost"))
    assert.equals(1, pt:get_modifier_stacks("frost"))
    assert.near(0.35, pt.memos.move_multiplier:now(), 1e-9)

    -- 角色销毁空窗：清除非持久 frost，冻结 weak 剩余 39 秒不继续流失
    pt.states.character:set(nil)
    assert.equals(0, pt:get_modifier_remaining("frost"))
    assert.near(39, pt:get_modifier_remaining("weak"), 1e-9)

    clock:advance(20)
    assert.near(39, pt:get_modifier_remaining("weak"), 1e-9)

    -- 角色重建：恢复 weak 倒计时，5 秒后剩余 34 秒
    pt.states.character:set(make_character(10))
    clock:advance(5)
    assert.near(34, pt:get_modifier_remaining("weak"), 1e-9)

    -- 再走 34 秒到期恢复正常移速
    clock:advance(34)
    assert.equals(0, pt:get_modifier_remaining("weak"))
    assert.is_false(pt.states.is_weak:now())
    assert.equals(1, pt.memos.move_multiplier:now())
    assert.near(10, pt.memos.walk_speed:now(), 1e-9)

    pt:dispose()
  end)
end)

describe("HeldItemProjection：左手持竿外观纯输出与 on_cleanup 对称销毁", function()
  local saved_vec3, saved_color

  before_each(function()
    saved_vec3 = rawget(_G, "Vector3")
    saved_color = rawget(_G, "Color")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector3 = saved_vec3
    _G.Color = saved_color
    saved_vec3, saved_color = nil, nil
  end)

  it("持竿/切换手持/角色重建/dispose 均对称创建并逆序销毁模型与挂点，模型失败自动回滚挂点", function()
    local created = {}
    local destroyed = {}
    local fail_model = false

    local function create_unit(unit_type, props)
      if fail_model and unit_type == "WorldUnit" then
        error("mock-model-fail")
      end
      local unit = {
        Type = unit_type,
        Props = props,
        Destroy = function(self)
          destroyed[#destroyed + 1] = self.Props.Name
        end,
      }
      created[#created + 1] = unit
      return unit
    end

    -- 代理角色（模拟引擎 userdata 成员访问）
    local char1 = setmetatable({}, { __index = { Name = "ProxyChar1" } })
    local char2 = setmetatable({}, { __index = { Name = "ProxyChar2" } })
    local character_state = State.new("character", char1)
    local item_state = State.new("held_visual_item_id", GameCfg.Items.Id.StarterRod)

    local fake_tree = {
      user_id = 8801,
      states = { character = character_state },
      memos = { held_visual_item_id = item_state },
    }

    local errors = {}
    local root = Effect.new("HeldRodTestRoot", function(s)
      HeldItemProjection.mount(s, fake_tree, {
        create_unit = create_unit,
        on_error = function(msg) errors[#errors + 1] = msg end,
      })
    end)
    local tree = SpokeTree.spawn("HeldRodTestTree", root)

    -- 首帧创建挂点 + 模型
    assert.equals(2, #created)
    assert.equals("SkeletalSocketMount", created[1].Type)
    assert.equals("HeldRodMount_8801", created[1].Props.Name)
    assert.equals(char1, created[1].Props.Parent)
    assert.equals("WorldUnit", created[2].Type)
    assert.equals("HeldRod_8801", created[2].Props.Name)
    assert.equals(created[1], created[2].Props.Parent)
    assert.equals(created[2], fake_tree.held_visual_model)
    assert.equals(created[2], fake_tree.held_rod_model)
    assert.same({}, destroyed)

    -- 角色重建：逆序销毁旧模型与旧挂点，再为新角色创建新实例
    character_state:set(char2)
    assert.same({ "HeldRod_8801", "HeldRodMount_8801" }, destroyed)
    assert.equals(4, #created)
    assert.equals(char2, created[3].Props.Parent)
    assert.equals(created[4], fake_tree.held_visual_model)
    assert.equals(created[4], fake_tree.held_rod_model)

    -- 卸下手持：销毁当前模型与挂点，不新建
    item_state:set(nil)
    assert.equals(4, #destroyed)
    assert.equals(4, #created)
    assert.is_nil(fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)

    -- 模型创建失败时自动回滚已建挂点并上报错误
    fail_model = true
    item_state:set(GameCfg.Items.Id.StarterRod)
    assert.equals(5, #created)
    assert.equals(5, #destroyed)
    assert.equals("HeldRodMount_8801", destroyed[5])
    assert.equals(1, #errors)
    assert.is_nil(fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)

    -- 恢复正常后重新持竿，并在 tree:dispose() 时彻底销毁零残留
    fail_model = false
    item_state:set(nil)
    item_state:set(GameCfg.Items.Id.StarterRod)
    assert.equals(7, #created)
    assert.equals(created[7], fake_tree.held_visual_model)
    assert.equals(created[7], fake_tree.held_rod_model)
    local before_dispose = #destroyed
    tree:dispose()
    assert.equals(before_dispose + 2, #destroyed)
    assert.equals("HeldRod_8801", destroyed[#destroyed - 1])
    assert.equals("HeldRodMount_8801", destroyed[#destroyed])
    assert.is_nil(fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)
  end)

  it("resolve_visual_item_id 覆盖鱼竿/鱼获/武器优先级与 selected_weapon 回退，并屏蔽特殊道具", function()
    local rod_id = GameCfg.Items.Id.StarterRod
    local bar = {
      [1] = { itemId = rod_id, count = 1 },
      [2] = { itemId = "tilapia", count = 1 },
      [3] = { itemId = "eelHead", count = 1 },
      [4] = { itemId = "item169", count = 1 },
      [5] = { itemId = "item170", count = 1 },
    }
    -- 既有契约：held.kind == "slot" 指向空槽时不回退到 selected_slot 或 selected_weapon
    assert.equals(rod_id, HeldItemProjection.resolve_visual_item_id({ kind = nil }, 1, bar))
    assert.equals(rod_id, HeldItemProjection.resolve_visual_item_id({ kind = "slot", slot = 1 }, nil, bar))
    assert.is_nil(HeldItemProjection.resolve_visual_item_id({ kind = "slot", slot = 6 }, 1, bar, "item134"))

    -- 鱼获（自定义鱼与占位极品鱼）均开放手部挂点解析
    assert.equals("tilapia", HeldItemProjection.resolve_visual_item_id({ kind = nil }, 2, bar))
    assert.equals("eelHead", HeldItemProjection.resolve_visual_item_id({ kind = nil }, 3, bar))
    assert.equals("tilapia", HeldItemProjection.resolve_visual_item_id({ kind = "slot", slot = 2 }, 1, bar))

    -- held.kind == "weapon" 优先于 selected_slot 与 selected_weapon
    assert.equals("item134", HeldItemProjection.resolve_visual_item_id({ kind = "weapon", id = "item134" }, 1, bar, "item137"))
    assert.equals("item137", HeldItemProjection.resolve_visual_item_id({ kind = "weapon", id = "item137" }, 2, bar))

    -- 未选中有效槽位时回退到 selected_weapon
    assert.equals("item134", HeldItemProjection.resolve_visual_item_id({ kind = nil }, nil, bar, "item134"))
    assert.equals("item137", HeldItemProjection.resolve_visual_item_id({ kind = nil }, 6, bar, "item137"))

    -- 特殊道具（风神之翼/哥斯拉）不配 Socket，且选中时不回退到 selected_weapon
    assert.is_nil(HeldItemProjection.resolve_visual_item_id({ kind = nil }, 4, bar, "item134"))
    assert.is_nil(HeldItemProjection.resolve_visual_item_id({ kind = nil }, 5, bar, "item137"))
    assert.is_nil(HeldItemProjection.resolve_visual_item_id({ kind = "slot", slot = 4 }, 1, bar, "item134"))
  end)

  it("鱼竿/武器/自定义鱼/占位鱼切换正确选择挂点、网格与着色，且仅鱼竿写 held_rod_model", function()
    local FishCustomAssets = require("common.cfg.fish_custom_assets")
    local created = {}
    local destroyed = {}

    local function create_unit(unit_type, props)
      local unit = {
        Type = unit_type,
        Props = props,
        Destroy = function(self)
          destroyed[#destroyed + 1] = self.Props.Name
        end,
      }
      created[#created + 1] = unit
      return unit
    end

    local char = { Name = "Hero" }
    local character_state = State.new("character", char)
    local item_state = State.new("held_visual_item_id", GameCfg.Items.Id.StarterRod)
    local fake_tree = {
      user_id = 8802,
      states = { character = character_state },
      memos = { held_visual_item_id = item_state },
    }

    local root = Effect.new("HeldSwitchRoot", function(s)
      HeldItemProjection.mount(s, fake_tree, { create_unit = create_unit })
    end)
    local tree = SpokeTree.spawn("HeldSwitchTree", root)

    -- 1. 鱼竿：左手挂点，设 ModelColor1，held_rod_model 非空，不传 SocketRotation
    assert.equals(2, #created)
    assert.equals("l_weapon", created[1].Props.SocketName)
    assert.is_nil(created[1].Props.SocketRotation)
    assert.equals("official://mesh/50450", created[2].Props.RenderMeshId)
    assert.is_table(created[2].Props.ModelColor1)
    assert.equals(created[2], fake_tree.held_visual_model)
    assert.equals(created[2], fake_tree.held_rod_model)

    -- 2. 近战武器（item134）：先逆序销毁鱼竿，再建右手挂点，held_rod_model 置 nil
    item_state:set("item134")
    assert.same({ "HeldRod_8802", "HeldRodMount_8802" }, destroyed)
    assert.equals(4, #created)
    assert.equals("r_weapon", created[3].Props.SocketName)
    assert.equals("official://mesh/400803", created[4].Props.RenderMeshId)
    assert.is_table(created[4].Props.ModelColor1)
    assert.equals(created[4], fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)

    -- 3. 远程武器（item137）：右手挂点，held_rod_model 保持 nil
    item_state:set("item137")
    assert.equals(4, #destroyed)
    assert.equals(6, #created)
    assert.equals("r_weapon", created[5].Props.SocketName)
    assert.equals("official://mesh/40595", created[6].Props.RenderMeshId)
    assert.equals(created[6], fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)

    -- 4. 自定义鱼（tilapia）：右手挂点、custom:// 网格、不设 ModelColor1、缩放落在 [HeldScale, HeldMaxScale]
    item_state:set("tilapia")
    assert.equals(6, #destroyed)
    assert.equals(8, #created)
    assert.equals("r_weapon", created[7].Props.SocketName)
    assert.equals(FishCustomAssets.get_species_asset("tilapia").Mesh, created[8].Props.RenderMeshId)
    assert.is_nil(created[8].Props.ModelColor1)
    assert.is_true(
      created[8].Props.Scale.x >= FishCustomAssets.Scale.HeldScale
        and created[8].Props.Scale.x <= FishCustomAssets.Scale.HeldMaxScale
    )
    assert.near(FishCustomAssets.Scale.HeldScale, created[8].Props.Scale.x, 1e-4)
    assert.equals(created[8], fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)

    -- 5. 占位极品食物（eelHead，非自定义网格）：右手挂点、占位网格、设 ModelColor1
    item_state:set("eelHead")
    assert.equals(8, #destroyed)
    assert.equals(10, #created)
    assert.equals("r_weapon", created[9].Props.SocketName)
    assert.equals("official://mesh/7000557", created[10].Props.RenderMeshId)
    assert.is_table(created[10].Props.ModelColor1)
    assert.equals(created[10], fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)

    -- 6. 特殊道具直接调 create_visual 返回 no-visual 且不建点
    local m, u, err = HeldItemProjection.create_visual(create_unit, 8802, char, "item169")
    assert.is_nil(m)
    assert.is_nil(u)
    assert.equals("no-visual", err)
    assert.equals(10, #created)

    -- 7. 切回鱼竿恢复 held_rod_model，最后 dispose 置 nil
    item_state:set(GameCfg.Items.Id.StarterRod)
    assert.equals(12, #created)
    assert.equals(created[12], fake_tree.held_visual_model)
    assert.equals(created[12], fake_tree.held_rod_model)
    tree:dispose()
    assert.is_nil(fake_tree.held_visual_model)
    assert.is_nil(fake_tree.held_rod_model)
    assert.equals(12, #destroyed)
  end)

  it("BodyScale 1x/2x/3x 创建与实时联动缩放挂点偏移与子模型，且透传 Calibration.YawOffset", function()
    local FishCustomAssets = require("common.cfg.fish_custom_assets")
    local saved_quat = rawget(_G, "Quaternion")
    local entry = assert(FishCustomAssets.get_species_asset("tilapia"))
    local saved_cal = entry.Calibration
    local saved_rod_offset = GameCfg.Items.RodVisual.SocketOffset
    local ok, err = pcall(function()
      _G.Quaternion = {
        FromEulerAngles = function(rx, ry, rz)
          return { rx = rx, ry = ry, rz = rz }
        end,
      }
      GameCfg.Items.RodVisual.SocketOffset = { x = 0.1, y = 0.2, z = -0.3 }
      local created = {}
      local function create_unit(unit_type, props)
        local unit = {
          Type = unit_type,
          Props = props,
          Scale = props.Scale,
          SocketOffset = props.SocketOffset,
          SocketRotation = props.SocketRotation,
          Destroy = function() end,
        }
        created[#created + 1] = unit
        return unit
      end

      local char = { Name = "BigHero" }
      local character_state = State.new("character", char)
      local item_state = State.new("held_visual_item_id", GameCfg.Items.Id.StarterRod)
      local body_scale_state = State.new("body_scale", 2)
      local fake_tree = {
        user_id = 8803,
        states = { character = character_state },
        memos = { held_visual_item_id = item_state, body_scale = body_scale_state },
      }

      local root = Effect.new("HeldBodyScaleRoot", function(s)
        HeldItemProjection.mount(s, fake_tree, { create_unit = create_unit })
      end)
      local tree = SpokeTree.spawn("HeldBodyScaleTree", root)

      -- 初始 2x：挂点偏移保留负号放大，模型等比放大（鱼竿基准 0.44/0.55/0.44）
      local mount, model = created[1], created[2]
      assert.near(0.2, mount.SocketOffset.x, 1e-6)
      assert.near(0.4, mount.SocketOffset.y, 1e-6)
      assert.near(-0.6, mount.SocketOffset.z, 1e-6)
      assert.near(0.88, model.Scale.x, 1e-6)
      assert.near(1.10, model.Scale.y, 1e-6)
      assert.near(0.88, model.Scale.z, 1e-6)

      -- 运行期变大至 3x 与恢复 1x：实时更新不重建单位
      body_scale_state:set(3)
      assert.equals(2, #created)
      assert.near(0.3, mount.SocketOffset.x, 1e-6)
      assert.near(-0.9, mount.SocketOffset.z, 1e-6)
      assert.near(1.32, model.Scale.x, 1e-6)
      assert.near(1.65, model.Scale.y, 1e-6)

      body_scale_state:set(1)
      assert.near(-0.3, mount.SocketOffset.z, 1e-6)
      assert.near(0.44, model.Scale.x, 1e-6)

      -- 临时 Calibration.YawOffset 与 Scale 透传到自定义鱼手持挂点
      entry.Calibration = { Scale = 1.2, YawOffset = 90 }
      item_state:set("tilapia")
      local fish_mount, fish_model = created[3], created[4]
      assert.is_table(fish_mount.SocketRotation)
      assert.near(math.rad(90), fish_mount.SocketRotation.ry, 1e-6)
      assert.near(FishCustomAssets.Scale.HeldScale * 1.2, fish_model.Scale.x, 1e-4)

      tree:dispose()
    end)
    entry.Calibration = saved_cal
    GameCfg.Items.RodVisual.SocketOffset = saved_rod_offset
    _G.Quaternion = saved_quat
    if not ok then error(err, 0) end
  end)
end)
