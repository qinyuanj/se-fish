-- #489 行为规格测试：首领世界标签与战斗预警按已加载钓鱼区裁剪（RootView + ClientStore 接缝）。

local GameCfg = require("common.rules.game_cfg")
local GarBiteNotice = require("common.rules.gar_bite_notice")
local SpokeClock = require("common.rules.spoke_clock")
local ZoneMarkers = require("common.rules.zone_markers")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local FishCombatView = require("client.views.fish_combat")
local Eui = require("tests.support.eui_double")

local function mount_client(opts)
  opts = opts or {}
  local clock = SpokeClock.new(opts.initial_now or 100)
  local store, writer = ClientStore.new({ clock = clock })
  local root = Eui.node({ Name = "UIRoot" })
  local created = {}
  local scene_calls = {}
  local services = {
    get_device_resolution = function() return { x = 1920, y = 1080 } end,
    zone_snapshot = opts.zone_snapshot,
    zone_loaded = opts.zone_loaded,
  }
  if opts.create_scene_node_at ~= false then
    services.create_scene_node_at = opts.create_scene_node_at or function(pos, name)
      scene_calls[#scene_calls + 1] = { pos = pos, name = name }
      local node = Eui.node({ Name = name, Position = pos })
      node.IsSceneNode = true
      created[#created + 1] = node
      return node
    end
  end
  local view = RootView.mount(root, store, {
    services = services,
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
    scene_calls = scene_calls,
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

describe("#489 首领世界标签与战斗预警流式在场裁剪", function()
  local saved_vec3

  before_each(function()
    saved_vec3 = _G.Vector3
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
  end)

  after_each(function()
    _G.Vector3 = saved_vec3
  end)

  it("3D 场景节点创建返回空时直接跳过世界标签与标点，不弹出 2D 居中标签且后续更新与清理无报错", function()
    local scene_attempts = 0
    local client = mount_client({
      initial_now = 100,
      create_scene_node_at = function()
        scene_attempts = scene_attempts + 1
        return nil
      end,
    })

    local gar_cfg = GameCfg.FishCombat.gar
    local gar_weak = {
      range = gar_cfg.BiteRange,
      half_angle_deg = gar_cfg.HeadHalfAngleDeg,
      ground_offset = gar_cfg.Warning.GroundOffset,
    }

    -- 同时下发招式预警、弱点区与睡眠安全输出窗口
    local discharge = GarBiteNotice.lock(21, { x = 10, y = 5, z = 20 }, 0, 1, 5, 180, 5)
    discharge.shape, discharge.move, discharge.notice = "circle", "discharge", "bossDischarge"
    assert.is_true(client.writer:ingest_event("GarBiteNotice", discharge))
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        {
          id = 31, fishId = "alligatorGar", name = "鳄雀鳝",
          health = 500, max_health = 500, phase = "combat", grounded = true,
          position = { x = 20, y = 5, z = 10 }, yaw = 0, weak_zone = gar_weak,
        },
        {
          id = 23, fishId = "fish23Elite", name = "帝王蟹",
          health = 900, max_health = 1000, state = "sleeping", phase = "combat", grounded = true,
          label = "睡眠", wake_at = 110, position = { x = 12, y = 2, z = 18 }, yaw = 0,
        },
      },
    }))

    assert.is_true(scene_attempts > 0)
    -- 绝不创建退化的 2D 居中/底中标签或标点
    assert.is_nil(find_node(client.created, "FishWarn_21"))
    assert.is_nil(find_node(client.created, "WeakZoneHead_31"))
    assert.is_nil(find_node(client.created, "WeakZoneBack_31"))
    assert.is_nil(find_node(client.created, "SleepZone_23"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_"))
    assert.equals(0, #alive_nodes(client.created, "WeakEdge_"))

    -- 后续实时更新（预警改形态、弱点掉头、睡眠转眩晕）与清理全过程无报错
    local charge = GarBiteNotice.lock(21, { x = 14, y = 5, z = 22 }, 1, 0, 8, 0, 5)
    charge.shape, charge.move, charge.width = "line", "charge", 2.5
    assert.is_true(client.writer:ingest_event("GarBiteNotice", charge))
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        {
          id = 31, fishId = "alligatorGar", name = "鳄雀鳝",
          health = 420, max_health = 500, phase = "combat", grounded = true,
          position = { x = 22, y = 5, z = 12 }, yaw = math.pi, weak_zone = gar_weak,
        },
        {
          id = 23, fishId = "fish23Elite", name = "帝王蟹",
          health = 860, max_health = 1000, state = "stunned", phase = "combat", grounded = true,
          label = "眩晕", wake_at = 112, position = { x = 14, y = 2, z = 19 }, yaw = 0,
        },
      },
    }))

    assert.is_nil(find_node(client.created, "FishWarn_21"))
    assert.is_nil(find_node(client.created, "WeakZoneHead_31"))
    assert.is_nil(find_node(client.created, "WeakZoneBack_31"))
    assert.is_nil(find_node(client.created, "SleepZone_23"))

    -- 清空与销毁同样无报错
    assert.is_true(client.writer:ingest_event("GarBiteNotice", GarBiteNotice.clear(21, "cancel")))
    assert.is_true(client.writer:ingest_event("FishCombatState", { list = {}, warnings = {} }))
    client.view:dispose()
  end)

  it("未提供 create_scene_node_at 或预警缺失合法世界坐标时不弹出 2D 标签", function()
    local client = mount_client({
      initial_now = 100,
      create_scene_node_at = false,
    })

    assert.is_true(client.writer:ingest_event("FishCombatState", {
      warnings = {
        { id = "w_no_pos", fishId = "alligatorGar", kind = "bite" },
        { id = "w_with_pos", fishId = "alligatorGar", kind = "bite", position = { x = 1, y = 2, z = 3 } },
      },
    }))

    assert.equals(0, #alive_nodes(client.created, "FishWarn_"))
    client.view:dispose()
  end)

  it("未加载钓鱼区的招式预警、弱点区与安全输出窗口在渲染采集阶段即被裁剪，不触发 3D 节点与标点池创建", function()
    local snap = ZoneMarkers.resolve_baked(GameCfg)
    local pond_pos = snap.Zones.fishPond.SafeSpot
    local volcano_pos = snap.Zones.volcanoIsland.SafeSpot
    local loaded = { fishPond = true, volcanoIsland = false }
    local client = mount_client({
      initial_now = 100,
      zone_snapshot = snap,
      zone_loaded = function(zone_id) return loaded[zone_id] == true end,
    })

    local gar_cfg = GameCfg.FishCombat.gar
    local gar_weak = {
      range = gar_cfg.BiteRange,
      half_angle_deg = gar_cfg.HeadHalfAngleDeg,
      ground_offset = gar_cfg.Warning.GroundOffset,
    }

    -- 已加载钓鱼区（fishPond）与未加载钓鱼区（volcanoIsland）同时下发招式预警、弱点区、安全输出窗口
    local pond_warn = GarBiteNotice.lock(101, pond_pos, 0, 1, 5, 180, 10)
    pond_warn.shape, pond_warn.move = "circle", "discharge"
    local volcano_warn = GarBiteNotice.lock(201, volcano_pos, 1, 0, 10, 0, 10)
    volcano_warn.shape, volcano_warn.move, volcano_warn.width = "line", "bossBreath", 2
    assert.is_true(client.writer:ingest_event("GarBiteNotice", pond_warn))
    assert.is_true(client.writer:ingest_event("GarBiteNotice", volcano_warn))

    assert.is_true(client.writer:ingest_event("FishCombatState", {
      warnings = {
        { id = "w_volcano", fishId = "fish56Boss", move = "stomp", shape = "circle", range = 4, position = volcano_pos },
      },
      list = {
        {
          id = 102, fishId = "alligatorGar", name = "鳄雀鳝", zoneId = "fishPond",
          health = 500, max_health = 500, phase = "combat", grounded = true,
          position = pond_pos, yaw = 0, weak_zone = gar_weak,
        },
        {
          id = 103, fishId = "eel", name = "电鳗", zoneId = "fishPond",
          health = 200, max_health = 300, state = "sleeping", phase = "combat", grounded = true,
          label = "睡眠", wake_at = 110, position = pond_pos, yaw = 0,
        },
        {
          id = 202, fishId = "fish56Boss", name = "哥斯拉", zoneId = "volcanoIsland",
          health = 20000, max_health = 20000, phase = "combat", grounded = true,
          position = volcano_pos, yaw = 0, weak_zone = gar_weak,
        },
        {
          id = 203, fishId = "fish56Boss", name = "哥斯拉", zoneId = "volcanoIsland",
          health = 18000, max_health = 20000, state = "stunned", phase = "combat", grounded = true,
          label = "眩晕", wake_at = 112, position = volcano_pos, yaw = 0,
        },
      },
    }))

    -- 已加载钓鱼区正常渲染 3D 世界标签与标点池
    local pond_label = find_node(client.created, "FishWarn_101")
    assert.is_not_nil(pond_label)
    assert.is_true(pond_label.Parent ~= nil and pond_label.Parent.IsSceneNode == true)
    assert.equals(8, #alive_nodes(client.created, "WarnEdge_101_"))
    assert.is_not_nil(find_node(client.created, "WeakZoneHead_102"))
    assert.is_not_nil(find_node(client.created, "WeakZoneBack_102"))
    assert.equals(5, #alive_nodes(client.created, "WeakEdge_102_H"))
    assert.equals(3, #alive_nodes(client.created, "WeakEdge_102_B"))
    assert.is_not_nil(find_node(client.created, "SleepZone_103"))

    -- 未加载钓鱼区的三类表现全部裁剪，且从未触发 create_scene_node_at
    assert.is_nil(find_node(client.created, "FishWarn_201"))
    assert.is_nil(find_node(client.created, "FishWarn_w_volcano"))
    assert.is_nil(find_node(client.created, "WeakZoneHead_202"))
    assert.is_nil(find_node(client.created, "WeakZoneBack_202"))
    assert.is_nil(find_node(client.created, "SleepZone_203"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_201_"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_w_volcano_"))
    assert.equals(0, #alive_nodes(client.created, "WeakEdge_202_"))
    for _, call in ipairs(client.scene_calls) do
      local n = tostring(call.name or "")
      assert.is_nil(n:find("201", 1, true), "未加载区招式预警不应触发 3D 建点: " .. n)
      assert.is_nil(n:find("w_volcano", 1, true), "未加载区快照预警不应触发 3D 建点: " .. n)
      assert.is_nil(n:find("202", 1, true), "未加载区弱点区不应触发 3D 建点: " .. n)
      assert.is_nil(n:find("203", 1, true), "未加载区安全输出窗口不应触发 3D 建点: " .. n)
    end

    client.view:dispose()
  end)

  it("目标钓鱼区在场状态翻转时，首领预警、弱点区与安全输出窗口随之出现、原地更新并干净卸载", function()
    local snap = ZoneMarkers.resolve_baked(GameCfg)
    local pond_pos = snap.Zones.fishPond.SafeSpot
    local volcano_pos = snap.Zones.volcanoIsland.SafeSpot
    local loaded = { fishPond = true, volcanoIsland = false }
    local client = mount_client({
      initial_now = 100,
      zone_snapshot = snap,
      zone_loaded = function(zone_id) return loaded[zone_id] == true end,
    })

    local gar_cfg = GameCfg.FishCombat.gar
    local gar_weak = {
      range = gar_cfg.BiteRange,
      half_angle_deg = gar_cfg.HeadHalfAngleDeg,
      ground_offset = gar_cfg.Warning.GroundOffset,
    }

    -- 初始 volcanoIsland 未在场，下发三类表现
    local breath = GarBiteNotice.lock(301, volcano_pos, 1, 0, 10, 0, 20)
    breath.shape, breath.move, breath.width = "line", "bossBreath", 2
    assert.is_true(client.writer:ingest_event("GarBiteNotice", breath))
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        {
          id = 302, fishId = "fish56Boss", name = "哥斯拉", zoneId = "volcanoIsland",
          health = 20000, max_health = 20000, phase = "combat", grounded = true,
          position = volcano_pos, yaw = 0, weak_zone = gar_weak,
        },
        {
          id = 303, fishId = "fish56Boss", name = "哥斯拉", zoneId = "volcanoIsland",
          health = 18000, max_health = 20000, state = "sleeping", phase = "combat", grounded = true,
          label = "睡眠", wake_at = 130, position = volcano_pos, yaw = 0,
        },
      },
    }))
    assert.equals(0, #client.scene_calls)
    assert.is_nil(find_node(client.created, "FishWarn_301"))
    assert.is_nil(find_node(client.created, "WeakZoneHead_302"))
    assert.is_nil(find_node(client.created, "SleepZone_303"))

    -- 在场状态翻转为 true 后，仅推进时钟 1 秒即自动出现（不依赖重发服务端快照）
    loaded.volcanoIsland = true
    client.writer:advance_clock(1)

    local warn_node = find_node(client.created, "FishWarn_301")
    local head_node = find_node(client.created, "WeakZoneHead_302")
    local back_node = find_node(client.created, "WeakZoneBack_302")
    local sleep_node = find_node(client.created, "SleepZone_303")
    assert.is_not_nil(warn_node)
    local warn_scene = warn_node.Parent
    assert.is_true(warn_scene ~= nil and warn_scene.IsSceneNode == true)
    assert.is_true(#alive_nodes(client.created, "WarnEdge_301_") >= 8)
    assert.is_not_nil(head_node)
    assert.is_not_nil(back_node)
    assert.equals(5, #alive_nodes(client.created, "WeakEdge_302_H"))
    assert.equals(3, #alive_nodes(client.created, "WeakEdge_302_B"))
    assert.is_not_nil(sleep_node)
    assert.equals("睡眠 · 安全输出", sleep_node.Text)

    -- 维持在场期间再过 1 秒并下发状态/朝向更新，现有节点原地复用更新不重建
    client.writer:advance_clock(1)
    assert.equals(warn_node, find_node(client.created, "FishWarn_301"))
    assert.is_true(client.writer:ingest_event("FishCombatState", {
      list = {
        {
          id = 302, fishId = "fish56Boss", name = "哥斯拉", zoneId = "volcanoIsland",
          health = 19000, max_health = 20000, phase = "combat", grounded = true,
          position = volcano_pos, yaw = math.pi, weak_zone = gar_weak,
        },
        {
          id = 303, fishId = "fish56Boss", name = "哥斯拉", zoneId = "volcanoIsland",
          health = 17500, max_health = 20000, state = "stunned", phase = "combat", grounded = true,
          label = "眩晕", wake_at = 130, position = volcano_pos, yaw = 0,
        },
      },
    }))
    assert.equals(head_node, find_node(client.created, "WeakZoneHead_302"))
    assert.equals(sleep_node, find_node(client.created, "SleepZone_303"))
    assert.is_true(head_node.WorldPosition.z < volcano_pos.z)
    assert.equals("眩晕 · 安全输出", sleep_node.Text)

    -- 在场状态翻回 false 并推进时钟 1 秒，三类表现及全部 3D 场景节点干净卸载
    loaded.volcanoIsland = false
    client.writer:advance_clock(1)
    assert.is_true(warn_node.Destroyed)
    assert.is_true(warn_scene.Destroyed)
    assert.is_true(head_node.Destroyed)
    assert.is_true(back_node.Destroyed)
    assert.is_true(sleep_node.Destroyed)
    assert.is_nil(find_node(client.created, "FishWarn_301"))
    assert.is_nil(find_node(client.created, "WeakZoneHead_302"))
    assert.is_nil(find_node(client.created, "WeakZoneBack_302"))
    assert.is_nil(find_node(client.created, "SleepZone_303"))
    assert.equals(0, #alive_nodes(client.created, "WarnEdge_301_"))
    assert.equals(0, #alive_nodes(client.created, "WeakEdge_302_"))
    assert.equals(0, #alive_nodes(client.created, "SceneWarn_301"))
    assert.equals(0, #alive_nodes(client.created, "Scene_SleepZone_303"))

    -- 再次切入该钓鱼区（通过空间切区 store.zone_id 变化），表现即时重新出现
    assert.is_true(client.writer:update_spatial(pond_pos, snap.Zones))
    loaded.volcanoIsland = true
    assert.is_true(client.writer:update_spatial(volcano_pos, snap.Zones))
    assert.is_not_nil(find_node(client.created, "FishWarn_301"))
    assert.is_not_nil(find_node(client.created, "WeakZoneHead_302"))
    assert.is_not_nil(find_node(client.created, "SleepZone_303"))

    client.view:dispose()
  end)

  it("zone_loaded 抛错时按未在场安全裁剪且不影响已加载钓鱼区", function()
    local snap = ZoneMarkers.resolve_baked(GameCfg)
    local pond_pos = snap.Zones.fishPond.SafeSpot
    local volcano_pos = snap.Zones.volcanoIsland.SafeSpot
    local client = mount_client({
      initial_now = 100,
      zone_snapshot = snap,
      zone_loaded = function(zone_id)
        if zone_id == "volcanoIsland" then error("host unavailable") end
        return zone_id == "fishPond"
      end,
    })

    local pond_warn = GarBiteNotice.lock(401, pond_pos, 0, 1, 4, 90, 5)
    local volcano_warn = GarBiteNotice.lock(402, volcano_pos, 0, 1, 4, 90, 5)
    assert.is_true(client.writer:ingest_event("GarBiteNotice", pond_warn))
    assert.is_true(client.writer:ingest_event("GarBiteNotice", volcano_warn))

    assert.is_not_nil(find_node(client.created, "FishWarn_401"))
    assert.is_nil(find_node(client.created, "FishWarn_402"))
    client.view:dispose()
  end)
end)
