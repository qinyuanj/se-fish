-- 存档 v2 直读校验、#7/#8/#9 与 Pickup 冷却回归测试
local DeepCopy = require("common.rules.deep_copy")
local GameCfg = require("common.rules.game_cfg")
local GroundLoot = require("server.gameplay.shared.ground_loot")
local EconomyWorld = require("tests.support.economy_world")
local Eui = require("tests.support.eui_double")
local ModuleCache = require("tests.support.module_cache")

local function eq(a, b, m) assert.equals(a, b, m) end
local function ok(v, m) assert.is_true(v, m) end
local function no(v, m) assert.is_false(v, m) end
local function nil_(v, m) assert.is_nil(v, m) end
local function nn(v, m) assert.is_not_nil(v, m) end

local function make_player(id)
 local attrs, sigs = {}, {}
 local ctrl = {
  Health = GameCfg.Vitals.MaxHealth, MaxHealth = GameCfg.Vitals.MaxHealth, WalkSpeed = 16,
  HealthChanged = Eui.Signal(), Died = Eui.Signal(), OnReborn = Eui.Signal(),
 }
 function ctrl:TakeDamage(a) self.Health = math.max(0, self.Health - a); self.HealthChanged:Fire(self.Health); if self.Health <= 0 then self.Died:Fire() end end
 local p = { UserId = id, Name = "p" .. tostring(id), CharacterAdded = Eui.Signal(), CharacterRemoving = Eui.Signal(), Character = { Position = { x = 3, y = 0, z = 5 }, Size = { y = 2 }, Controller = ctrl } }
 function p:SetAttribute(k, v) attrs[k] = v; if sigs[k] then sigs[k]:Fire(v) end end
 function p:GetAttribute(k) return attrs[k] end
 function p:GetAttributeChangedSignal(k) sigs[k] = sigs[k] or Eui.Signal(); return sigs[k] end
 return p
end

describe("存档 v2 直读校验与高危 #7/#8/中低危 #9 守卫", function()
 local cleanups = {}
 local function defer(fn) cleanups[#cleanups + 1] = fn end
 after_each(function() for i = #cleanups, 1, -1 do cleanups[i]() end; cleanups = {} end)

 local function new_save_harness()
  local og, ore, ov3, od, oqa = rawget(_G, "game"), rawget(_G, "REUtil"), rawget(_G, "Vector3"), GameCfg.Debug, GameCfg.Save.QaSlot
  local orm, opm = package.loaded["common.host.re_util"], package.loaded["server.rules.player_data"]
  defer(function()
   _G.game, _G.REUtil, _G.Vector3, GameCfg.Debug, GameCfg.Save.QaSlot = og, ore, ov3, od, oqa
   package.loaded["common.host.re_util"], package.loaded["server.rules.player_data"] = orm, opm
  end)
  GameCfg.Debug, GameCfg.Save.QaSlot = { Enabled = false }, ""
  _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
  local env = { values = {}, stores = {}, queue = {}, channels = {}, events = {}, now = 1000, players_list = {} }
  local function bucket(name)
   env.stores[name] = env.stores[name] or {}
   return env.stores[name]
  end
  local function make_store(name)
   local vals = name == nil and env.values or bucket(name)
   return {
    GetAsync = function(_, k) return DeepCopy.copy(vals[k]) end,
    SetAsync = function(_, k, v) vals[k] = DeepCopy.copy(v) end,
    UpdateAsync = function(_, k, fn) local nxt = fn(DeepCopy.copy(vals[k])); if nxt ~= nil then vals[k] = DeepCopy.copy(nxt) end; return DeepCopy.copy(nxt) end,
   }
  end
  local default_store = make_store(nil)
  local re = {
   get_re = function(_, n)
    if not env.channels[n] then
     env.channels[n] = {
      OnServerEvent = Eui.Signal(),
      FireClient = function(_, p, v) env.events[#env.events + 1] = { name = n, player = p, value = DeepCopy.copy(v) } end,
      FireAllClients = function(_, v) env.events[#env.events + 1] = { name = n, value = DeepCopy.copy(v) } end,
     }
    end
    return env.channels[n]
   end,
   check_recd = function() return false end,
  }
  env.remote = re
  _G.game = {
   GetService = function(_, n)
    if n == "Task" then return { Spawn = function(_, fn) env.queue[#env.queue + 1] = fn end, Wait = function() end }
    elseif n == "DataStoreService" then
     return { GetDataStore = function(_, store_name)
      if env.use_named_stores then return make_store(store_name) end
      return default_store
     end }
    elseif n == "World" then return { GetServerTime = function() return env.now end }
    elseif n == "Players" then return { GetPlayers = function() return env.players_list end } end
   end,
   BindToClose = function() end,
  }
  package.loaded["server.rules.player_data"] = nil
  env.PlayerData = require("server.rules.player_data")
  env.save, env.player_data = assert(ModuleCache.loadfile("server/host/save_host.lua"))(), assert(ModuleCache.loadfile("server/host/player_data_host.lua"))()
  env.player_data.remote = re
  env.save.player_data, env.player_data.Save = env.player_data, env.save
  function env:drain() for _ = 1, 500 do if #self.queue == 0 then return end; table.remove(self.queue, 1)() end; error("Task 队列未收敛") end
  return env
 end

 it("v=2 直读校验与往返；拒绝 v=1 旧档（不再保留历史迁移链）", function()
  local M = require("server.rules.player_data_migration")
  local env, uid = new_save_harness(), 9101
  local v1 = {
   v = 1, coin = 456, up = 1, zone = "fishPond", bait = { worm = 7 },
   bar = { { i = 1, id = "bass", k = 1.5 }, { i = 2, id = "tilapia", n = 1, m = 1.4 } },
   bp = { { i = 1, id = "item167" } },
  }
  local rejected, rej_err = env.PlayerData:migrate(DeepCopy.copy(v1))
  nil_(rejected); eq("未知版本或不可序列化数据", rej_err)

  local v2 = {
   v = 2, coin = 456, up = 1, zone = "fishPond", bait = { worm = 7 },
   bar = { { i = 1, id = "bass", n = 1, k = 1.5 }, { i = 2, id = "tilapia", n = 1, m = 1.4 } },
   bp = { { i = 1, id = "item167", n = 1 } },
   extra = M.defaults("fishPond"),
   meta = { epoch = 0, revision = 0, sequence = 0, floor = 0, operations = {} },
  }
  local mig, err = env.PlayerData:migrate(DeepCopy.copy(v2))
  nil_(err); eq(2, mig.v)
  eq("bass", mig.bar[1].id); eq(1, mig.bar[1].n); eq(1.5, mig.bar[1].k)
  eq("tilapia", mig.bar[2].id); eq(1, mig.bar[2].n); eq(1.4, mig.bar[2].m)
  eq("item167", mig.bp[1].id); eq(1, mig.bp[1].n)
  eq(7, mig.bait.worm)
  for _, k in ipairs({ "growth", "survival", "compendium", "lottery", "squad" }) do assert.is_table(mig.extra[k]) end
  assert.is_table(mig.extra.inventory.selection.held)
  assert.same({ epoch = 0, revision = 0, sequence = 0, floor = 0, operations = {} }, mig.meta)

  local key, ids = env.save:key(uid), GameCfg.Items.ContainerId
  env.values[key] = DeepCopy.copy(v2)
  local p1 = make_player(uid); local d1 = env.PlayerData.new(p1)
  env.save:load_into(p1, d1); env:drain()
  eq("ready", d1.load_state); eq(456, d1.data.coin); eq(7, d1.data.Bait.worm)
  local bar1, bp1 = d1.data.containers[ids.ItemBar], d1.data.containers[ids.Backpack]
  eq("bass", bar1[1].itemId); eq(1, bar1[1].count); eq(1.5, bar1[1].cooked)
  eq("tilapia", bar1[2].itemId); eq(1.4, bar1[2].mult); eq("item167", bp1[1].itemId); eq(1, bp1[1].count)

  ok(env.save:save(uid, d1:serialize(), "round-trip")); env:drain()
  local saved = env.values[key]
  eq(2, saved.v); eq(7, saved.bait.worm); eq("bass", saved.bar[1].id); eq(1.5, saved.bar[1].k); eq(1.4, saved.bar[2].m)

  env.save:release_session(uid, p1); env:drain()
  local p2 = make_player(uid); local d2 = env.PlayerData.new(p2)
  env.save:load_into(p2, d2); env:drain()
  eq("ready", d2.load_state); eq(7, d2.data.Bait.worm)
  local bar2 = d2.data.containers[ids.ItemBar]
  eq("bass", bar2[1].itemId); eq(1.5, bar2[1].cooked); eq(1.4, bar2[2].mult)
  eq("item167", d2.data.containers[ids.Backpack][1].itemId)
 end)

 it("回归：破坏性 Schema 切换后不得复用 sefish_save_v1 命名空间，历史旧档不得阻塞新档同步", function()
  local M = require("server.rules.player_data_migration")
  local env, uid = new_save_harness(), 9102
  env.use_named_stores = true

  -- 模拟旧命名空间 sefish_save_v1 中残留的旧 Schema v2 存档（缺少新 Schema 必填扩展字段）
  local legacy_v2 = {
   v = 2, coin = 88, up = 0, zone = "fishPond", bait = {}, bar = {}, bp = {},
   extra = M.defaults("fishPond"),
   meta = { epoch = 1, revision = 3, sequence = 0, floor = 0, operations = {} },
  }
  legacy_v2.extra.squad = nil
  legacy_v2.extra.compendium = nil
  local key = env.save:key(uid)
  env.stores["sefish_save_v1"] = { [key] = DeepCopy.copy(legacy_v2) }

  local pushed = {}
  env.player_data.push_item_bar = function(player)
   pushed[#pushed + 1] = player
   return true
  end

  local p1 = make_player(uid)
  env.player_data:on_player_added(p1)
  env:drain()

  local d1 = env.player_data:get_data_inst(p1)
  nn(d1, "新命名空间应隔离 sefish_save_v1 历史旧档并正常进入 ready")
  eq("ready", d1.load_state, "新命名空间应隔离 sefish_save_v1 历史旧档并正常进入 ready")
  eq("ready", p1:GetAttribute("SaveState"))
  eq(p1, pushed[1], "读档就绪后应向客户端推送 ItemBarState 首包以解除同步横幅")
  assert.same(legacy_v2, env.stores["sefish_save_v1"][key], "旧命名空间历史数据应保持原样不覆盖")

  -- 二次重进应从当前命名空间读回刚写入的新 Schema 存档
  env.player_data:on_player_removing(p1); env:drain()
  local p2 = make_player(uid)
  env.player_data:on_player_added(p2)
  env:drain()
  local d2 = env.player_data:get_data_inst(p2)
  nn(d2, "新命名空间写入的新档二次读档应成功")
  eq("ready", d2.load_state, "新命名空间写入的新档二次读档应成功")
  eq(p2, pushed[2], "二次读档就绪后也应推送首包")
  env.player_data:stop()
 end)

 it("高危 #7：盲盒鱼类 mult=1 开图鉴不写重量；消耗品不打 m=1 且合并堆叠", function()
  local old_entries, world = GameCfg.Blindbox.Entries, EconomyWorld.new()
  defer(function() GameCfg.Blindbox.Entries = old_entries; world:tear_down() end)
  local tw = 0; for _, e in ipairs(old_entries) do tw = tw + e.weight end
  world.rolls = { tw }; world:clear_events(); ok(world:blindbox_draw(1, 1, "success"))
  local fr = world:last_result("BlindboxResult")
  ok(fr.ok); eq("item7", fr.draws[1].itemKey); no(fr.draws[1].landed)
  ok(world.data.extra.compendium.unlocked.item7); nil_(world.data.extra.compendium.weights.item7)
  local ff; for _, s in pairs(world.data.data.containers[GameCfg.Items.ContainerId.ItemBar]) do if s.itemId == "item7" then ff = s end end
  nn(ff); eq(1, ff.mult)

  ok(world.data:add_item("item167", nil, nil, 1)); world:persist_ready()
  GameCfg.Blindbox.Entries = { { number = 1, itemName = "加速药水", itemKey = "item167", jackpot = false, weight = 100, basePrice = 1, multiplier = 1 } }
  world.rolls = { 1 }; ok(world:blindbox_draw(1, 2, "success"))
  local pr = world:last_result("BlindboxResult")
  ok(pr.ok); eq("item167", pr.draws[1].itemKey); no(pr.draws[1].landed)
  local ps = {}
  for _, cid in ipairs({ GameCfg.Items.ContainerId.ItemBar, GameCfg.Items.ContainerId.Backpack }) do
   for _, e in pairs(world.data.data.containers[cid]) do if e.itemId == "item167" then ps[#ps + 1] = e end end
  end
  eq(1, #ps); eq(2, ps[1].count); nil_(ps[1].mult)
  local ser, sp = world.data:serialize(), nil
  for _, list in ipairs({ ser.bar, ser.bp }) do for _, s in ipairs(list) do if s.id == "item167" then sp = s end end end
  nn(sp); eq(2, sp.n); nil_(sp.m)
 end)

 it("高危 #8：MoveToItemBar full 不交换、can_act/save_paused/transition 必回执、sanitize_held", function()
  local world, ids = EconomyWorld.new(), GameCfg.Items.ContainerId
  defer(function() world:tear_down() end)
  local c, sel = world.data.data.containers, world.data.extra.inventory.selection
  local function req(p) world:clear_events(); world:request("ItemBarAction", p); return world:last_result("ItemBarResult") end

  ok(world.data:add_item("starterRod", nil, nil, 1)); ok(world.data:add_item("bass", 1.2, nil, 1))
  ok(world.data:add_item("carp", 1.1, nil, 1)); ok(world.data:add_item("item167", nil, nil, 4))
  ok(world.data:grant_weapon("item135", 1)); world:persist_ready()
  ok(world.data:select_slot(1)); world:persist_ready()

  local mr = req({ action = "MoveToItemBar", value = 1, swap_if_full = false })
  nn(mr); no(mr.ok); eq("MoveToItemBar", mr.action); eq("full", mr.reason)
  eq("starterRod", c[ids.ItemBar][1].itemId); eq("bass", c[ids.ItemBar][2].itemId); eq("carp", c[ids.Backpack][1].itemId)
  eq(1, world.data.data.selected_slot); eq("slot", sel.held.kind)

  ok(world.data:select_slot(2)); eq("bass", sel.held.id)
  c[ids.ItemBar][2].mult = 1.6; world.data:sanitize_held(); nil_(sel.held.kind)
  ok(world.data:select_slot(2)); eq("slot", sel.held.kind)
  c[ids.ItemBar][2].cooked = 1.5; world.data:sanitize_held(); nil_(sel.held.kind)

  local dr = req({ action = "Drop", container = "backpack", index = 1, count = 1 })
  ok(dr.ok); local drop_id = assert(dr.drop_id)
  local tree = assert(world.runtime:get_player_tree(world.player.UserId))
  local guarded = {
   { action = "MoveToItemBar", value = 2, swap_if_full = true },
   { action = "MoveSlot", from = "backpack", index = 2, target = "itemBar", slot = 2 },
   { action = "EquipWeapon", weapon = "item135" }, { action = "SortBackpack" },
   { action = "SplitStack", container = "backpack", slot = 2, count = 1 },
   { action = "Drop", container = "item_bar", index = 2, count = 1 }, { action = "UndoDiscard", drop_id = drop_id },
  }
  local function assert_guarded(lbl, check)
   for _, p in ipairs(guarded) do
    local r = req(p); nn(r, lbl .. ":" .. p.action); no(r.ok, lbl .. ":" .. p.action); check(r, p)
   end
  end

  for _, m in ipairs({ "downed", "dead", "paralyzed" }) do
   tree.states.life_phase:set(m == "paralyzed" and "alive" or m); tree.states.is_paralyzed:set(m == "paralyzed")
   assert_guarded(m, function(r, p) eq("cannot-act", r.reason, m .. ":" .. p.action) end)
   tree.states.is_paralyzed:set(false); tree.states.life_phase:set("alive")
  end

  local coin0, rev0 = world:saved(world.player.UserId).coin, world.save.sessions[world.player.UserId].revision
  ok(world.save:set_autosave_paused(world.player.UserId, true))
  assert_guarded("save_paused", function(r) eq("save-busy", r.reason) end)
  eq(coin0, world:saved(world.player.UserId).coin); eq(rev0, world.save.sessions[world.player.UserId].revision)
  ok(world.save:set_autosave_paused(world.player.UserId, false))

  local sess = world.save.sessions[world.player.UserId]; sess.transition = true
  assert_guarded("transition", function(r) ok(r.reason == "save-busy" or r.reason == "pending", tostring(r.reason)) end)
  sess.transition = false
 end)

 it("中低危 #9：try_drop/DropRollback 回滚；take_slot/take_container_slot 保留 saved.k=1.5 与熟食售价", function()
  local world, ids = EconomyWorld.new(), GameCfg.Items.ContainerId
  defer(function() world:tear_down() end)
  local ground, tree = world.runtime:get_world(), world.runtime:get_player_tree(world.player.UserId)
  local zone = ground:get_zone("fishPond"); local orig_dock = zone.ground_loot
  local function bar() return world.data.data.containers[ids.ItemBar] end
  ok(world.data:add_item("starterRod", nil, nil, 1))
  local cooked = { itemId = "bass", count = 1, mult = 1.2, containerId = ids.ItemBar, saved = { k = 1.5 } }
  local function assert_k(e) nn(e); eq("bass", e.itemId); eq(1.5, e.cooked); eq(1.5, e.saved.k) end
  bar()[2] = DeepCopy.copy(cooked); world.data:select_slot(2); tree:apply_save_snapshot(world.data, { force_push = true })
  assert_k(GroundLoot.take_slot(GameCfg.Items, tree, ids.ItemBar, 2, 1))

  bar()[2] = DeepCopy.copy(cooked); world.data:select_slot(2); tree:apply_save_snapshot(world.data, { force_push = true }); world:persist_ready()
  local draft = world.save.player_data_cls.new({ UserId = 9999, SetAttribute = function() end })
  draft:init(); draft.data.containers[ids.ItemBar][2] = DeepCopy.copy(cooked)
  assert_k(draft:take_container_slot(ids.ItemBar, 2, 1, false))

  zone.ground_loot = nil
  local ok_d, err_d = ground:try_drop(world.player, ids.ItemBar, 2)
  no(ok_d); eq("place-failed", err_d); eq("bass", tree.states.item_bar:now()[2].itemId)
  eq(2, tree.states.selected_slot:now()); eq("slot", tree.states.held:now().kind); eq(2, tree.states.held:now().slot)

  world:clear_events(); world:request("ItemBarAction", { action = "Drop", container = "item_bar", index = 2, count = 1 })
  local rb = world:last_result("ItemBarResult")
  nn(rb); no(rb.ok); eq("Drop", rb.action); eq("drop-rejected", rb.reason); assert_k(bar()[2])

  zone.ground_loot = orig_dock
  world:clear_events(); world:request("ItemBarAction", { action = "Drop", container = "item_bar", index = 2, count = 1 })
  local d1 = world:last_result("ItemBarResult"); ok(d1.ok)
  local gr; for _, r in ipairs(world:ground_items()) do if r.id == d1.drop_id then gr = r end end
  nn(gr); eq(1.5, gr.cooked)

  world:clear_events(); world:request("ItemBarAction", { action = "UndoDiscard", drop_id = d1.drop_id })
  ok(world:last_result("ItemBarResult").ok); assert_k(bar()[2])

  world:clear_events(); world:request("ItemBarAction", { action = "Drop", container = "item_bar", index = 2, count = 1 })
  local d2 = world:last_result("ItemBarResult"); ok(d2.ok)
  world:request("ItemBarAction", { action = "Pickup", value = d2.drop_id })
  ok(world:last_result("LootResult").ok); assert_k(bar()[2])

  local fp = assert(require("common.rules.zone_markers").anchor_position_of(world.zone_snapshot, "Z1_Fisherman"))
  world.player.Character.Position = { x = fp.x, y = fp.y, z = fp.z }
  ok(world.data:select_slot(2)); world:persist_ready()
  local cp = GameCfg.Items.sale_price("bass", 1.2, 1.5); ok(cp > GameCfg.Items.sale_price("bass", 1.2, nil))
  world:clear_events(); ok(world.runtime:dispatch_interact(world.player, { target = "fisherman", action = "Feed", seq = 1 })); world:drain()
  local fr = world:last_result("InteractResult"); nn(fr); ok(fr.ok); eq(cp, fr.coins)
 end)

 it("回归（Challenger）：world_save==host.Save 且 save_paused 时 Pickup/PickupAll 不得提前消耗冷却", function()
  local world = EconomyWorld.new()
  defer(function() world:tear_down() end)
  local ground, recd, pos = world.runtime:get_world(), {}, world.player.Character.Position
  eq(world.save, ground.ground_loot_env.opts.save)
  world.remote.check_recd = function(_, a, k, cd)
   if not cd or cd <= 0 then return false end
   local uid = a and a.UserId or 0; recd[uid] = recd[uid] or {}
   local last = recd[uid][k]; if last ~= nil and (world.now - last) < cd then return true end
   recd[uid][k] = world.now; return false
  end
  local function retry_check(item_id, req)
   ok(ground:place_ground_item("fishPond", { kind = "item", itemId = item_id, count = 1, x = pos.x, y = pos.y, z = pos.z }))
   local p = req(ground:ground_snapshot().list[1].id)
   ok(world.save:set_autosave_paused(world.player.UserId, true))
   world:clear_events(); world:request("ItemBarAction", p)
   local busy = world:last_result("LootResult")
   nn(busy); no(busy.ok); eq(p.action, busy.action); eq("save-busy", busy.reason); eq(0, world.data:item_count(item_id))
   ok(world.save:set_autosave_paused(world.player.UserId, false))
   world:clear_events(); world:request("ItemBarAction", p)
   local res = world:last_result("LootResult")
   nn(res, p.action .. " 同时间戳重试被误吞"); ok(res.ok, tostring(res.reason)); eq(p.action, res.action); eq(1, world.data:item_count(item_id))
   return res
  end
  retry_check("bass", function(id) return { action = "Pickup", value = id } end)
  world:advance((GameCfg.Items.ActionCooldownSec or 0.2) + 0.1)
  eq(1, retry_check("carp", function() return { action = "PickupAll" } end).pickedCount)
 end)
end)
