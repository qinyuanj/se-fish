-- #422 三端行为单测：覆盖 4-31、12-49、12-50、12-51、12-52、14-27
-- 仅验证玩家与跨端协议可观察行为：逃跑条、世界空间招式/弱点边界、玩家哥斯拉吐息走廊。

local GameCfg = require("common.rules.game_cfg")
local GarBiteNotice = require("common.rules.gar_bite_notice")
local SpokeClock = require("common.rules.spoke_clock")
local ServerRuntime = require("server.runtime.server_runtime")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local FishCombatView = require("client.views.fish_combat_view")
local Eui = require("tests.support.eui_double")

local function make_signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i, h in ipairs(handlers) do
            if h == fn then table.remove(handlers, i) return end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function make_vec3(x, y, z)
  return { x = x, y = y, z = z }
end

local function mount_client(initial_now)
  local clock = SpokeClock.new(initial_now or 100)
  local store, writer = ClientStore.new({ clock = clock })
  local root = Eui.node({ Name = "UIRoot" })
  local created = {}
  local scene_nodes = {}
  local view = RootView.mount(root, store, {
    services = {
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
      create_scene_node_at = function(pos, name)
        local node = Eui.node({ Name = name, Position = pos })
        node.IsSceneNode = true
        scene_nodes[#scene_nodes + 1] = node
        return node
      end,
    },
    create_node = function(kind, props)
      local node = Eui.node(props or {})
      node.UnitType = kind
      created[#created + 1] = node
      return node
    end,
    docks = {
      fish_combat = FishCombatView.bar_spec(),
      fish_warning = FishCombatView.warning_spec(),
    },
  })
  return {
    clock = clock,
    store = store,
    writer = writer,
    root = root,
    view = view,
    created = created,
    scene_nodes = scene_nodes,
  }
end

local function alive_nodes(list, prefix)
  local out = {}
  for _, node in ipairs(list) do
    if not node.Destroyed and type(node.Name) == "string" and node.Name:find(prefix, 1, true) == 1 then
      out[#out + 1] = node
    end
  end
  return out
end

local function find_node(list, name)
  for _, node in ipairs(list) do
    if not node.Destroyed and node.Name == name then
      return node
    end
  end
  return nil
end

describe("#422 精英/首领逃跑条与世界空间招式/吐息范围预警", function()
  local saved_vec3, saved_quat, saved_enums, saved_skin

  before_each(function()
    saved_vec3 = _G.Vector3
    saved_quat = _G.Quaternion
    saved_enums = _G.Enums
    saved_skin = GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId
    _G.Vector3 = { New = make_vec3 }
    _G.Quaternion = { Identity = function() return { x = 0, y = 0, z = 0, w = 1 } end }
    _G.Enums = { SkeletalSocketType = { Spine = "socket_body" } }
  end)

  after_each(function()
    _G.Vector3 = saved_vec3
    _G.Quaternion = saved_quat
    _G.Enums = saved_enums
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = saved_skin
  end)

  it("[4-31] 服务端下发固定 flee_at/flee_sec 不因倒计时重发，客户端实时推进逃跑条且不遮挡中央", function()
    local broadcasts = {}
    local runtime = ServerRuntime.new({
      initial_now = 100,
      remote = {
        check_recd = function() return false end,
        get_re = function(_, name)
          return {
            OnServerEvent = make_signal(),
            FireClient = function() end,
            FireAllClients = function(_, payload)
              if name == "FishCombatState" then
                broadcasts[#broadcasts + 1] = payload
              end
            end,
          }
        end,
      },
    })
    runtime:start()
    runtime:mark_started()

    local elite_fish = {
      Id = 11,
      fish_id = "eel",
      State = "combat",
      flee_at = 280,
      facing = { x = 0, z = 1 },
      carrier = { Health = 240, body = { Position = { x = 10, y = 5, z = 20 } } },
    }
    local boss_fish = {
      Id = 12,
      fish_id = "fish56Boss",
      State = "combat",
      flee_at = 400,
      facing = { x = 1, z = 0 },
      carrier = { Health = 20000, body = { Position = { x = 30, y = 5, z = 40 } } },
    }
    local normal_fish = {
      Id = 13,
      fish_id = "bass",
      State = "held",
      flee_at = 101,
      carrier = { Health = 20, body = { Position = { x = 1, y = 5, z = 1 } } },
    }
    runtime.fish_host.Fish[11] = elite_fish
    runtime.fish_host.Fish[12] = boss_fish
    runtime.fish_host.Fish[13] = normal_fish

    assert.is_true(runtime:_publish_fish())
    assert.equals(1, #broadcasts)
    local by_id = {}
    for _, row in ipairs(broadcasts[1].list) do by_id[row.id] = row end
    local row_elite, row_boss, row_normal = by_id[11], by_id[12], by_id[13]

    assert.equals(280, row_elite.flee_at)
    assert.equals(180, row_elite.flee_sec)
    assert.equals("eel", row_elite.fishId)
    assert.is_nil(row_elite.fish_id)
    assert.same({ x = 10, y = 5, z = 20 }, row_elite.position)
    assert.equals(400, row_boss.flee_at)
    assert.equals(300, row_boss.flee_sec)
    assert.is_nil(row_normal.flee_at)

    -- 静止状态再次发布时不重复广播 FishCombatState
    assert.is_true(runtime:_publish_fish())
    assert.equals(1, #broadcasts)

    -- 无 weak_zone 的鱼移动时不触发 FishCombatState 重发，避免每帧广播风暴
    elite_fish.carrier.body.Position = { x = 10.5, y = 5, z = 20 }
    assert.is_true(runtime:_publish_fish())
    assert.equals(1, #broadcasts)

    -- 带 weak_zone 的鱼（鳄雀鳝）移动时按 0.5s 低频窗口节流更新
    local gar_fish = {
      Id = 14,
      fish_id = "alligatorGar",
      State = "combat",
      flee_at = 400,
      facing = { x = 0, z = 1 },
      carrier = { Health = 600, body = { Position = { x = 20, y = 5, z = 10 } } },
    }
    runtime.fish_host.Fish[14] = gar_fish
    assert.is_true(runtime:_publish_fish())
    assert.equals(2, #broadcasts)

    gar_fish.carrier.body.Position = { x = 21, y = 5, z = 10 }
    runtime.clock:step(0.1)
    assert.is_true(runtime:_publish_fish())
    assert.equals(2, #broadcasts)

    runtime.clock:step(0.5)
    assert.is_true(runtime:_publish_fish())
    assert.equals(3, #broadcasts)

    -- 客户端渲染血条、逃跑进度条与倒计时文本
    local client = mount_client(100)
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = { row_elite, row_boss },
    }))
    local hp_bar = find_node(client.created, "FishHpBar_11")
    local flee_bar = find_node(client.created, "FishFleeBar_11")
    local flee_text = find_node(client.created, "FishFleeText_11")
    local boss_flee_text = find_node(client.created, "FishFleeText_12")
    assert.is_not_nil(hp_bar)
    assert.equals("EUILoadingBar", hp_bar.UnitType)
    assert.near(80, hp_bar.Percent, 0.1)
    assert.is_not_nil(flee_bar)
    assert.equals("EUILoadingBar", flee_bar.UnitType)
    assert.near(100, flee_bar.Percent, 0.1)
    assert.equals("逃跑 180秒", flee_text.Text)
    assert.equals("逃跑 300秒", boss_flee_text.Text)
    -- 逃跑条位于屏幕上沿安全区，远离屏幕中央 y=540
    assert.is_true(flee_text.Position.y > 800)

    -- 血量更新原地刷新现有节点，绝不销毁重建
    local row_elite_hit = {}
    for k, v in pairs(row_elite) do row_elite_hit[k] = v end
    row_elite_hit.health = 150
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = { row_elite_hit, row_boss },
    }))
    assert.equals(hp_bar, find_node(client.created, "FishHpBar_11"))
    assert.equals(flee_bar, find_node(client.created, "FishFleeBar_11"))
    assert.near(50, hp_bar.Percent, 0.1)

    -- 时钟推进 30 秒后逃跑条与文本实时递减
    client.writer:advance_clock(30)
    assert.equals("逃跑 150秒", flee_text.Text)
    assert.near(150 * 100 / 180, flee_bar.Percent, 0.5)
    assert.equals("逃跑 270秒", boss_flee_text.Text)

    -- 清场后零残留
    assert.is_true(client.writer:ingest_event("FishCombatState", { list = {} }))
    assert.equals(0, #alive_nodes(client.created, "FishFleeBar_"))
    assert.equals(0, #alive_nodes(client.created, "FishFleeText_"))
    client.view:dispose()
    runtime:shutdown()
  end)

  it("[12-49] ClientStore 订阅 GarBiteNotice 并在 3D 世界地面渲染电鳗放电圆周与睡眠提示，到期或重连清空", function()
    local channels = ClientStore.default_channels()
    local has_channel = false
    for _, ch in ipairs(channels) do
      if ch == "GarBiteNotice" then has_channel = true break end
    end
    assert.is_true(has_channel, "DEFAULT_CHANNELS 必须包含 GarBiteNotice")

    local client = mount_client(50)
    local discharge = GarBiteNotice.lock(21, { x = 10, y = 5, z = 20 }, 0, 1, 5, 180, 1.5)
    discharge.shape, discharge.move, discharge.notice = "circle", "discharge", "bossDischarge"
    assert.is_true(GarBiteNotice.valid(discharge))
    assert.is_true(client.writer:ingest_event("GarBiteNotice", discharge))

    local center = find_node(client.created, "FishWarn_21")
    local edges = alive_nodes(client.created, "WarnEdge_21_")
    assert.is_not_nil(center)
    assert.matches("放电", center.Text, 1, true)
    assert.matches("R=5m", center.Text, 1, true)
    assert.equals(8, #edges, "circle 预警须在圆周均匀放置 8 个世界地面锚点")
    for _, dot in ipairs(edges) do
      local dx = dot.WorldPosition.x - 10
      local dz = dot.WorldPosition.z - 20
      assert.near(5, math.sqrt(dx * dx + dz * dz), 0.05)
    end
    -- 严禁在屏幕正中央 (960, 540) 渲染遮挡视野的死红圆
    assert.is_not_nil(center.Parent)
    assert.is_true(center.Parent.IsSceneNode == true)

    -- 时钟推进越过 duration (1.5s) 后自动过期销毁
    client.writer:step_clock(1.6)
    assert.is_nil(find_node(client.created, "FishWarn_21"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_21_"))

    -- 电鳗睡眠状态同步：HUD 标签倒计时 + 世界空间安全输出提示
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        { id = 21, fishId = "eel", name = "电鳗", health = 200, max_health = 300,
          state = "sleeping", phase = "combat", grounded = true, label = "睡眠",
          wake_at = 61.6, position = { x = 10, y = 5, z = 20 }, yaw = 0 },
      },
    }))
    local tag = find_node(client.created, "FishTag_21")
    local sleep_node = find_node(client.created, "SleepZone_21")
    assert.is_not_nil(tag)
    assert.matches("睡眠 10秒", tag.Text, 1, true)
    assert.is_not_nil(sleep_node)
    assert.is_true(sleep_node.Parent.IsSceneNode == true)

    -- 重连重置清空所有世界预警
    assert.is_true(client.writer:ingest_event("GarBiteNotice", discharge))
    assert.is_not_nil(find_node(client.created, "FishWarn_21"))
    client.writer:reset_session("reconnect")
    assert.is_nil(find_node(client.created, "FishWarn_21"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_"))
    client.view:dispose()
  end)

  it("[12-50] 鳄雀鳝常驻世界空间头部咬击区与后身弱点边界随朝向原地更新，起咬叠加扇形预警", function()
    local client = mount_client(100)
    local gar_cfg = GameCfg.FishCombat.gar
    local gar_weak = {
      range = gar_cfg.BiteRange,
      half_angle_deg = gar_cfg.HeadHalfAngleDeg,
      ground_offset = gar_cfg.Warning.GroundOffset,
    }
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        { id = 31, fishId = "alligatorGar", name = "鳄雀鳝",
          health = 500, max_health = 500, phase = "combat", grounded = true,
          flee_at = 400, flee_sec = 300, position = { x = 20, y = 5, z = 10 }, yaw = 0,
          weak_zone = gar_weak },
      },
    }))
    local head_node = find_node(client.created, "WeakZoneHead_31")
    local back_node = find_node(client.created, "WeakZoneBack_31")
    assert.is_not_nil(head_node)
    assert.is_not_nil(back_node)
    assert.matches("头部", head_node.Text, 1, true)
    assert.matches("后身弱点", back_node.Text, 1, true)
    -- yaw=0 朝向 +Z：头部在 z > 10，后身弱点在 z < 10
    assert.is_true(head_node.WorldPosition.z > 10)
    assert.is_true(back_node.WorldPosition.z < 10)
    assert.equals(5, #alive_nodes(client.created, "WeakEdge_31_H"))
    assert.equals(3, #alive_nodes(client.created, "WeakEdge_31_B"))

    -- 鳄雀鳝掉头 yaw=pi 朝向 -Z：头部与后身边界原地更新且不重建节点
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        { id = 31, fishId = "alligatorGar", name = "鳄雀鳝",
          health = 450, max_health = 500, phase = "combat", grounded = true,
          flee_at = 400, flee_sec = 300, position = { x = 20, y = 5, z = 10 }, yaw = math.pi,
          weak_zone = gar_weak },
      },
    }))
    local head_flipped = find_node(client.created, "WeakZoneHead_31")
    local back_flipped = find_node(client.created, "WeakZoneBack_31")
    assert.equals(head_node, head_flipped)
    assert.equals(back_node, back_flipped)
    assert.is_true(head_flipped.WorldPosition.z < 10)
    assert.is_true(back_flipped.WorldPosition.z > 10)

    -- 鳄雀鳝起咬扇形预警
    local bite = GarBiteNotice.lock(31, { x = 20, y = 5, z = 10 }, 0, -1, 2.5, 90, 1.5)
    bite.shape, bite.move = "cone", "bite"
    assert.is_true(client.writer:ingest_event("GarBiteNotice", bite))
    local warn = find_node(client.created, "FishWarn_31")
    assert.is_not_nil(warn)
    assert.equals(7, #alive_nodes(client.created, "WarnEdge_31_"))
    client.view:dispose()
  end)

  it("[12-51][12-52] 帝王蟹乱刺扇形、蟹老板旋转圆周/冲撞走廊、哥斯拉原子吐息走廊均按 3D 几何渲染", function()
    local client = mount_client(200)

    -- 帝王蟹乱刺 (cone)
    local jab = GarBiteNotice.lock(41, { x = 0, y = 4, z = 0 }, 0, 1, 2.5, 90, 0.5)
    jab.shape, jab.move = "cone", "jab"
    assert.is_true(client.writer:ingest_event("GarBiteNotice", jab))
    assert.matches("乱刺", find_node(client.created, "FishWarn_41").Text, 1, true)
    assert.equals(7, #alive_nodes(client.created, "WarnEdge_41_"))

    -- 蟹老板旋转 (circle R=3)
    local spin = GarBiteNotice.lock(42, { x = 15, y = 4, z = 15 }, 0, 1, 3, 180, 1)
    spin.shape, spin.move = "circle", "spin"
    assert.is_true(client.writer:ingest_event("GarBiteNotice", spin))
    assert.equals(8, #alive_nodes(client.created, "WarnEdge_42_"))

    -- 蟹老板冲撞 (line width=2.5)
    local charge = GarBiteNotice.lock(43, { x = 0, y = 4, z = 0 }, 0, 1, 8, 0, 1.2)
    charge.shape, charge.move, charge.width = "line", "charge", 2.5
    assert.is_true(client.writer:ingest_event("GarBiteNotice", charge))
    local charge_edges = alive_nodes(client.created, "WarnEdge_43_")
    assert.is_true(#charge_edges >= 8)

    -- 哥斯拉原子吐息 (line range=10, width=2, 朝向 +X)
    local breath = GarBiteNotice.lock(44, { x = 5, y = 6, z = 10 }, 1, 0, 10, 0, 1.5)
    breath.shape, breath.move, breath.width = "line", "bossBreath", 2
    assert.is_true(client.writer:ingest_event("GarBiteNotice", breath))
    local breath_node = find_node(client.created, "FishWarn_44")
    assert.is_not_nil(breath_node)
    assert.matches("原子吐息", breath_node.Text, 1, true)
    assert.near(10, breath_node.WorldPosition.x, 0.1)
    assert.near(10, breath_node.WorldPosition.z, 0.1)
    local breath_edges = alive_nodes(client.created, "WarnEdge_44_")
    local min_z, max_z, max_x = math.huge, -math.huge, -math.huge
    for _, dot in ipairs(breath_edges) do
      min_z = math.min(min_z, dot.WorldPosition.z)
      max_z = math.max(max_z, dot.WorldPosition.z)
      max_x = math.max(max_x, dot.WorldPosition.x)
    end
    assert.near(8, min_z, 0.05)
    assert.near(12, max_z, 0.05)
    assert.near(15, max_x, 0.05)

    -- clear 后精确移除单条预警不影响其余条目
    assert.is_true(client.writer:ingest_event("GarBiteNotice", GarBiteNotice.clear(44, "strike")))
    assert.is_nil(find_node(client.created, "FishWarn_44"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_44_"))
    assert.is_not_nil(find_node(client.created, "FishWarn_41"))
    client.view:dispose()
  end)

  it("[14-27] 玩家哥斯拉变身吐息经服务端广播负 fishId 走廊预警，客户端渲染并在退出变身时清理", function()
    GameCfg.Ability.SpecialItem.Godzilla.AppearanceAssetId = "godzillaSkinPlaceholder"
    local notices = {}
    local events = {}
    local remote = {
      check_recd = function() return false end,
      get_re = function(_, name)
        events[name] = events[name] or {
          OnServerEvent = make_signal(),
          FireClient = function() end,
          FireAllClients = function(_, payload)
            if name == "GarBiteNotice" then
              notices[#notices + 1] = payload
            end
          end,
        }
        return events[name]
      end,
    }
    local player = {
      UserId = 88,
      Character = {
        Position = make_vec3(12, 5, 24),
        Rotation = { GetForward = function() return make_vec3(0, 0, 1) end },
        Controller = { GravityEnabled = true, WalkSpeed = 6, Health = GameCfg.Vitals.MaxHealth },
        EggyAppearance = {
          SetAppearanceByAssetId = function() return true end,
          ResetAppearance = function() return true end,
        },
      },
      GetAttribute = function() return nil end,
      SetAttribute = function() end,
    }
    local data = {
      Player = player,
      inited = true,
      load_state = "ready",
      data = {
        FishCoin = 0,
        Zone = "fishPond",
        selected_slot = 1,
        upgrade_level = 0,
        containers = {
          [GameCfg.Items.ContainerId.ItemBar] = { [1] = { itemId = "item170", count = 1 } },
          [GameCfg.Items.ContainerId.Backpack] = {},
        },
        Bait = {},
        weapons = {},
      },
      extra = {
        cooldowns = {},
        survival = { health = GameCfg.Vitals.MaxHealth, hunger = GameCfg.Vitals.MaxHunger },
      },
    }

    local runtime = ServerRuntime.new({
      initial_now = 1000,
      remote = remote,
      player_data = { get_data_inst = function(_, p) return p == player and data or nil end },
    })
    runtime:start()
    runtime:mark_started()
    runtime:on_player_added(player)
    runtime:on_save_ready(player, data)
    runtime.clock:step(0.05)

    -- 玩家释放哥斯拉原子吐息
    events.SpecialItemAction.OnServerEvent:Fire(player, { action = "breath" })
    assert.equals(1, #notices)
    local lock_notice = notices[1]
    assert.is_true(GarBiteNotice.valid(lock_notice))
    local expected_id = -1000000088
    assert.equals(expected_id, lock_notice.fishId)
    assert.equals("lock", lock_notice.kind)
    assert.equals("line", lock_notice.shape)
    assert.equals(GameCfg.Ability.SpecialItem.Godzilla.Breath.Range, lock_notice.range)
    assert.equals(GameCfg.Ability.SpecialItem.Godzilla.Breath.Width, lock_notice.width)

    -- 客户端接入该广播并在玩家前方 0..30m、两侧 ±3m 画出地面走廊
    local client = mount_client(1000)
    assert.is_true(client.writer:ingest_event("GarBiteNotice", lock_notice))
    local id_str = tostring(expected_id)
    local label = find_node(client.created, "FishWarn_" .. id_str)
    local corridor_edges = alive_nodes(client.created, "WarnEdge_" .. id_str .. "_")
    assert.is_not_nil(label)
    assert.matches("30m", label.Text, 1, true)
    assert.is_true(#corridor_edges >= 10)
    local min_x, max_x, min_z, max_z = math.huge, -math.huge, math.huge, -math.huge
    for _, dot in ipairs(corridor_edges) do
      min_x = math.min(min_x, dot.WorldPosition.x)
      max_x = math.max(max_x, dot.WorldPosition.x)
      min_z = math.min(min_z, dot.WorldPosition.z)
      max_z = math.max(max_z, dot.WorldPosition.z)
    end
    assert.near(9, min_x, 0.05)
    assert.near(15, max_x, 0.05)
    assert.near(24, min_z, 0.05)
    assert.near(54, max_z, 0.05)

    -- 玩家切出哥斯拉变身道具时，服务端广播 clear，客户端立即清场
    data.data.selected_slot = nil
    runtime:get_player_tree(88):apply_save_snapshot(data)
    assert.equals(2, #notices)
    local clear_notice = notices[2]
    assert.is_true(GarBiteNotice.valid(clear_notice))
    assert.equals(expected_id, clear_notice.fishId)
    assert.equals("clear", clear_notice.kind)

    assert.is_true(client.writer:ingest_event("GarBiteNotice", clear_notice))
    assert.is_nil(find_node(client.created, "FishWarn_" .. id_str))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_" .. id_str .. "_"))

    client.view:dispose()
    runtime:shutdown()
  end)

  it("4-31 / 12-51 生命周期回归：鱼从 lifted 无逃跑条切入 combat 时补建逃跑条，同一鱼从 cone 直接切 line 动态扩容边缘点池", function()
    local client = mount_client(500)

    -- 1. 刚钓起处于 lifted 阶段（尚无 flee_at 与睡眠标签）
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        { id = 11, fishId = "eel", name = "电鳗", health = 300, max_health = 300, grounded = false },
      },
      warnings = {},
    }))
    assert.is_not_nil(find_node(client.created, "FishBar_11"))
    assert.is_nil(find_node(client.created, "FishFleeBar_11"))

    -- 2. 放下进入 combat 阶段（附带 flee_at=680, flee_sec=180）
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        {
          id = 11, fishId = "eel", name = "电鳗", health = 300, max_health = 300,
          grounded = true, flee_at = 680, flee_sec = 180,
        },
      },
      warnings = {},
    }))
    local flee_bar = find_node(client.created, "FishFleeBar_11")
    local flee_text = find_node(client.created, "FishFleeText_11")
    assert.is_not_nil(flee_bar)
    assert.is_not_nil(flee_text)
    assert.is_true(flee_bar.Visible)
    assert.matches("逃跑 180秒", flee_text.Text, 1, true)

    -- 3. 随后进入电鳗放电后睡眠（附带 wake_at=510），懒建 FishTag_11
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        {
          id = 11, fishId = "eel", name = "电鳗", health = 260, max_health = 300,
          grounded = true, flee_at = 680, flee_sec = 180, state = "sleeping", wake_at = 510, label = "睡眠中",
        },
      },
      warnings = {},
    }))
    local sleep_tag = find_node(client.created, "FishTag_11")
    assert.is_not_nil(sleep_tag)
    assert.is_true(sleep_tag.Visible)
    assert.matches("睡眠 10秒", sleep_tag.Text, 1, true)

    -- 4. 同一条鱼不经 clear 从 7 点 cone 直接切换为长距离 line 走廊（>7 点），池自动扩容不截断远端
    assert.is_true(client.writer:ingest_event("GarBiteNotice", {
      kind = "lock", fishId = 21, shape = "cone", move = "bite",
      position = { x = 0, y = 0, z = 0 }, yaw = 0, range = 6, halfAngleDeg = 45, duration = 2,
    }))
    local cone_visible = 0
    for _, dot in ipairs(alive_nodes(client.created, "WarnEdge_21_")) do
      if dot.Visible then cone_visible = cone_visible + 1 end
    end
    assert.equals(7, cone_visible)

    assert.is_true(client.writer:ingest_event("GarBiteNotice", {
      kind = "lock", fishId = 21, shape = "line", move = "charge",
      position = { x = 0, y = 0, z = 0 }, yaw = 0, range = 25, width = 3, halfAngleDeg = 90, duration = 2,
    }))
    local line_visible, max_z = 0, -math.huge
    for _, dot in ipairs(alive_nodes(client.created, "WarnEdge_21_")) do
      if dot.Visible then
        line_visible = line_visible + 1
        max_z = math.max(max_z, dot.WorldPosition.z)
      end
    end
    assert.is_true(line_visible >= 12)
    assert.near(25, max_z, 0.05)

    client.view:dispose()
  end)
end)
