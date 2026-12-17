local GameCfg = require("common.rules.game_cfg")
local GmFramework = require("common.rules.gm_framework")
local EconomyWorld = require("tests.support.economy_world")
local Host = require("tests.support.server_runtime_host")
local PlayerGM = require("server.gameplay.player.gm")
local PlayerWeapon = require("server.gameplay.player.weapon")

local function attach_full_character(world, player)
  local ch = Host.character({ x = 3, y = 0, z = 5 })
  player.Character = ch
  local tree = world.runtime:get_player_tree(player.UserId)
  if tree then tree.states.character:set(ch) end
  return ch, ch.Controller
end

describe("服务端开发 GM 框架（属性锁、战斗生存、清包、存档预设与扩展注册）", function()
  local world, ctrl

  before_each(function()
    world = EconomyWorld.new()
    _, ctrl = attach_full_character(world, world.player)
    -- 补发 DamageNotice 通道的 FireAllClients，避免 apply_damage 广播报错干扰。
    local notice = world.remote:get_re("DamageNotice")
    notice.FireAllClients = function(_, payload)
      world.events[#world.events + 1] = { name = "DamageNotice", value = payload }
    end
  end)

  after_each(function()
    if world then world:tear_down() end
    world, ctrl = nil, nil
  end)

  it("所有正常 GMResult 回包携带 locks、attackBonus 与 vitals，Debug 关闭时拒绝一切动作", function()
    world:request("GMAction", { action = "GetState" })
    local res = world:last_result("GMResult")
    assert.is_true(res.ok)
    assert.same(GmFramework.default_locks(), res.locks)
    assert.same(0, res.attackBonus)
    assert.is_table(res.vitals)
    assert.same(GameCfg.Vitals.MaxHealth, res.vitals.health)
    assert.same(GameCfg.Vitals.MaxHunger, res.vitals.hunger)
    assert.same("alive", res.vitals.phase)
    assert.is_number(res.vitals.walkSpeed)

    GameCfg.Debug.Enabled = false
    for _, req in ipairs({
      { action = "SetAttrLock", key = "god_mode", value = true },
      { action = "ResetAttrLocks" },
      { action = "SetAttack", value = 50 },
      { action = "FullRestore" },
      { action = "KillSelf" },
      { action = "ClearInventory", scope = "all" },
      { action = "ResetSave" },
      { action = "WipeSave" },
      { action = "ApplySavePreset", presetId = "rich" },
      { action = "SetAutosavePaused", paused = true },
    }) do
      world:request("GMAction", req)
      local denied = world:last_result("GMResult")
      assert.is_false(denied.ok, "调试关闭时应拒绝 " .. req.action)
    end
  end)

  it("god_mode 免疫伤害、核废料桶、饥饿扣血、引擎原生死亡并拒绝 KillSelf", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    world:request("GMAction", { action = "SetAttrLock", key = "god_mode", value = true })
    assert.is_true(world:last_result("GMResult").ok)
    assert.is_true(world:last_result("GMResult").locks.god_mode)

    -- 普通伤害被拦截
    assert.is_false(world.runtime.life:apply_damage(world.player, 60))
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)

    -- 携带核废料桶 + 饥饿归零推秒不扣血
    local barrel_id = GameCfg.Vitals.HeldDamage.ItemId
    world.data:add_item(barrel_id)
    tree.states.hunger:set(0)
    world:advance(5)
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)
    assert.same("alive", tree.states.life_phase:now())

    -- 引擎原生 Died 信号：禁止进死亡态，走 Reborn 维持满血存活
    ctrl.Health = 0
    ctrl.Died:Fire()
    assert.same("alive", tree.states.life_phase:now())
    assert.is_true(ctrl.reborn_count >= 1)
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)

    -- KillSelf 被无敌拒绝
    world:request("GMAction", { action = "KillSelf" })
    assert.is_false(world:last_result("GMResult").ok)
    assert.same("alive", tree.states.life_phase:now())
  end)

  it("lock_health 自动补齐低血量、伤害截断不跌破锁值且不致死；lock_hunger 自动补齐并冻结衰减", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    -- 先把血量与饥饿压低
    world:request("GMAction", { action = "SetHealth", value = 40 })
    world:request("GMAction", { action = "SetHunger", value = 30 })
    assert.same(40, tree.states.health:now())
    assert.same(30, tree.states.hunger:now())

    -- 批量开启锁血 60、锁饱 80：低于锁值时自动补齐
    world:request("GMAction", {
      action = "SetAttrLock",
      locks = { lock_health = 60, lock_hunger = 80 },
    })
    local res = world:last_result("GMResult")
    assert.is_true(res.ok)
    assert.same(60, res.locks.lock_health)
    assert.same(80, res.locks.lock_hunger)
    assert.same(60, tree.states.health:now())
    assert.same(80, tree.states.hunger:now())

    -- 已在锁血线上再受伤害被直接拦截
    assert.is_false(world.runtime.life:apply_damage(world.player, 30))
    assert.same(60, ctrl.Health)

    -- 抬高血量到 100 后受到 80 点致命伤害：仅扣 40 停在 60，不倒地
    world:request("GMAction", { action = "SetHealth", value = 100 })
    assert.same(100, ctrl.Health)
    assert.is_true(world.runtime.life:apply_damage(world.player, 80))
    assert.same(60, ctrl.Health)
    assert.same(60, tree.states.health:now())
    assert.same("alive", tree.states.life_phase:now())

    -- 推进多秒后饥饿度保持 80 不衰减
    world:advance(10)
    assert.same(80, tree.states.hunger:now())

    -- 非法批量补丁原子拒绝（不部分生效）
    world:request("GMAction", {
      action = "SetAttrLock",
      locks = { god_mode = true, speed_mult = 99 },
    })
    assert.is_false(world:last_result("GMResult").ok)
    assert.is_false(tree.states.gm_locks:now().god_mode)
  end)

  it("speed_mult 立即生效到控制器 WalkSpeed，倒地或麻痹时移速仍为 0", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    local base_walk = tree.memos.walk_speed:now()
    assert.is_true(base_walk > 0)

    world:request("GMAction", { action = "SetAttrLock", key = "speed_mult", value = 2 })
    local res = world:last_result("GMResult")
    assert.is_true(res.ok)
    assert.same(2, res.locks.speed_mult)
    assert.same(base_walk * 2, tree.memos.walk_speed:now())
    assert.same(base_walk * 2, ctrl.WalkSpeed)

    -- 麻痹时移速归零，不被 speed_mult 乘出正数
    tree:apply_modifier("paralyze", { duration = 5 })
    assert.same(0, tree.memos.walk_speed:now())
    assert.same(0, ctrl.WalkSpeed)
    tree:clear_modifier("paralyze")
    assert.same(base_walk * 2, ctrl.WalkSpeed)

    -- 倒地时移速同样归零
    world:request("GMAction", { action = "KillSelf" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.same("downed", tree.states.life_phase:now())
    assert.same(0, tree.memos.walk_speed:now())
    assert.same(0, ctrl.WalkSpeed)
  end)

  it("no_cooldown 与 infinite_ammo 在武器近战与射击中生效", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    local replies = {}
    local clock_now = 100
    local remote = Host.remote({
      on_client = function(name, _, payload)
        replies[#replies + 1] = { name = name, payload = payload }
      end,
    })
    local gun_id = next(GameCfg.Ability.Guns)
    assert.is_string(gun_id)
    local gun_cfg = GameCfg.Ability.Guns[gun_id]
    local session = {
      tree = tree,
      remote = remote,
      now = function() return clock_now end,
      melee_at = {},
      fire_at = {},
      mags = {},
      tracks = {},
      opts = {
        ability = {
          MeleeIndex = function() return 1 end,
          cast_ability = function() return true end,
        },
        new_hit = function() return { id = 1, targets = {} } end,
        apply_hit = function() return false end,
      },
    }

    -- 空手近战：无锁时连续攻击被冷却拦截
    PlayerWeapon.handle_attack(session, world.player, {})
    assert.is_true(replies[#replies].payload.ok)
    PlayerWeapon.handle_attack(session, world.player, {})
    assert.is_false(replies[#replies].payload.ok)
    assert.same("cooldown", replies[#replies].payload.reason)

    -- 开启 no_cooldown 后连击不被拦截
    world:request("GMAction", { action = "SetAttrLock", key = "no_cooldown", value = true })
    PlayerWeapon.handle_attack(session, world.player, {})
    assert.is_true(replies[#replies].payload.ok)

    -- 装备远程枪械：未开无限弹药时开枪扣弹、换弹中拒绝
    world.data:grant_weapon(gun_id, 1)
    world.data:hold_weapon(gun_id)
    tree:apply_save_snapshot(world.data, { force_push = true })

    local aim = { x = 1, y = 0, z = 0 }
    PlayerWeapon.handle_attack(session, world.player, { aim = aim })
    assert.is_true(replies[#replies].payload.ok)
    assert.same(gun_cfg.Magazine - 1, session.mags[gun_id].ammo)

    -- 模拟换弹中与空匣：无锁时被 reloading 拒绝
    session.mags[gun_id].ammo = 0
    session.mags[gun_id].reload_until = clock_now + 5
    PlayerWeapon.handle_attack(session, world.player, { aim = aim })
    assert.is_false(replies[#replies].payload.ok)
    assert.same("reloading", replies[#replies].payload.reason)

    -- 开启 infinite_ammo：取消换弹、补满弹匣且开枪不扣弹药
    world:request("GMAction", { action = "SetAttrLock", key = "infinite_ammo", value = true })
    PlayerWeapon.handle_attack(session, world.player, { aim = aim })
    assert.is_true(replies[#replies].payload.ok)
    assert.is_nil(session.mags[gun_id].reload_until)
    assert.same(gun_cfg.Magazine, session.mags[gun_id].ammo)
  end)

  it("SetAttack、ResetAttrLocks、FullRestore 与 KillSelf 行为正确，且离场清锁", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))

    -- SetAttack 校验与回包
    world:request("GMAction", { action = "SetAttack", value = -5 })
    assert.is_false(world:last_result("GMResult").ok)
    world:request("GMAction", { action = "SetAttack", value = 75 })
    local atk = world:last_result("GMResult")
    assert.is_true(atk.ok)
    assert.same(75, atk.attackBonus)
    assert.is_true(atk.damage >= 75)

    -- ResetAttrLocks 清锁并清零近战加成
    world:request("GMAction", { action = "SetAttrLock", key = "speed_mult", value = 1.5 })
    world:request("GMAction", { action = "ResetAttrLocks" })
    local reset_res = world:last_result("GMResult")
    assert.is_true(reset_res.ok)
    assert.same(GmFramework.default_locks(), reset_res.locks)
    assert.same(0, reset_res.attackBonus)

    -- 存活受损 + 饥饿 + weak/poison 异常 -> FullRestore 满血满饱清异常
    world:request("GMAction", { action = "SetHealth", value = 50 })
    world:request("GMAction", { action = "SetHunger", value = 20 })
    tree:apply_modifier("weak", { duration = 30 })
    tree:apply_modifier("poison", { duration = 10 })
    world:request("GMAction", { action = "FullRestore" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)
    assert.same(GameCfg.Vitals.MaxHunger, tree.states.hunger:now())
    assert.same(0, tree:get_modifier_remaining("weak"))
    assert.same(0, tree:get_modifier_remaining("poison"))

    -- KillSelf(dead) -> FullRestore 走 full_revive 恢复存活满血满饱
    world:request("GMAction", { action = "KillSelf", mode = "dead" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.same("dead", tree.states.life_phase:now())
    world:request("GMAction", { action = "FullRestore" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.same("alive", tree.states.life_phase:now())
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)
    assert.same(GameCfg.Vitals.MaxHunger, tree.states.hunger:now())

    -- 离场随树销毁自动清锁与攻击加成，重进后全部复位
    world:request("GMAction", { action = "SetAttrLock", key = "god_mode", value = true })
    world:request("GMAction", { action = "SetAttack", value = 100 })
    world:persist_ready()
    world:reconnect()
    local new_tree = assert(world.runtime:get_player_tree(world.player.UserId))
    assert.same(GmFramework.default_locks(), new_tree.states.gm_locks:now())
    world:request("GMAction", { action = "GetAttack" })
    assert.same(0, world:last_result("GMResult").attackBonus)
  end)

  it("ClearInventory 按 scope 精确清理容器与失效选中/手持状态", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    local ids = GameCfg.Items.ContainerId
    local gun_id = next(GameCfg.Ability.Guns)

    -- 填满物品栏使后续物品进入背包，并添加武器与鱼饵
    local bar_cap = world.data:item_bar_capacity()
    for _ = 1, bar_cap + 1 do world.data:add_item("starterRod") end
    world.data:grant_weapon(gun_id, 1)
    world.data:add_bait("worm", 10)
    world.data:select_slot(1)
    world.data:hold_slot(1)
    world.data:select_weapon(gun_id)
    world.data:select_bait("worm")
    tree:apply_save_snapshot(world.data, { force_push = true })

    -- 清空 itemBar：保留 backpack / weapons / bait，清除失效 selected_slot 与 held
    world:request("GMAction", { action = "ClearInventory", scope = "itemBar" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.is_nil(next(world.data.data.containers[ids.ItemBar]))
    assert.is_nil(world.data.data.selected_slot)
    assert.is_nil(world.data.extra.inventory.selection.held.kind)
    assert.is_not_nil(next(world.data.data.containers[ids.Backpack]))
    assert.same(1, world.data:weapon_count(gun_id))
    assert.same(10, world.data.data.Bait.worm)

    -- 清空 weapons：清除武器库与 selected_weapon
    world.data:hold_weapon(gun_id)
    world:request("GMAction", { action = "ClearInventory", scope = "weapons" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.same(0, world.data:weapon_count(gun_id))
    assert.is_nil(world.data.data.selected_weapon)
    assert.is_nil(world.data.extra.inventory.selection.held.kind)

    -- 清空 bait：清除鱼饵袋与 selected_bait
    world:request("GMAction", { action = "ClearInventory", scope = "bait" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.is_nil(world.data.data.Bait.worm)
    assert.is_nil(world.data.data.selected_bait)

    -- 清空 backpack
    world:request("GMAction", { action = "ClearInventory", scope = "backpack" })
    assert.is_true(world:last_result("GMResult").ok)
    assert.is_nil(next(world.data.data.containers[ids.Backpack]))

    -- 非法 scope 拒绝
    world:request("GMAction", { action = "ClearInventory", scope = "unknown_bag" })
    assert.is_false(world:last_result("GMResult").ok)
  end)

  it("SetAutosavePaused、ResetSave 与 ApplySavePreset 正确控制存档状态", function()
    local tree = assert(world.runtime:get_player_tree(world.player.UserId))

    -- SetAutosavePaused 切换
    world:request("GMAction", { action = "SetAutosavePaused", paused = true })
    assert.is_true(world:last_result("GMResult").ok)
    assert.is_true(world:last_result("GMResult").status.autosavePaused)
    world:request("GMAction", { action = "SetAutosavePaused", paused = false })
    assert.is_true(world:last_result("GMResult").ok)
    assert.is_false(world:last_result("GMResult").status.autosavePaused)

    -- ApplySavePreset(combat)：暂停自动存防误写、金币与满容与武器齐备、满血满饱
    world:request("GMAction", { action = "SetHealth", value = 30 })
    world:request("GMAction", { action = "SetHunger", value = 25 })
    world:request("GMAction", { action = "ApplySavePreset", presetId = "combat" })
    local preset_res = world:last_result("GMResult")
    assert.is_true(preset_res.ok)
    assert.is_true(preset_res.status.autosavePaused)
    assert.same(50000, world.data.data.coin)
    assert.same(#GameCfg.Items.UpgradePrices, world.data.data.upgrade_level)
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)
    assert.same(GameCfg.Vitals.MaxHunger, tree.states.hunger:now())

    -- 未知预设拒绝
    world:request("GMAction", { action = "ApplySavePreset", presetId = "not_exist" })
    assert.is_false(world:last_result("GMResult").ok)

    -- ResetSave(默认 persist=false)：内存重置、满血满饱、暂停自动存，不覆盖云端已保存金币
    world:request("GMAction", { action = "SaveState" })
    assert.same(50000, world:saved(world.player.UserId).coin)
    world:request("GMAction", { action = "SetHealth", value = 40 })
    world:request("GMAction", { action = "ResetSave" })
    local rst_mem = world:last_result("GMResult")
    assert.is_true(rst_mem.ok)
    assert.same(0, world.data.data.coin)
    assert.is_true(rst_mem.status.autosavePaused)
    assert.same(GameCfg.Vitals.MaxHealth, ctrl.Health)
    assert.same(50000, world:saved(world.player.UserId).coin)

    -- ResetSave(persist=true)：立即持久化并恢复自动存
    world:request("GMAction", { action = "ResetSave", persist = true })
    local rst_disk = world:last_result("GMResult")
    assert.is_true(rst_disk.ok)
    assert.is_false(rst_disk.status.autosavePaused)
    assert.same(0, world:saved(world.player.UserId).coin)

    -- WipeSave：物理删云端档并以全新会话（revision=1, epoch=1, sequence=0）重开，清锁/清加成/恢复自动存/回初始区落点
    local old_token = world.save:session(world.player.UserId).token
    world:request("GMAction", { action = "ApplySavePreset", presetId = "combat" })
    world:request("GMAction", { action = "SaveState" })
    world:request("GMAction", { action = "SetAttrLock", key = "god_mode", value = true })
    world:request("GMAction", { action = "SetAttack", value = 75 })
    world.data:set_zone("shrimpPond")
    world.player.Character.Position = { x = 999, y = 0, z = 999 }
    assert.same(50000, world:saved(world.player.UserId).coin)

    world:request("GMAction", { action = "WipeSave" })
    local wipe_res = world:last_result("GMResult")
    assert.is_true(wipe_res.ok)
    assert.is_false(wipe_res.status.autosavePaused)
    assert.same(1, wipe_res.status.revision)
    assert.same(1, wipe_res.status.epoch)
    assert.not_equals(old_token, world.save:session(world.player.UserId).token)
    assert.same(GmFramework.default_locks(), wipe_res.locks)
    assert.same(0, wipe_res.attackBonus)
    assert.same(0, world.data.data.coin)
    assert.same(0, tree.states.coin:now())
    assert.same(GameCfg.Ferry.HomeZone, world.data.data.Zone)
    assert.same(GameCfg.Ferry.HomeZone, tree.states.zone_id:now())
    local fresh_saved = world:saved(world.player.UserId)
    assert.same(0, fresh_saved.coin)
    assert.same(0, fresh_saved.meta.sequence)
    assert.same(0, #fresh_saved.meta.operations)
    local home_spot = GameCfg.zone_scene(GameCfg.Ferry.HomeZone, world.save.zone_snapshot or world.data.zone_snapshot)
    assert.is_table(home_spot and home_spot.SafeSpot)
    assert.same(home_spot.SafeSpot.x, world.player.Character.Position.x)
    assert.same(home_spot.SafeSpot.z, world.player.Character.Position.z)
  end)

  it("PlayerGM.register_action 支持外部模块扩展动作并同步注册到 GmFramework", function()
    local ok, err = PlayerGM.register_action("CustomPing", function(_mgr, data, payload)
      local bonus = tonumber(payload.bonus) or 0
      if bonus <= 0 then return false, "bonus 须为正数" end
      return data:add_coin(bonus, nil, "gm-custom")
    end, { domain = "custom", label = "自定义测试发币", sync = true })
    assert.is_true(ok, tostring(err))
    assert.is_not_nil(GmFramework.get_command("CustomPing"))

    local tree = assert(world.runtime:get_player_tree(world.player.UserId))
    world:request("GMAction", { action = "CustomPing", bonus = 123 })
    local res = world:last_result("GMResult")
    assert.is_true(res.ok)
    assert.same(123, world.data.data.coin)
    assert.same(123, tree.states.coin:now())
    assert.is_table(res.locks)

    GameCfg.Debug.Enabled = false
    world:request("GMAction", { action = "CustomPing", bonus = 100 })
    assert.is_false(world:last_result("GMResult").ok)
    assert.same(123, world.data.data.coin)
  end)
end)
