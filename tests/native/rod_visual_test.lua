-- 迁移自 tests/gameplay/rod_visual_test.lua（#85）。
-- it 名字沿用旧方法名，注册顺序 = LuaUnit sortedPairs 的实际执行顺序。

local GameCfg = require('common.rules.game_cfg')
local Mgr = require('server.host.player_data_host')
local ServerRuntime = require('server.runtime.server_runtime')

local function signal()
  local callbacks = {}
  return {
    Connect = function(_, fn)
      callbacks[#callbacks + 1] = fn
      return { Disconnect = function() for i, cb in ipairs(callbacks) do
        if cb == fn then callbacks[i] = nil end
      end end }
    end,
    Fire = function(_, ...) for _, cb in ipairs(callbacks) do cb(...) end end,
  }
end

describe('鱼竿外观挂载（PlayerDataHost）', function()
  local env
  local restore

  before_each(function()
    -- #49：进图白送只在调试开关下发放，这些用例沿用它的起始库存（鱼竿在第 1 格、蚯蚓若干）
    -- 快照先于任何改动，夹具中途失败时 after_each 仍能还原。
    restore = {
      GrantDebug = require('common.rules.game_cfg').Debug,
      game = _G.game,
      Vector3 = _G.Vector3,
      Color = _G.Color,
      remote = Mgr.remote,
    }
    env = { failKind = nil, created = {}, events = {} }
    require('common.rules.game_cfg').Debug = { Enabled = true, InitialGrants = restore.GrantDebug.InitialGrants }
    local world = { CreateUnit = function(_, kind, props)
      if env.failKind == kind then return nil end
      local unit = { Kind = kind, Destroyed = false }
      for key, value in pairs(props) do unit[key] = value end
      function unit:Destroy() self.Destroyed = true end
      env.created[#env.created + 1] = unit
      return unit
    end }
    _G.game = { GetService = function(_, name) if name == 'World' then return world end end }
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    -- 鱼竿模型带 ModelColor1，服务端要 Color.New；原生逐例隔离后不能再蹭别的套件的残留全局。
    _G.Color = { New = function(...) return { ... } end }
    env.remote = { check_recd = function() return false end, get_re = function(_, name)
      if not env.events[name] then
        env.events[name] = {
          OnServerEvent = signal(),
          FireClient = function(_, player, state) player.lastState = state end,
        }
      end
      return env.events[name]
    end }
    Mgr.remote = env.remote
    env.player = { UserId = 34001, Character = { Name = 'Eggy' },
      CharacterAdded = signal(), CharacterRemoving = signal() }
    function env.player:SetAttribute() end
    env.runtime = ServerRuntime.new({
      remote = env.remote,
      player_data = Mgr,
      bait_spots = { Enabled = false },
      create_unit = function(kind, props)
        return world:CreateUnit(kind, props)
      end,
      on_item_bar_state = function(p, snapshot)
        env.remote:get_re('ItemBarState'):FireClient(p, snapshot)
      end,
    })
    env.runtime:start()
    env.runtime:mark_started()
    env.join = function(p)
      env.runtime:on_player_added(p)
      local data = Mgr:get_data_inst(p)
      if data then env.runtime:on_save_ready(p, data) end
    end
    env.leave = function(p)
      env.runtime:on_player_removing(p)
    end
    local function sync()
      local t = env.runtime:get_player_tree(env.player.UserId)
      if t then t:apply_save_snapshot(Mgr:get_data_inst(env.player), { force_push = true }) end
    end
    env.sync = sync
    env.join(env.player)
  end)

  after_each(function()
    -- 顺序与旧 tear_down 一致：先还原 Debug 开关，再送走玩家，最后还原全局。
    if restore then
      require('common.rules.game_cfg').Debug = restore.GrantDebug
    end
    if env and env.runtime then
      env.runtime:shutdown()
    end
    if env and env.player then
      Mgr:on_player_removing(env.player)
    end
      if restore then
      _G.game = restore.game
      _G.Vector3 = restore.Vector3
      _G.Color = restore.Color
      Mgr.remote = restore.remote
    end
    env = nil
    restore = nil
  end)

  local function select(index)
    env.events.ItemBarAction.OnServerEvent:Fire(env.player, { action = 'SelectSlot', value = index })
  end

  it('test_disconnect_and_partial_spawn_failure_cleanup', function()
    select(1)
    local mount, model = env.created[1], env.created[2]
    env.leave(env.player)
    assert.is_true(mount.Destroyed)
    assert.is_true(model.Destroyed)
    env.player.CharacterAdded:Fire({ Name = 'late' })
    assert.same(2, #env.created)
    local function sync()
      local t = env.runtime:get_player_tree(env.player.UserId)
      if t then t:apply_save_snapshot(Mgr:get_data_inst(env.player), { force_push = true }) end
    end
    env.sync = sync
    env.join(env.player)
    env.failKind = 'WorldUnit'
    select(1)
    assert.is_true(env.created[3].Destroyed)
    assert.same(3, #env.created)
    env.failKind = nil
    Mgr:send_item_bar(env.player)
    env.sync()
    assert.same(5, #env.created)
    assert.is_false(env.created[4].Destroyed)
    assert.is_false(env.created[5].Destroyed)
  end)

  it('test_empty_slot_discard_and_external_depletion_cleanup', function()
    select(1)
    local mount, model = env.created[1], env.created[2]
    select(2)
    assert.is_true(mount.Destroyed)
    assert.is_true(model.Destroyed)
    select(1)
    env.events.ItemBarAction.OnServerEvent:Fire(env.player, { action = 'DiscardSlot', value = 1 })
    assert.is_true(env.created[3].Destroyed)
    assert.is_true(env.created[4].Destroyed)
    assert.is_nil(env.player.lastState.selectedSlot)
  end)

  it('test_external_depletion_and_respawn_cleanup', function()
    select(1)
    local firstMount = env.created[1]
    local oldCharacter = env.player.Character
    env.player.CharacterRemoving:Fire(oldCharacter)
    assert.is_true(firstMount.Destroyed)
    env.player.Character = { Name = 'Respawn' }
    env.player.CharacterAdded:Fire(env.player.Character)
    assert.same(4, #env.created)
    assert.are.equal(env.player.Character, env.created[3].Parent)
    Mgr:get_data_inst(env.player):update_data(function(data)
      data.containers[GameCfg.Items.ContainerId.ItemBar][1].count = 0
    end, true)
    env.sync()
    assert.is_true(env.created[3].Destroyed)
    assert.is_true(env.created[4].Destroyed)
    assert.is_nil(env.player.lastState.selectedSlot)
  end)

  it('test_players_hold_independent_rods', function()
    local other = { UserId = 34002, Character = { Name = 'Other' },
      CharacterAdded = signal(), CharacterRemoving = signal() }
    function other:SetAttribute() end
    env.join(other)
    select(1)
    env.events.ItemBarAction.OnServerEvent:Fire(other, { action = 'SelectSlot', value = 1 })
    assert.same(4, #env.created)
    assert.are.equal(env.player.Character, env.created[1].Parent)
    assert.are.equal(other.Character, env.created[3].Parent)
    select(1)
    assert.is_true(env.created[1].Destroyed)
    assert.is_false(env.created[3].Destroyed)
    env.leave(other)
    assert.is_true(env.created[3].Destroyed)
  end)

  it('test_selected_before_character_spawns_on_character_added', function()
    env.player.Character = nil
    env.runtime:get_player_tree(env.player.UserId):refresh_character()
    select(1)
    assert.same(0, #env.created)
    assert.same(1, env.player.lastState.selectedSlot)
    env.player.Character = { Name = 'Late' }
    env.player.CharacterAdded:Fire(env.player.Character)
    assert.same(2, #env.created)
    assert.are.equal(env.player.Character, env.created[1].Parent)
  end)

  it('test_selection_spawns_server_mount_and_idempotent_refresh', function()
    select(1)
    assert.same(2, #env.created)
    local mount, model = env.created[1], env.created[2]
    assert.same('SkeletalSocketMount', mount.Kind)
    assert.are.equal(env.player.Character, mount.Parent)
    assert.same('l_weapon', mount.SocketName)
    assert.same('WorldUnit', model.Kind)
    assert.are.equal(mount, model.Parent)
    assert.same('official://mesh/50450', model.RenderMeshId)
    assert.same({ x = 0.44, y = 0.55, z = 0.44 }, model.Scale)
    assert.is_false(model.PhysicsActive)
    assert.is_false(model.CanCollide)
    Mgr:send_item_bar(env.player)
    env.sync()
    assert.same(2, #env.created)
    select(1)
    assert.is_true(mount.Destroyed)
    assert.is_true(model.Destroyed)
  end)

  it('test_continuous_switch_rod_weapon_fish_and_special_items_without_stale_held', function()
    local FishCustomAssets = require('common.cfg.fish_custom_assets')
    local data = Mgr:get_data_inst(env.player)
    local tree = env.runtime:get_player_tree(env.player.UserId)
    assert.is_not_nil(data)
    assert.is_not_nil(tree)

    -- 扩展道具栏并放入：1=新手鱼竿, 2=自定义鱼(tilapia), 3=占位极品鱼(eelHead), 4=风神之翼(item169), 5=哥斯拉(item170)
    assert.is_true(data:apply_gm_patch({
      upgrade_level = 3,
      slots = {
        { container = 'itemBar', index = 1, itemId = GameCfg.Items.Id.StarterRod, count = 1 },
        { container = 'itemBar', index = 2, itemId = 'tilapia', count = 1 },
        { container = 'itemBar', index = 3, itemId = 'eelHead', count = 1 },
        { container = 'itemBar', index = 4, itemId = 'item169', count = 1 },
        { container = 'itemBar', index = 5, itemId = 'item170', count = 1 },
      },
    }))
    assert.is_true(data:grant_weapon('item134', 1))
    assert.is_true(data:grant_weapon('item137', 1))
    env.sync()

    local function operate_weapon(weapon_id, seq)
      env.events.ItemBarAction.OnServerEvent:Fire(env.player, {
        action = 'Operate', op = 'attack', weapon = weapon_id, seq = seq,
      })
    end

    local function held_units()
      local out = {}
      for _, unit in ipairs(env.created) do
        if type(unit.Name) == 'string' and unit.Name:find('^HeldRod') then
          out[#out + 1] = unit
        end
      end
      return out
    end

    -- 1. 鱼竿（槽 1）
    select(1)
    local units = held_units()
    assert.same(2, #units)
    local rod_mount1, rod_model1 = units[1], units[2]
    assert.same('l_weapon', rod_mount1.SocketName)
    assert.same('official://mesh/50450', rod_model1.RenderMeshId)
    assert.are.equal(rod_model1, tree.held_visual_model)
    assert.are.equal(rod_model1, tree.held_rod_model)

    -- 2. 鱼竿 -> 近战武器（item134）
    operate_weapon('item134', 1)
    assert.is_true(rod_model1.Destroyed)
    assert.is_true(rod_mount1.Destroyed)
    units = held_units()
    assert.same(4, #units)
    local w1_mount, w1_model = units[3], units[4]
    assert.same('r_weapon', w1_mount.SocketName)
    assert.same('official://mesh/400803', w1_model.RenderMeshId)
    assert.are.equal(w1_model, tree.held_visual_model)
    assert.is_nil(tree.held_rod_model)

    -- 3. 武器 -> 直接点击槽 1 切回鱼竿（不被残留 held.kind == 'weapon' 屏蔽）
    select(1)
    assert.is_true(w1_model.Destroyed)
    assert.is_true(w1_mount.Destroyed)
    units = held_units()
    assert.same(6, #units)
    local rod_mount2, rod_model2 = units[5], units[6]
    assert.same('l_weapon', rod_mount2.SocketName)
    assert.same('official://mesh/50450', rod_model2.RenderMeshId)
    assert.are.equal(rod_model2, tree.held_visual_model)
    assert.are.equal(rod_model2, tree.held_rod_model)
    assert.same({ kind = 'slot', id = GameCfg.Items.Id.StarterRod, slot = 1 }, data.extra.inventory.selection.held)

    -- 4. 鱼竿 -> 自定义鱼获（槽 2 tilapia）：custom:// 网格且不写 ModelColor1
    select(2)
    assert.is_true(rod_model2.Destroyed)
    assert.is_true(rod_mount2.Destroyed)
    units = held_units()
    assert.same(8, #units)
    local fish_mount, fish_model = units[7], units[8]
    assert.same('r_weapon', fish_mount.SocketName)
    assert.same(FishCustomAssets.get_species_asset('tilapia').Mesh, fish_model.RenderMeshId)
    assert.is_nil(fish_model.ModelColor1)
    assert.are.equal(fish_model, tree.held_visual_model)
    assert.is_nil(tree.held_rod_model)

    -- 5. 右侧按钮 hold_slot(3) 持占位极品鱼（eelHead），再选槽 1 鱼竿不被残留 held.kind == 'slot' 屏蔽
    assert.is_true(data:hold_slot(3))
    env.sync()
    assert.is_true(fish_model.Destroyed)
    assert.is_true(fish_mount.Destroyed)
    units = held_units()
    assert.same(10, #units)
    local rare_mount, rare_model = units[9], units[10]
    assert.same('r_weapon', rare_mount.SocketName)
    assert.same('official://mesh/7000557', rare_model.RenderMeshId)
    assert.is_table(rare_model.ModelColor1)

    select(1)
    assert.is_true(rare_model.Destroyed)
    assert.is_true(rare_mount.Destroyed)
    units = held_units()
    assert.same(12, #units)
    assert.are.equal(units[12], tree.held_rod_model)

    -- 6. 切到特殊道具（槽 4 风神之翼、槽 5 哥斯拉）：销毁旧鱼竿，仅由 SpecialItemPhase 独占渲染，HeldItemProjection 不重复建点
    select(4)
    assert.is_true(units[12].Destroyed)
    assert.is_true(units[11].Destroyed)
    assert.same(12, #held_units())
    assert.is_nil(tree.held_visual_model)
    assert.is_nil(tree.held_rod_model)

    select(5)
    assert.same(12, #held_units())
    assert.is_nil(tree.held_visual_model)
    assert.is_nil(tree.held_rod_model)

    -- 7. 取消选中槽 5 后先自动回退渲染保留在武器栏的近战武器（item134），再切换远程武器（item137）
    select(5)
    units = held_units()
    assert.same(14, #units)
    assert.same('r_weapon', units[13].SocketName)
    assert.same('official://mesh/400803', units[14].RenderMeshId)
    assert.is_true(data:select_weapon('item137'))
    env.sync()
    assert.is_true(units[14].Destroyed)
    assert.is_true(units[13].Destroyed)
    units = held_units()
    assert.same(16, #units)
    assert.same('r_weapon', units[15].SocketName)
    assert.same('official://mesh/40595', units[16].RenderMeshId)
    assert.are.equal(units[16], tree.held_visual_model)
    assert.is_nil(tree.held_rod_model)

    -- 8. 取消选中武器：彻底销毁零残留
    assert.is_true(data:select_weapon(nil))
    env.sync()
    assert.is_true(units[16].Destroyed)
    assert.is_true(units[15].Destroyed)
    assert.is_nil(tree.held_visual_model)
    assert.is_nil(tree.held_rod_model)
  end)
end)
