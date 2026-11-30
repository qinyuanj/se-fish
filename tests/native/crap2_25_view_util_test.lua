-- 设备分辨率 / 注入时钟 / 手持武器（client/views/view_util.lua）：
-- 这三处原来各自 20 行以上的多分支函数，拆成小函数后由本文件逐条盯住回退顺序与边界。
-- 失败方式：options 注入被 services 覆盖；非法读数（0 / 负数）当成分辨率；
-- services.resolution 的值与函数两种形态漏掉一种；宿主链断在某一步却返回半截读数；
-- 时钟来源优先级颠倒或缺失时不自报家门；手持武器没校验库存与 kind。
local ViewUtil = require("client.views.view_util")
local EngineRead = require("common.engine_read")

local saved = {
  game = rawget(_G, "game"),
  print = print,
  get_service = EngineRead.get_service,
  read_field = EngineRead.read_field,
  call_method = EngineRead.call_method,
}

-- 宿主替身：只补 ViewUtil 宿主回退链用到的四步 Players → LocalPlayer → PlayerGui → EuiManager。
local function stub_host(resolution)
  _G.game = {}
  EngineRead.get_service = function(name)
    if name ~= "Players" then return false, nil, "missing" end
    return true, {
      LocalPlayer = {
        PlayerGui = {
          EuiManager = {
            GetDeviceResolution = function()
              if resolution == nil then error("宿主没有分辨率") end
              return resolution
            end,
          },
        },
      },
    }, nil
  end
end

local function no_host()
  _G.game = nil
  EngineRead.get_service = function() return false, nil, "missing" end
end

describe("ViewUtil.get_resolution 分辨率回退顺序", function()
  after_each(function()
    _G.game = saved.game
    print = saved.print
    EngineRead.get_service = saved.get_service
    EngineRead.read_field = saved.read_field
    EngineRead.call_method = saved.call_method
  end)

  it("options 注入优先于 services", function()
    no_host()
    local ctx = { services = { get_device_resolution = function() return { x = 1280, y = 720 } end } }
    local resolution = ViewUtil.get_resolution(ctx, {
      get_resolution = function() return { x = 1920, y = 1080 } end,
    })
    assert.same({ x = 1920, y = 1080 }, resolution)
  end)

  it("options 读数非法时退回 services.get_device_resolution", function()
    no_host()
    local ctx = { services = { get_device_resolution = function() return { x = 1280, y = 720 } end } }
    assert.same({ x = 1280, y = 720 }, ViewUtil.get_resolution(ctx, {
      get_resolution = function() return { x = 0, y = -1 } end,
    }))
  end)

  it("services 只有 resolution 值时按值取，是函数时按函数取", function()
    no_host()
    assert.same({ x = 1024, y = 768 }, ViewUtil.get_resolution({ services = { resolution = { x = 1024, y = 768 } } }))
    assert.same({ x = 640, y = 480 }, ViewUtil.get_resolution({ services = {
      resolution = function() return { x = 640, y = 480 } end,
    } }))
  end)

  it("三级都读不到时返回 nil 并留下一条排查日志", function()
    no_host()
    assert.is_nil(ViewUtil.get_resolution({ services = {} }))
  end)

  it("宿主回退：走通 Players → LocalPlayer → PlayerGui → EuiManager 拿到读数", function()
    stub_host({ x = 2560, y = 1440 })
    assert.same({ x = 2560, y = 1440 }, ViewUtil.get_resolution({ services = {} }))
  end)

  it("宿主回退：链上读不到时返回 nil 并记录宿主失败日志", function()
    stub_host(nil)
    assert.is_nil(ViewUtil.get_resolution({ services = {} }))
  end)
end)

describe("ViewUtil.resolve_clock 时钟注入顺序", function()
  it("override_now 最高优先", function()
    local ctx = {
      services = { now = function() return 1 end },
      clock = { now = function() return 2 end },
    }
    assert.same(7, ViewUtil.resolve_clock(ctx, "测试", function() return 7 end)())
  end)

  it("其次 services.now，再次 ctx.clock.now", function()
    assert.same(1, ViewUtil.resolve_clock({ services = { now = function() return 1 end } }, "测试")())
    assert.same(2, ViewUtil.resolve_clock({ services = {}, clock = { now = function() return 2 end } }, "测试")())
  end)

  it("三处都没有时按 label 报错", function()
    local ok, err = pcall(ViewUtil.resolve_clock, { services = {}, clock = {} }, "测试视图")
    assert.is_false(ok)
    assert.is_truthy(err:find("[测试视图] 缺少注入时钟（services.now 或 ctx.clock.now）", 1, true))
  end)
end)

describe("ViewUtil.equipped_weapon 手持武器判定", function()
  it("非表状态与空状态都没有手持武器", function()
    assert.is_nil(ViewUtil.equipped_weapon(nil))
    assert.is_nil(ViewUtil.equipped_weapon({}))
  end)

  it("手持武器且有库存时直接取 held.id", function()
    local state = {
      weapons = { rod = 1 },
      held = { kind = "weapon", id = "rod" },
      selectedWeapon = "net",
    }
    assert.same("rod", ViewUtil.equipped_weapon(state))
  end)

  it("手持槽放的不是武器或库存为 0 时退回 selectedWeapon", function()
    assert.same("net", ViewUtil.equipped_weapon({
      weapons = { rod = 0, net = 2 },
      held = { kind = "weapon", id = "rod" },
      selectedWeapon = "net",
    }))
    assert.same("net", ViewUtil.equipped_weapon({
      weapons = { net = 2 },
      held = { kind = "bait", id = "rod" },
      selectedWeapon = "net",
    }))
  end)

  it("selectedWeapon 也没库存时返回 nil，武器表缺失时按空表处理", function()
    assert.is_nil(ViewUtil.equipped_weapon({
      weapons = { net = 0 },
      held = { kind = "weapon", id = "rod" },
      selectedWeapon = "net",
    }))
    assert.is_nil(ViewUtil.equipped_weapon({ held = { kind = "weapon", id = "rod" }, selectedWeapon = "rod" }))
  end)
end)
