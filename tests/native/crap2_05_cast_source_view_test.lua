-- 切片 05：cast_source_view 拆分后的分支钉（CRAP 清零第 2 轮）。
-- 失败方式先列，每条对应下面的用例：
--   1. 宿主没有 create_unit 替身时不去找引擎 World 服务，或找到了却建不出单位（服务缺失/没有
--      CreateUnit/调用报错）——这两种情况都应安静地建不出来（打印失败、current 已清空、不抛错）；
--   2. 收线进度读不到或不是数字时没有退化成 50，导致来源单位插值到错误位置；
--   3. 角色坐标读不到时仍写半更新坐标；
--   4. castId 不是数字或鱼不在礁石岛时仍建来源单位。
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local CastSourceView = require("client.views.cast_source_view")
local SpokeClock = require("common.spoke_clock")
local GameCfg = require("common.game_cfg")

--- 上钩快照：默认 castId=37 / fishId=item81（礁石岛鱼）。
local function hooked_state(overrides)
  local state = { phase = "hooked", castId = 37, fishId = "item81", reelSession = "s37",
    hookPosition = { x = 880, y = 15, z = 144 } }
  for key, value in pairs(overrides or {}) do state[key] = value end
  return state
end

--- 找一条不在礁石岛的鱼，用来验证来源只给礁石钩子挂。
local function other_fish_id()
  for id, fish in pairs(GameCfg.Fish) do
    if fish.ZoneId ~= "reefIsland" then return id end
  end
  return nil
end

--- 把 Eui 节点当来源/钓线单位收集起来，方便断言建了几个。
local function capture_units(units)
  return function(kind, props)
    local unit = Eui.node({ Name = props.Name, Kind = kind, Position = props.Position })
    unit.Destroyed = false
    units[#units + 1] = unit
    return unit
  end
end

describe("礁石来源可视化拆分后的分支（切片 05）", function()
  local saved_v3, saved_color, saved_game
  before_each(function()
    saved_v3, saved_color = rawget(_G, "Vector3"), rawget(_G, "Color")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    _G.Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end }
  end)
  after_each(function()
    _G.Vector3, _G.Color = saved_v3, saved_color
    _G.game = saved_game
  end)

  --- 挂一套 hud，services 由用例指定。
  local function mount_cast(services)
    local clock = SpokeClock.new(0)
    local store, writer = ClientStore.new({ clock = clock })
    local root = Eui.node({ Name = "UIRoot" })
    local view = RootView.mount(root, store, {
      services = services,
      hud = { CastSourceView.spec() },
      create_node = function(kind, props) return Eui.node({ Kind = kind, Name = props.Name, Parent = props.Parent }) end,
    })
    return { clock = clock, writer = writer, view = view }
  end

  --- 假引擎：只有 World 服务，CreateUnit 由用例指定。
  local function engine_world(world)
    _G.game = {
      GetService = function(_, name)
        if name == "World" then return world end
        return nil
      end,
    }
  end

  describe("来源单位创建", function()
    it("没有 create_unit 替身时退化到引擎 World:CreateUnit", function()
      local created = {}
      engine_world({ CreateUnit = function(_, kind, props)
        created[#created + 1] = { kind = kind, name = props.Name }
        return Eui.node({ Name = props.Name, Kind = kind })
      end })
      local env = mount_cast({ reel = { active = function() return true end, progress = function() return 50 end } })
      env.writer:ingest_event("CastState", hooked_state())
      assert.are.equal(2, #created)
      assert.are.equal("WorldUnit", created[1].kind)
      assert.are.equal("CastSource_37", created[1].name)
      assert.are.equal("LinkEffectUnit", created[2].kind)
      env.view:dispose()
    end)

    it("World 服务取不到时安静地建不出来，下一次快照会重试", function()
      local calls = 0
      _G.game = { GetService = function() calls = calls + 1 error("no-world") end }
      local env = mount_cast({ reel = { active = function() return true end } })
      local ok = pcall(function()
        env.writer:ingest_event("CastState", hooked_state())
        env.writer:ingest_event("CastState", hooked_state())
      end)
      assert.is_true(ok)
      -- 同 castId:fishId 不重建的前提是上次算建成；这里每次都快照都重试，说明 current 没留下。
      assert.is_true(calls >= 2)
      env.view:dispose()
    end)

    it("World 服务没有 CreateUnit 时也建不出来", function()
      local calls = 0
      _G.game = { GetService = function() calls = calls + 1 return {} end }
      local env = mount_cast({ reel = { active = function() return true end } })
      local ok = pcall(function() env.writer:ingest_event("CastState", hooked_state()) end)
      assert.is_true(ok)
      assert.is_true(calls >= 1)
      env.view:dispose()
    end)

    it("CreateUnit 报错时不抛错、只打印失败", function()
      engine_world({ CreateUnit = function() error("unit-boom") end })
      local env = mount_cast({ reel = { active = function() return true end } })
      local ok = pcall(function() env.writer:ingest_event("CastState", hooked_state()) end)
      assert.is_true(ok)
      env.view:dispose()
    end)

    it("有 create_unit 替身时不碰引擎服务", function()
      _G.game = { GetService = function() error("engine-should-not-be-touched") end }
      local units = {}
      local env = mount_cast({ create_unit = capture_units(units), reel = { active = function() return true end } })
      env.writer:ingest_event("CastState", hooked_state())
      assert.are.equal(2, #units)
      env.view:dispose()
    end)
  end)

  describe("逐帧插值的进度来源", function()
    it("没有 reel 服务时按 50 处理，来源停在上钩点", function()
      local units = {}
      local env = mount_cast({ create_unit = capture_units(units) })
      _G.game = { GetService = function(_, name) return name == "Players" and { LocalPlayer = { Character = { Position = { x = 1000, y = 30, z = 200 } } } } or nil end }
      env.writer:ingest_event("CastState", hooked_state())
      env.clock:advance(0.1)
      assert.are.same({ x = 880, y = 15, z = 144 }, units[1].Position)
      env.view:dispose()
    end)

    it("进度不是数字时按 50 处理，是数字字符串时照样换算", function()
      local units = {}
      local progress
      local env = mount_cast({
        create_unit = capture_units(units),
        reel = { active = function() return true end, progress = function() return progress end },
      })
      _G.game = { GetService = function(_, name) return name == "Players" and { LocalPlayer = { Character = { Position = { x = 1000, y = 30, z = 200 } } } } or nil end }
      env.writer:ingest_event("CastState", hooked_state())
      env.clock:advance(0.1)
      assert.are.same({ x = 880, y = 15, z = 144 }, units[1].Position)
      progress = "100"
      env.clock:advance(0.1)
      assert.are.same({ x = 1000, y = 32, z = 200 }, units[1].Position)
      env.view:dispose()
    end)

    it("角色坐标读不到时不动来源位置", function()
      local units = {}
      local env = mount_cast({
        create_unit = capture_units(units),
        reel = { active = function() return true end, progress = function() return 75 end },
      })
      _G.game = { GetService = function() error("no-players") end }
      env.writer:ingest_event("CastState", hooked_state())
      env.clock:advance(0.1)
      assert.are.same({ x = 880, y = 15, z = 144 }, units[1].Position)
      env.view:dispose()
    end)
  end)

  describe("该不该挂来源", function()
    it("castId 不是数字时不建来源", function()
      local units = {}
      local env = mount_cast({ create_unit = capture_units(units), reel = { active = function() return true end } })
      env.writer:ingest_event("CastState", hooked_state({ castId = "37" }))
      assert.are.equal(0, #units)
      env.view:dispose()
    end)

    it("鱼不在礁石岛时不建来源", function()
      local id = other_fish_id()
      assert.is_true(id ~= nil)
      local units = {}
      local env = mount_cast({ create_unit = capture_units(units), reel = { active = function() return true end } })
      env.writer:ingest_event("CastState", hooked_state({ fishId = id }))
      assert.are.equal(0, #units)
      env.view:dispose()
    end)
  end)
end)
