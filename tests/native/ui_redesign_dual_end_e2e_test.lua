-- 无头双端总线全链路 E2E 联调测试：连接真实服务端与客户端，覆盖 7 条交互链路及 Gate 2 回归。
local DeepCopy, GameCfg = require("common.rules.deep_copy"), require("common.rules.game_cfg")
local Spoke, SpokeClock, ZoneMarkers = require("common.packages.spoke.api"), require("common.rules.spoke_clock"), require("common.rules.zone_markers")
local ServerRuntime, FishCarrier = require("server.runtime.server_runtime"), require("server.host.fish_carrier")
local ClientStore, ClientHostAdapter = require("client.store.client_store"), require("client.host.host_adapter")
local RootView, Eui = require("client.views.root"), require("tests.support.eui_double")
local MainHudItemBarView = require("client.views.main_hud_item_bar")
local MainHudActionButtonsView = require("client.views.main_hud_action_buttons")
local MainHudEquipPopups = require("client.views.main_hud_equip_popups")
local HudMenuView, GroundLootView = require("client.views.hud_menu"), require("client.views.ground_loot")
local LootFeedView, MessageView = require("client.views.loot_feed"), require("client.views.message")
local UnifiedMenuView, ShopView = require("client.views.unified_menu"), require("client.views.shop")
local BlindboxView, FishermanView = require("client.views.blindbox"), require("client.views.fisherman")
local ReelOverlayView, StoryView = require("client.views.reel_overlay"), require("client.views.story")
local ModuleCache = require("tests.support.module_cache")

local function eq(a, b, m) assert.equals(a, b, m) end
local function ok(v, m) assert.is_true(v, m) end
local function no(v, m) assert.is_false(v, m) end
local function nil_(v, m) assert.is_nil(v, m) end
local function nn(v, m) assert.is_not_nil(v, m) end

local function make_create_node(nodes_map)
 return function(kind, props)
  props = props or {}
  local spec = { Kind = kind, TouchEnabled = props.TouchEnabled ~= nil and props.TouchEnabled or (kind == "EUIButton") }
  for k, v in pairs(props) do if spec[k] == nil then spec[k] = v end end
  local node = Eui.node(spec)
  node.OnTouchMoved, node.OnTouchCanceled = node.OnTouchMoved or Eui.Signal(), node.OnTouchCanceled or Eui.Signal()
  for k, v in pairs(props) do
   if k ~= "Parent" and k ~= "Name" and k ~= "Visible" and k ~= "Position" and k ~= "Size"
    and k ~= "Opacity" and k ~= "LocalZOrder" and k ~= "TouchEnabled" and k ~= "SwallowTouchEnabled" then node[k] = v end
  end
  if node.Name then nodes_map[node.Name] = node end
  return node
 end
end

local function make_player(id, pos, fwd)
 local attrs, sigs, cattrs, ch = {}, {}, {}, nil
 local ctrl = {
  Health = GameCfg.Vitals.MaxHealth, MaxHealth = GameCfg.Vitals.MaxHealth, WalkSpeed = 16, JumpPower = 23,
  HealthChanged = Eui.Signal(), Died = Eui.Signal(), OnReborn = Eui.Signal(), SetStateEnabled = function() end,
  Lift = function(_, u) if u and u.OnLiftedBegin then if ch then u.Position = ch.Position end; u.OnLiftedBegin:Fire(ch) end end,
 }
 function ctrl:TakeDamage(a) self.Health = math.max(0, self.Health - a); self.HealthChanged:Fire(self.Health); if self.Health <= 0 then self.Died:Fire() end end
 ch = {
  Position = pos or { x = -11.75, y = 2, z = -20 }, Size = { y = 2 }, Controller = ctrl,
  Rotation = { GetForward = function() return fwd or { x = 0, y = 0, z = 1 } end },
  Animator = { LoadAnimation = function(_, a) return { anim = a, Looped = false, Play = function() end, Stop = function() end } end },
  SetAttribute = function(_, k, v) cattrs[k] = v end, GetAttribute = function(_, k) return cattrs[k] end,
  SetScale = function() end, AddNoCollisionPairWithUnit = function() end,
 }
 local p = { UserId = id, Name = "p" .. tostring(id), Character = ch, CharacterAdded = Eui.Signal(), CharacterRemoving = Eui.Signal() }
 function p:SetAttribute(k, v) attrs[k] = v; if sigs[k] then sigs[k]:Fire(v) end end
 function p:GetAttribute(k) return attrs[k] end
 function p:GetAttributeChangedSignal(k) sigs[k] = sigs[k] or Eui.Signal(); return sigs[k] end
 return p
end

local function make_unit(kind, props, seq_ref)
 props = props or {}; seq_ref.n = seq_ref.n + 1
 local uid = "unit_" .. tostring(seq_ref.n)
 local ctrl = props.EnableController and { Health = 100, MaxHealth = 100, HealthChanged = Eui.Signal(), Died = Eui.Signal(), OnReborn = Eui.Signal() } or nil
 return {
  Kind = kind, UnitId = uid, Name = props.Name or uid, Position = props.Position or { x = 0, y = 0, z = 0 },
  Scale = props.Scale or { x = 1, y = 1, z = 1 }, Rotation = props.Rotation, Controller = ctrl, Destroyed = false,
  OnLiftedBegin = Eui.Signal(), OnLiftedEnd = Eui.Signal(),
  StartposAttach = function() end, AddNoCollisionPairWithUnit = function() end, Destroy = function(s) s.Destroyed = true end,
 }
end

describe("UI 交互重设计无头双端全链路 E2E 联调", function()
 local cleanups = {}
 local function defer(fn) cleanups[#cleanups + 1] = fn end
 after_each(function() for i = #cleanups, 1, -1 do cleanups[i]() end; cleanups = {} end)

 local function new_dual_end(opts)
  opts = opts or {}
  local og, ore, ov2, ov3, ov4, ocol, oq = rawget(_G, "game"), rawget(_G, "REUtil"), rawget(_G, "Vector2"), rawget(_G, "Vector3"), rawget(_G, "Vector4"), rawget(_G, "Color"), rawget(_G, "Quaternion")
  local od, oqa, oph, oaph = GameCfg.Debug, GameCfg.Save.QaSlot, GameCfg.Platform.Placeholder.Enabled, GameCfg.Platform.Placeholder.AllowInPublish
  local orm, opm = package.loaded["common.host.re_util"], package.loaded["server.rules.player_data"]
  local oc, os, ol = FishCarrier.carriers, FishCarrier.subscribers, FishCarrier.damage_listener

  local v3_mt
  v3_mt = {
   __add = function(a, b) return setmetatable({ x = a.x + b.x, y = a.y + b.y, z = a.z + b.z }, v3_mt) end,
   __sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, v3_mt) end,
   __mul = function(a, b)
    if type(a) == "number" then return setmetatable({ x = a * b.x, y = a * b.y, z = a * b.z }, v3_mt) end
    if type(b) == "number" then return setmetatable({ x = a.x * b, y = a.y * b, z = a.z * b }, v3_mt) end
    return setmetatable({ x = a.x * b.x, y = a.y * b.y, z = a.z * b.z }, v3_mt)
   end,
   __unm = function(a) return setmetatable({ x = -a.x, y = -a.y, z = -a.z }, v3_mt) end,
  }
  _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
  _G.Vector3 = { New = function(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, v3_mt) end }
  _G.Vector4 = { New = function(l, t, r, b) return { x = l, y = t, z = r, w = b } end }
  _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
  _G.Quaternion = { FromEulerAngles = function(x, y, z) return { x = x, y = y, z = z } end }
  GameCfg.Debug = { Enabled = true, InitialGrants = GameCfg.Debug.InitialGrants }
  GameCfg.Save.QaSlot, GameCfg.Platform.Placeholder.Enabled = "", false

  local env = { now = opts.now or 1000, values = {}, queue = {}, channels = {}, c2s = {}, s2c = {}, recd = {}, players_list = {}, scene_nodes = {}, nodes = {}, unit_seq = { n = 0 }, anchors = {} }
  local p0, f0 = opts.position or { x = -11.75, y = 2, z = -20 }, opts.forward or { x = 0, y = 0, z = 1 }
  local player = make_player(opts.user_id or 1001, _G.Vector3.New(p0.x, p0.y, p0.z), _G.Vector3.New(f0.x, f0.y, f0.z))
  env.player, env.players_list[1] = player, player

  local store_ds = {
   GetAsync = function(_, k) return DeepCopy.copy(env.values[k]) end,
   SetAsync = function(_, k, v) env.values[k] = DeepCopy.copy(v) end,
   UpdateAsync = function(_, k, fn) local nxt = fn(DeepCopy.copy(env.values[k])); if nxt ~= nil then env.values[k] = DeepCopy.copy(nxt) end; return DeepCopy.copy(nxt) end,
  }
  local function get_channel(name)
   if not env.channels[name] then
    local ss, sc = Eui.Signal(), Eui.Signal()
    env.channels[name] = {
     OnServerEvent = ss, OnClientEvent = sc,
     FireServer = function(_, pl) local cp = DeepCopy.copy(pl); env.c2s[#env.c2s + 1] = { channel = name, payload = cp }; ss:Fire(env.player, cp) end,
     FireClient = function(_, t, pl) local cp = DeepCopy.copy(pl); env.s2c[#env.s2c + 1] = { channel = name, player = t, payload = cp }; if t == env.player then sc:Fire(cp) end end,
     FireAllClients = function(_, pl) local cp = DeepCopy.copy(pl); env.s2c[#env.s2c + 1] = { channel = name, payload = cp }; sc:Fire(cp) end,
    }
   end
   return env.channels[name]
  end
  local bus_re = {
   get_re = function(_, n) return get_channel(n) end,
   check_recd = function(_, a, k, cd)
    if not cd or cd <= 0 then return false end
    local uid = a and a.UserId or 0; env.recd[uid] = env.recd[uid] or {}
    local last = env.recd[uid][k]; if last ~= nil and (env.now - last) < cd then return true end
    env.recd[uid][k] = env.now; return false
   end,
  }
  package.loaded["common.host.re_util"], _G.REUtil = bus_re, bus_re
  local world_svc = { GetServerTime = function() return env.now end, FindFirstChild = function(_, n) return env.anchors[n] end, CreateUnit = function(_, k, p) return make_unit(k, p, env.unit_seq) end }
  local players_svc = { LocalPlayer = player, GetPlayers = function() return env.players_list end, GetPlayerFromCharacter = function(_, ch) for _, p in ipairs(env.players_list) do if p.Character == ch then return p end end end }
  _G.game = {
   GetService = function(_, n)
    if n == "Task" then return { Spawn = function(_, fn) env.queue[#env.queue + 1] = fn end, Wait = function() end }
    elseif n == "DataStoreService" then return { GetDataStore = function() return store_ds end }
    elseif n == "World" then return world_svc elseif n == "Players" then return players_svc
    elseif n == "RunService" then return { IsServer = function() return true end, Heartbeat = Eui.Signal() }
    elseif n == "PhysicsService" then return { Raycast = function() return nil end } end
   end,
   BindToClose = function() end,
  }
  local snap = require("tests.support.zone_fixtures").snapshot(GameCfg)
  package.loaded["server.rules.player_data"] = nil
  env.save, env.player_data, env.platform = assert(ModuleCache.loadfile("server/host/save_host.lua"))(), assert(ModuleCache.loadfile("server/host/player_data_host.lua"))(), assert(ModuleCache.loadfile("server/host/platform_host.lua"))()
  env.save.player_data, env.player_data.Save = env.player_data, env.save
  env.save.zone_snapshot, env.player_data.zone_snapshot = snap, snap
  env.platform.Save, env.platform.player_data, env.platform.now = env.save, env.player_data, function() return env.now end
  require("server.host.interaction_points").zone_snapshot = snap

  local function bind_re(n, cd, fn, rt)
   get_channel(n).OnServerEvent:Connect(function(a, p) if rt and type(p) ~= "table" then return end; if cd and bus_re:check_recd(a, n, cd) then return end; fn(a, p) end)
  end
  FishCarrier.carriers, FishCarrier.subscribers = {}, {}
  local acd = GameCfg.Items.ActionCooldownSec
  env.runtime = ServerRuntime.new({
   clock = SpokeClock.new(env.now), initial_now = env.now, delivery_epoch = "dual-end-e2e",
   remote = bus_re, save = env.save, platform = env.platform, player_data = env.player_data,
   players_service = players_svc, world_service = world_svc, fish_carrier = FishCarrier, zone_snapshot = snap,
   bait_spots = { Enabled = false }, create_unit = function(k, p) return make_unit(k, p, env.unit_seq) end,
   random = function(...) if env.random_override then return env.random_override(...) end; local a, b = ...; return b and a or (a and 1 or 0.5) end,
   on_item_bar_state = function(t, s) bus_re:get_re("ItemBarState"):FireClient(t, s) end,
   bind_item_bar_action = function(d, r) bind_re("ItemBarAction", nil, d, true); bind_re("RequestItemBar", acd, r) end,
   bind_shop_action = function(d) bind_re("ShopAction", acd, d) end, bind_interact_action = function(d) bind_re("InteractAction", acd, d) end,
   bind_blindbox_action = function(d) bind_re("BlindboxAction", GameCfg.Blindbox.ActionCooldownSec, d); bind_re("BlindboxStateRequest", GameCfg.Blindbox.ActionCooldownSec, function(a) env.runtime:blindbox_state(a) end) end,
   bind_cast_action = function(d) bind_re("CastAction", nil, d, true); bind_re("RequestCastState", acd, function(a) d(a, { action = "Request" }) end) end,
   bind_reel_action = function(d) bind_re("ReelAction", acd, function(a, p) d(a, "click", p) end, true); bind_re("CloseReel", acd, function(a, p) d(a, "close", p) end, true) end,
   bind_loot_request = function(d) bind_re("RequestLoot", acd, d) end,
  })
  ServerRuntime.set_current(env.runtime); env.runtime.fish_host.Vitals = env.runtime.life
  env.runtime.fish_host:start(); env.runtime:start(); env.runtime:mark_started()

  env.client_heartbeat = Eui.Signal()
  env.store, env.writer = ClientStore.new({ clock = SpokeClock.new(env.now), initial_now = env.now })
  env.writer:bind_host({
   get_re = function(n) return bus_re:get_re(n) end, heartbeat = env.client_heartbeat, get_server_time = function() return env.now end,
   get_local_player = function() return env.player end, get_local_character = function() return env.player and env.player.Character or nil end,
   get_local_position = function() return env.player and env.player.Character and env.player.Character.Position or nil end,
   read_player_attr = function(p, k) return p and p:GetAttribute(k) end, read_char_attr = function(c, k) return c and c.GetAttribute and c:GetAttribute(k) or nil end,
   get_player_attr_signal = function(p, k) return p and p:GetAttributeChangedSignal(k) end, get_zones = function() return snap.Zones end,
  })
  local eui_mgr = {
   GetDeviceResolution = function() return { x = 1920, y = 1080 } end,
   CreateSceneNodeAtPosition = function(_, pos) local n = Eui.node({ Name = "SceneNode_" .. tostring(#env.scene_nodes + 1), Position = pos }); env.scene_nodes[#env.scene_nodes + 1] = n; return n end,
   CreateSceneUIByPrefabKeyAtPosition = function(_, pr, pos) local n = Eui.node({ Name = "ScenePrefab_" .. tostring(pr), Position = pos }); env.scene_nodes[#env.scene_nodes + 1] = n; return n end,
  }
  env.services = ClientHostAdapter.new({ remote = bus_re, store_writer = env.writer, game_ui = { get_eui_manager = function() return eui_mgr end }, players = players_svc, zone_snapshot = snap })
  local shop_anchors = {}
  for _, st in ipairs(GameCfg.Shop.Stands) do local pos = ZoneMarkers.anchor_position_of(snap, st.AnchorName); if pos then shop_anchors[#shop_anchors + 1] = { name = st.AnchorName, position = pos, stand = st } end end
  env.root = Eui.node({ Name = "UIRoot", Size = { x = 1920, y = 1080 } })
  env.view = RootView.mount(env.root, env.store, {
   services = env.services, create_node = make_create_node(env.nodes),
   hud = function(scope, ctx)
    local bp_open, open_popup, hud_reel, hud_res = Spoke.State.new("DualEnd.hud_backpack_open", false), Spoke.State.new("DualEnd.hud_open_popup", nil), {}, {}
    local bridge = { backpack_open = bp_open, open_popup = open_popup, drop_resolvers = hud_res, menu_panel_bounds = nil }
    ctx.ui_coord = { reel = hud_reel, hud_bridge = bridge }
    scope:on_cleanup(function() ctx.ui_coord = {}; bp_open:set(false); open_popup:set(nil) end)
    return {
     ShopView.presentation_spec(), GroundLootView.aim_toggle_spec(), MainHudEquipPopups.spec({ open_popup = open_popup, backpack_open = bp_open }),
     MainHudItemBarView.spec({
      backpack_open = bp_open, resolve_drop_target = function(p) return hud_res.backpack and hud_res.backpack(p) or nil end,
      on_drop_resolver = function(fn) hud_res.item_bar = fn end,
      is_in_drop_panel = function(p) local b = bridge.menu_panel_bounds; return type(p) == "table" and type(b) == "table" and p.x >= b.left and p.x <= b.right and p.y >= b.bottom and p.y <= b.top end,
     }),
     LootFeedView.spec(), MessageView.spec(), HudMenuView.spec(),
     MainHudActionButtonsView.spec({ backpack_open = bp_open, on_reel_click = function(sid) if type(hud_reel.click) == "function" then hud_reel.click(sid) end end }),
    }
   end,
   modals = { menu = UnifiedMenuView.modal_spec(), shop = ShopView.modal_spec(), shop_keeper = ShopView.keeper_dialogue_spec(), blindbox = BlindboxView.modal_spec(), confirm = FishermanView.confirm_modal_spec(), story = StoryView.modal_spec() },
   overlays = { aim_pickup = GroundLootView.aim_spec({ send = env.services.send_item_bar }), reel = ReelOverlayView.spec() },
   docks = { ground_loot = GroundLootView.bubble_spec({ send = env.services.send_item_bar }), shop = ShopView.bubble_spec({ anchors = shop_anchors }) },
  })

  function env:drain() for _ = 1, 500 do if #self.queue == 0 then return end; table.remove(self.queue, 1)() end; error("Task 队列未收敛") end
  function env:step(dt) dt = dt or 0; self.now = self.now + dt; self.runtime:step(dt, self.now); self.client_heartbeat:Fire(dt); self:drain() end
  function env:child(n) local f = self.root:FindFirstChild(n, true); if f then return f end; for _, s in ipairs(self.scene_nodes) do f = s:FindFirstChild(n, true); if f then return f end end end
  function env:txt(n) return assert(self:child(n)).Text end
  function env:vis(n) return assert(self:child(n)).Visible end
  function env:btxt(n) return assert(self:child(n)):FindFirstChild("LabelButtonText", false).Text end
  function env:drop_out(n) local s = assert(self:child(n)); self:drag_slot(n, { x = s.Position.x, y = s.Position.y + 220 }) end
  function env:bar() return self.store.item_bar:now() end
  function env:ground() return self.runtime:get_world():ground_snapshot().list end
  function env:place(id, dx) local p = self.player.Character.Position; ok(self.runtime:get_world():place_ground_item("fishPond", { kind = "item", itemId = id, count = 1, x = p.x + (dx or 0), y = p.y, z = p.z })) end
  function env:seed(scope, items)
   local d = self:join_local(); d:clear_inventory(scope)
   for _, it in ipairs(items or {}) do ok(d:add_item(it[1], it[2], it[3], it[4] or 1)) end
   self:sync_player(); return d
  end
  function env:click(n) local node = assert(self:child(n), "找不到: " .. tostring(n)); ok(Eui.click(node), "不可点: " .. tostring(n)); self:drain() end
  function env:drag_slot(name, to)
   local sl = assert(self:child(name)); local p = sl.Position; self:step(0.2)
   sl.OnTouchBegan:Fire({ BeganPosition = { x = p.x, y = p.y } }); sl.OnTouchMoved:Fire({ MovedPosition = to }); sl.OnTouchEnded:Fire({ EndedPosition = to }); self:drain()
  end
  function env:sync_player() self.runtime:get_player_tree(self.player.UserId):apply_save_snapshot(self.data, { force_push = true }); self:step(0) end
  function env:join_local()
   self.runtime:on_player_added(self.player); self:drain(); self.data = assert(self.player_data:get_data_inst(self.player))
   self.services.request_initial_sync(); self:step(0.05)
   if self.store.active_modal:now() == "story" then
    local sk = self:child("BtnDialogueSkip"); if sk then Eui.click(sk); self:drain() end
    if self.store.active_modal:now() == "story" then self.services.close_modal("story"); self:step(0) end
   end
   return self.data
  end
  function env:join_other(uid, pos) local o = make_player(uid, pos or self.player.Character.Position); self.players_list[#self.players_list + 1] = o; self.runtime:on_player_added(o); self:drain(); return o, assert(self.player_data:get_data_inst(o)) end
  function env:sent_on(ch) local out = {}; for _, m in ipairs(self.c2s) do if m.channel == ch then out[#out + 1] = m.payload end end; return out end
  function env:clear_c2s() self.c2s = {} end
  function env:bp_pos(i)
   local pn, ct, lc, sc, gc, sn = assert(self:child("PanelUnifiedMenu")), assert(self:child("UnifiedMenuContent")), assert(self:child("BackpackLeftColumn")), assert(self:child("BackpackGridScroll")), assert(self:child("BackpackGridContent")), assert(self:child("BackpackSlot" .. tostring(i)))
   return {
    x = pn.Position.x - pn.Size.x / 2 + ct.Position.x - ct.Size.x / 2 + lc.Position.x - lc.Size.x / 2 + sn.Position.x,
    y = pn.Position.y - pn.Size.y / 2 + ct.Position.y - ct.Size.y / 2 + lc.Position.y - lc.Size.y / 2 + sc.Position.y - sc.Size.y / 2 + (sn.Position.y - (gc.Size.y - sc.Size.y)),
   }
  end

  defer(function()
   if env.view then env.view:dispose() end; if env.writer then env.writer:unbind_host() end; if env.runtime then env.runtime:shutdown() end
   if ServerRuntime.current() == env.runtime then ServerRuntime.set_current(nil) end; ReelOverlayView.reset_state()
   FishCarrier.carriers, FishCarrier.subscribers, FishCarrier.damage_listener = oc, os, ol
   _G.game, _G.REUtil, _G.Vector2, _G.Vector3, _G.Vector4, _G.Color, _G.Quaternion = og, ore, ov2, ov3, ov4, ocol, oq
   GameCfg.Debug, GameCfg.Save.QaSlot, GameCfg.Platform.Placeholder.Enabled, GameCfg.Platform.Placeholder.AllowInPublish = od, oqa, oph, oaph
   package.loaded["common.host.re_util"], package.loaded["server.rules.player_data"] = orm, opm
  end)
  return env
 end

 it("链路1：吃食物与药水一步直达", function()
  local env = new_dual_end(); local data = env:seed("itemBar", { { "bass", 1.0 }, { "item167" } })
  env.runtime.life:set_hunger(env.player, 100); env:sync_player()

  env:step(0.2); env:click("ItemBarSlot1")
  local b = env:bar(); eq(1, b.selectedSlot); eq("slot", b.held.kind); eq(1, b.held.slot)
  eq("吃鲈鱼", env:txt("BtnItemActionLabel"))
  env:step(0.2); env:click("ItemAction2"); nil_(env:bar().slots[1])
  ok(env.runtime:get_player_tree(env.player.UserId).states.hunger:now() > 100); ok(env.store.vitals:now().hunger > 100)

  env:step(0.2); env:click("ItemBarSlot2"); eq("使用加速药水", env:txt("BtnItemActionLabel"))
  env:step(0.2); env:click("ItemAction2"); nil_(env:bar().slots[2]); eq(1, data.extra.growth.potions.item167)
 end)

 it("链路2：统一菜单打开下跨容器拖拽与稀有鱼确认", function()
  local env = new_dual_end(); env:seed("all", { { "bass", 1.0 }, { "item7", 1.0 }, { "carp", 1.0 } })
  env:step(0.2); env:click("BtnMenuEntry"); eq("menu", env.store.active_modal:now()); eq("backpack", env.store.menu_tab:now())

  env:clear_c2s(); env:drag_slot("ItemBarSlot1", env:bp_pos(1))
  local s2a = env:sent_on("ItemBarAction"); eq(1, #s2a); eq("MoveSlot", s2a[1].action)
  eq("carp", env:bar().slots[1].itemId); eq("bass", env:bar().backpack[1].itemId)

  local pn = assert(env:child("PanelUnifiedMenu"))
  env:clear_c2s(); env:drag_slot("ItemBarSlot1", { x = pn.Position.x, y = pn.Position.y + pn.Size.y / 2 - 40 })
  eq(0, #env:sent_on("ItemBarAction")); eq("carp", env:bar().slots[1].itemId)

  local outside = { x = 60, y = 500 }
  env:clear_c2s(); env:drag_slot("ItemBarSlot1", outside)
  local s2c = env:sent_on("ItemBarAction"); eq(1, #s2c); eq("Drop", s2c[1].action)
  nil_(env:bar().slots[1]); eq(1, #env:ground())

  env:clear_c2s(); env:drag_slot("ItemBarSlot2", outside)
  eq(0, #env:sent_on("ItemBarAction")); eq("confirm", env.store.active_modal:now())
  env:click("BtnYes")
  local s2d = env:sent_on("ItemBarAction"); eq(1, #s2d); eq("Drop", s2d[1].action)
  nil_(env:bar().slots[2]); eq(2, #env:ground())
 end)

 it("链路3：单次拾取与长按全部拾取", function()
  local env = new_dual_end(); local data = env:seed("all")
  env:place("bass", 0); env:place("carp", 0.5)
  env:step(0.25); env:click("BtnPickupCluster")
  ok(env:vis("LootFeedRow_1")); eq("鲈鱼 ×1", env:txt("LootFeedLabel_1")); eq(GameCfg.Items.Definitions.bass.Icon, env:child("LootFeedIcon_1").Image)

  env:place("tilapia", 0.4); env:place("goldfish", 0.6)
  env:step(0.2); env:clear_c2s()
  local btn = assert(env:child("BtnPickupCluster"))
  btn.OnTouchBegan:Fire({ BeganPosition = { x = 50, y = 50 } }); env:step(0.4)
  btn.OnTouchEnded:Fire({ EndedPosition = { x = 50, y = 50 } }); env:drain()
  local sent = env:sent_on("ItemBarAction"); eq(1, #sent); eq("PickupAll", sent[1].action); eq(0, #env:ground())
  for _, id in ipairs({ "carp", "tilapia", "goldfish" }) do eq(1, data:item_count(id)) end
  local key = env.save:key(env.player.UserId); ok(#env.values[key].bar + #env.values[key].bp >= 4)

  while data:add_item("knifeFish", 1.0, nil, 1) do end; env:sync_player()
  env:place("catfish", 0); env:step(0.2); env:click("BtnPickupCluster")
  local msg = env.store.message:now(); nn(msg); eq("背包已满", msg.text)
 end)

 it("链路4：统一菜单盲盒抽卡", function()
  local env = new_dual_end(); local data = env:seed("all")
  local tw = 0; for _, e in ipairs(GameCfg.Blindbox.Entries) do tw = tw + e.weight end
  env.random_override = function() return tw end

  env:step(0.2); env:click("BtnMenuEntry"); env:click("BtnMenuTab_mall"); eq("mall", env.store.menu_tab:now())
  env:step(0.2); env:click("BtnBlindboxSingle")
  ok(env.platform:handle_test_action(env.player, { action = "ResolveFlow", outcome = "success" })); env:drain()
  eq(1, data:item_count("item7")); ok(env:vis("LootFeedRow_1")); eq("极品罗非鱼 ×1", env:txt("LootFeedLabel_1"))

  while data:add_item("bass", 1.0, nil, 1) do end; env:sync_player(); env:step(3.0); no(env:vis("LootFeedRow_1"))
  env:step(0.2); env:click("BtnBlindboxSingle"); env:click("BtnBlindboxSingle")
  ok(env.platform:handle_test_action(env.player, { action = "ResolveFlow", outcome = "success" })); env:drain()
  local res = env.store.blindbox_result:now()
  ok(res.ok); ok(res.draws[1].landed); eq(1, #env:ground()); no(env:vis("LootFeedRow_1"))
 end)

 it("链路5：钓鱼抛竿->上钩->收线->击杀活鱼拾取->重连保留", function()
  local env = new_dual_end({ position = { x = -11.75, y = 2, z = -20 }, forward = { x = 0, y = 0, z = 1 } })
  local data = env:join_local(); data:clear_inventory("all"); ok(data:add_item("starterRod", nil, nil, 1)); ok(data:add_bait("worm", 5)); env:sync_player()

  env:step(0.2); env:click("ItemBarSlot1"); env:step(0.2); env:click("BaitBar"); env:click("BaitPopupCell_worm")
  eq("worm", env:bar().selectedBait); eq("抛竿", env:txt("BtnItemActionLabel"))
  env:step(0.2); env:click("ItemAction2"); eq("cast", env.store.cast:now().phase)
  env:step(GameCfg.Casting.HookDelaySec + 0.05); eq("hooked", env.store.cast:now().phase)
  for _ = 1, 20 do if env.store.cast:now().phase == "landed" then break end; env:click("ItemAction2"); env:step(0.15) end
  local landed = env.store.cast:now(); eq("landed", landed.phase); nn(landed.fishId)
  ok(env:vis("LootFeedRow_1")); eq(GameCfg.Items.Definitions[landed.fishId].Name .. " ×1", env:txt("LootFeedLabel_1"))

  local lf = env.runtime:fish_snapshot(env.player.UserId); eq(1, #lf)
  ok(env.runtime:damage_fish(lf[1].id, 99999)); env:step(0.05)
  eq(0, #env.runtime:fish_snapshot(env.player.UserId)); eq(1, #env:ground())
  env:step(0.2); env:click("BtnPickupCluster"); eq(1, data:item_count(landed.fishId))

  local op = env.player; env.runtime:on_player_removing(op); env:drain()
  local rc = make_player(op.UserId, op.Character.Position, _G.Vector3.New(0, 0, 1))
  env.player, env.players_list = rc, { rc }; env.runtime:on_player_added(rc); env:drain()
  eq(1, assert(env.player_data:get_data_inst(rc)):item_count(landed.fishId))
 end)

 it("链路6：商店步进器批量购买", function()
  local sp = assert(ZoneMarkers.anchor_position_of(require("tests.support.zone_fixtures").snapshot(GameCfg), "Z1_Shop"))
  local env = new_dual_end({ position = { x = sp.x, y = sp.y, z = sp.z } })
  local data = env:seed("all"); ok(data:add_coin(500, nil, "test-seed")); env:sync_player()

  env:step(0.05); env:click("BtnShopEnter_Z1_Shop"); env:click("BtnDialogueSkip"); env:click("BtnShopKeeperBrowse")
  eq("shop", env.store.active_modal:now())
  local wi, wg
  for i, g in ipairs(GameCfg.Shop.list_for_page(1, GameCfg.Shop.Pages[1], true)) do if g.ItemId == "worm" then wi, wg = i, g; break end end
  nn(wi); local b0, p0 = data.data.Bait.worm or 0, data:purchase_count(wg.Number)

  env:click("ShopRow" .. tostring(wi)); for _ = 1, 4 do env:click("BtnShopQtyPlus") end
  eq("5", env:txt("LabelShopQtyValue"))
  env:clear_c2s(); env:step(0.2); env:click("BtnShopBuyDetail")
  local sent = env:sent_on("ShopAction"); eq(1, #sent); eq("Buy", sent[1].action); eq(wg.Number, sent[1].number); eq(5, sent[1].count)
  eq(500 - 5 * wg.Price, data.data.coin); eq(500 - 5 * wg.Price, env.store.coin:now())
  eq(b0 + 5, data.data.Bait.worm); eq(p0 + 5, data:purchase_count(wg.Number)); eq(p0 + 5, env.store.shop:now().purchases[wg.Number])
  ok(env:vis("LootFeedRow_1")); eq("蚯蚓 ×5", env:txt("LootFeedLabel_1"))
 end)

 it("链路7：丢弃与 5 秒撤销闭环", function()
  local env = new_dual_end(); env:seed("all", { { "starterRod" }, { "bass", 1.0 } }); env:step(3.0)

  local s2 = assert(env:child("ItemBarSlot2")); local outside = { x = s2.Position.x, y = s2.Position.y + 220 }
  env:drag_slot("ItemBarSlot2", outside)
  ok(env:vis("LootFeedRow_1")); no(env:vis("LootFeedRow_2"), "双通道 Drop 不得产生两条重复丢弃撤销行")
  assert.matches("已丢弃 鲈鱼", env:txt("LootFeedLabel_1"), 1, true)
  local ub = assert(env:child("BtnLootFeedUndo_1"))
  ok(ub.TouchEnabled); eq("撤销", env:btxt("BtnLootFeedUndo_1"))

  ok(env.save:set_autosave_paused(env.player.UserId, true))
  env:step(0.2); ok(Eui.click(ub)); env:drain()
  ok(ub.TouchEnabled); eq("撤销", env:btxt("BtnLootFeedUndo_1"))
  ok(env.save:set_autosave_paused(env.player.UserId, false))

  env:step(0.2); env:click("BtnLootFeedUndo_1")
  eq("bass", env:bar().slots[2].itemId); no(env:vis("LootFeedRow_1")); no(env:vis("LootFeedRow_2"))

  env:drag_slot("ItemBarSlot2", outside); ok(env:vis("LootFeedRow_1"))
  local drop_id = assert(env:ground()[1].id)
  local other = env:join_other(2002, env.player.Character.Position)
  env:step(0.2); env.channels.ItemBarAction.OnServerEvent:Fire(other, { action = "Pickup", value = drop_id }); env:drain()
  no(assert(env:child("BtnLootFeedUndo_1")).TouchEnabled); eq("已被拾取", env:btxt("BtnLootFeedUndo_1"))
 end)

 it("回归（Gate 2）：d2 撤销中时 d1 双通道 undo_expired 不误复位 d2 且仅弹 1 次提示", function()
  local env = new_dual_end(); env:seed("all", { { "bass", 1.0 }, { "carp", 1.0 } }); env:step(3.0)

  local expired_notifies, orig_notice = 0, env.writer.show_notice
  env.writer.show_notice = function(ws, text, ...)
   if text == "撤销已超时" then expired_notifies = expired_notifies + 1 end; return orig_notice(ws, text, ...)
  end

  env:drop_out("ItemBarSlot1")
  local l1 = env:ground(); eq(1, #l1); local d1_id = l1[1].id
  env:drop_out("ItemBarSlot2")

  local d2_idx
  for idx = 1, 3 do
   if env:vis("LootFeedRow_" .. tostring(idx)) and string.find(env:txt("LootFeedLabel_" .. tostring(idx)), "已丢弃 鲤鱼", 1, true) then d2_idx = idx; break end
  end
  nn(d2_idx, "应存在 d2")

  env:step(0.2); local d2_name = "BtnLootFeedUndo_" .. tostring(d2_idx); local d2_btn = assert(env:child(d2_name))
  ok(Eui.click(d2_btn)); no(d2_btn.TouchEnabled); eq("撤销中", env:btxt(d2_name))

  local exp = { ok = false, action = "UndoDiscard", drop_id = d1_id, reason = "expired", message = "撤销已超时" }
  env.channels.LootResult:FireClient(env.player, DeepCopy.copy(exp)); env.channels.ItemBarResult:FireClient(env.player, DeepCopy.copy(exp))

  eq(1, expired_notifies, "仅弹 1 次超时提示")
  ok(env:vis("LootFeedRow_1")); assert.matches("已丢弃 鲤鱼", env:txt("LootFeedLabel_1"), 1, true); no(env:vis("LootFeedRow_2"))
  no(assert(env:child("BtnLootFeedUndo_1")).TouchEnabled, "不得误复位 d2"); eq("撤销中", env:btxt("BtnLootFeedUndo_1"))

  env:drain(); eq("carp", env:bar().slots[2].itemId)
 end)
end)
