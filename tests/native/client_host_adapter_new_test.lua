-- client/host_adapter.lua 的 ClientHostAdapter.new 行为测试：
-- 锁定对外 services 契约，以及 nil opts、依赖注入/缺省加载、序号、RE 失败路径、日志缺省等分支。

local ClientHostAdapter = require("client.host.host_adapter")

local service_keys = {
  "open_modal", "close_modal", "set_overlay", "notify", "next_seq",
  "send_gm", "send_hud_operate", "send_item_bar", "send_cast", "send_special",
  "send_lottery", "send_blindbox", "send_platform", "send_story", "send_survival",
  "send_reel", "send_close", "send_ferry", "send_grill", "send_squad", "send_shop",
  "send_interact", "send_weapon", "request_compendium", "request_records",
  "request_blindbox_state", "request_initial_sync", "open_platform_shop",
  "get_eui_manager", "get_device_resolution", "hud_entry_rect", "local_character",
  "aim_direction", "create_scene_node_at", "create_anchor_scene_node",
  "find_lottery_anchor", "create_lottery_scene_node", "zone_loaded",
  "find_scene_unit", "grill_shared",
}

local restores = {}
local function defer(fn)
  restores[#restores + 1] = fn
end

after_each(function()
  for i = #restores, 1, -1 do
    restores[i]()
  end
  restores = {}
end)

local function stub_global(name, value)
  local previous = rawget(_G, name)
  _G[name] = value
  defer(function() _G[name] = previous end)
end

local function stub_module(name, value)
  local previous = package.loaded[name]
  package.loaded[name] = value
  defer(function() package.loaded[name] = previous end)
end

local function assert_contract(services)
  assert.equals("table", type(services))
  for _, key in ipairs(service_keys) do
    if key == "grill_shared" then
      assert.is_nil(services[key], "grill_shared 未注入时应为 nil")
    else
      assert.equals("function", type(services[key]), "services." .. key .. " 必须是函数")
    end
  end
  assert.is_nil(services.sync_silhouettes, "常驻剪影同步接口已移除，不得暴露")
end

local function record_sent()
  local sent = {}
  local remote = {
    get_re = function(_, name)
      return {
        FireServer = function(_, ...)
          sent[#sent + 1] = { name = name, arg_count = select("#", ...), payload = (...) }
        end,
      }
    end,
  }
  return remote, sent
end

local function make_eui(resolution)
  local calls = {}
  local eui = {
    calls = calls,
    GetDeviceResolution = function()
      calls[#calls + 1] = { kind = "resolution" }
      if type(resolution) == "function" then
        return resolution()
      end
      return resolution
    end,
    CreateSceneNodeAtPosition = function(_, position)
      calls[#calls + 1] = { kind = "scene", position = position }
      return { Name = "old" }
    end,
    CreateSceneUIByPrefabKeyAtPosition = function(_, preset, position)
      calls[#calls + 1] = { kind = "prefab", preset = preset, position = position }
      return { Name = "prefab" }
    end,
  }
  return eui
end

local function make_game_ui(eui)
  return { get_eui_manager = function() return eui end }
end

describe("ClientHostAdapter.new 行为契约", function()
  it("opts 为 nil 时返回完整 services 契约", function()
    local services = ClientHostAdapter.new()
    assert_contract(services)
    -- 不套 pcall：缺省依赖下这几个入口必须直接返回，抛错就是回归。
    services.open_modal("m")
    services.close_modal("m")
    services.set_overlay("o", false)
    services.notify("hi")
  end)

  it("注入 remote 时各通道发送，nil payload 不附带参数", function()
    local remote, sent = record_sent()
    local services = ClientHostAdapter.new({ remote = remote })
    services.send_gm({ action = "x" })
    services.send_item_bar(nil)
    services.request_blindbox_state()
    services.request_initial_sync()

    assert.equals(8, #sent)
    assert.equals("GMAction", sent[1].name)
    assert.equals(1, sent[1].arg_count)
    assert.equals("x", sent[1].payload.action)
    assert.equals("ItemBarAction", sent[2].name)
    assert.equals(0, sent[2].arg_count)
    assert.is_nil(sent[2].payload)
    assert.equals("BlindboxStateRequest", sent[3].name)
    assert.equals(0, sent[3].arg_count)
    assert.equals("RequestItemBar", sent[4].name)
    assert.equals(0, sent[4].arg_count)
    assert.is_nil(sent[4].payload)
    assert.equals("RequestLoot", sent[5].name)
    assert.equals(0, sent[5].arg_count)
    assert.equals("RequestQuest", sent[6].name)
    assert.equals(0, sent[6].arg_count)
    assert.equals("RequestStory", sent[7].name)
    assert.equals(0, sent[7].arg_count)
    assert.equals("CompendiumRequest", sent[8].name)
    assert.equals(1, sent[8].arg_count)
    assert.same({ seq = 1 }, sent[8].payload)
  end)

  it("remote 缺 get_re 时直接返回，不发送也不报错", function()
    local services = ClientHostAdapter.new({ remote = {} })
    services.send_gm({ action = "x" })
  end)

  it("event 缺 FireServer 时直接返回，不发送也不报错", function()
    local services = ClientHostAdapter.new({
      remote = { get_re = function() return {} end },
    })
    services.send_gm({ action = "x" })
  end)

  it("动作序号、图鉴序号与记录序号分别递增", function()
    local remote, sent = record_sent()
    local services = ClientHostAdapter.new({ remote = remote })

    assert.equals(1, services.next_seq())
    assert.equals(2, services.next_seq())

    local payload = { op = "discard" }
    services.send_hud_operate(payload)
    assert.equals(3, sent[#sent].payload.seq)
    assert.equals("Operate", sent[#sent].payload.action)
    assert.is_nil(payload.seq)

    services.send_grill({})
    assert.equals("GrillAction", sent[#sent].name)
    assert.equals(4, sent[#sent].payload.seq)
    services.send_grill({ seq = 7 })
    assert.equals(7, sent[#sent].payload.seq)
    local before = #sent
    services.send_grill(nil)
    assert.equals(before, #sent)

    services.request_compendium()
    assert.equals(1, sent[#sent].payload.seq)
    services.request_compendium()
    assert.equals(2, sent[#sent].payload.seq)
    services.request_records(42)
    assert.equals("RecordsRequest", sent[#sent].name)
    assert.equals(42, sent[#sent].payload.fishId)
    assert.equals(1, sent[#sent].payload.seq)
  end)

  it("players 注入优先，缺省时从 game:GetService 读取", function()
    local injected = { LocalPlayer = { Character = { Name = "Injected" } } }
    local injected_services = ClientHostAdapter.new({
      remote = select(1, record_sent()),
      players = injected,
    })
    assert.equals(injected.LocalPlayer.Character, injected_services.local_character())

    local lookups = {}
    stub_global("game", {
      GetService = function(_, name)
        lookups[#lookups + 1] = name
        return { LocalPlayer = { Character = { Name = "Default" } } }
      end,
    })
    local default_services = ClientHostAdapter.new({ remote = select(1, record_sent()) })
    assert.equals("Default", default_services.local_character().Name)
    assert.equals("Players", lookups[1])
  end)

  it("zone_markers、weapon_aim、main_hud_layout 覆盖生效", function()
    local eui = make_eui({ x = 800, y = 600 })
    local services = ClientHostAdapter.new({
      remote = select(1, record_sent()),
      game_ui = make_game_ui(eui),
      zone_markers = {
        anchor_position = function(name)
          return name == "lottery" and { x = 1, y = 2, z = 3 } or nil
        end,
      },
      weapon_aim = { attack_payload = function() return { aim = { x = 9 } } end },
      main_hud_layout = {
        compute = function(input)
          return { rects = { slot = { w = input.width, h = input.height } } }
        end,
      },
    })

    assert.same({ x = 1, y = 2, z = 3 }, services.find_lottery_anchor("lottery").Position)
    assert.is_nil(services.find_lottery_anchor("other"))
    assert.same({ x = 9 }, services.aim_direction())
    assert.same({ w = 800, h = 600 }, services.hud_entry_rect("slot"))
    assert.same({ x = 800, y = 600 }, services.get_device_resolution())
  end)

  it("remote 与 game_ui 缺省时按需加载", function()
    local remote_loads, ui_loads = 0, 0
    stub_module("common.host.re_util", {
      get_re = function()
        remote_loads = remote_loads + 1
        return nil
      end,
    })
    stub_module("client.host.game_ui", {
      get_eui_manager = function()
        ui_loads = ui_loads + 1
        return nil
      end,
    })
    stub_global("game", nil)

    local services = ClientHostAdapter.new()
    assert.equals(0, remote_loads)
    assert.equals(0, ui_loads)
    services.send_gm({})
    assert.equals(1, remote_loads)
    assert.equals(0, ui_loads)
    assert.is_nil(services.get_eui_manager())
    assert.equals(1, ui_loads)
  end)

  it("log 缺省时使用 print 记录分辨率失败", function()
    local lines = {}
    local original_print = _G.print
    _G.print = function(...)
      lines[#lines + 1] = table.concat({ ... }, " ")
    end
    defer(function() _G.print = original_print end)

    local services = ClientHostAdapter.new({ game_ui = {} })
    assert.is_nil(services.get_device_resolution())
    assert.matches("EUI 未就绪", table.concat(lines, "\n"))
  end)

  it("注入 log 覆盖分辨率异常与非法值", function()
    local lines = {}
    local log = function(...)
      lines[#lines + 1] = table.concat({ ... }, " ")
    end

    local throwing = ClientHostAdapter.new({
      log = log,
      game_ui = make_game_ui(make_eui(function() error("boom") end)),
    })
    assert.is_nil(throwing.get_device_resolution())
    local joined = table.concat(lines, "\n")
    assert.matches("读取设备分辨率失败", joined)
    assert.matches("boom", joined)

    local invalid = ClientHostAdapter.new({
      log = log,
      game_ui = make_game_ui(make_eui({ x = 0, y = -1 })),
    })
    assert.is_nil(invalid.get_device_resolution())
    assert.matches("设备分辨率无效", table.concat(lines, "\n"))
  end)

  it("EUI 场景节点、锚点与彩票节点按注入数据创建", function()
    local eui = make_eui()
    local services = ClientHostAdapter.new({ game_ui = make_game_ui(eui) })

    local node = services.create_scene_node_at({ x = 1, y = 2, z = 3 }, "Anchor")
    assert.equals("Anchor", node.Name)

    services.create_anchor_scene_node({ position = { x = 4, y = 5, z = 6 } }, 10)
    local scene_call = eui.calls[#eui.calls]
    assert.equals("scene", scene_call.kind)
    assert.equals(15, scene_call.position.y)

    services.create_lottery_scene_node("Preset", { Position = { x = 1, y = 2, z = 3 } }, { x = 1, Y = 2, z = 3 })
    local last = eui.calls[#eui.calls]
    assert.equals("prefab", last.kind)
    assert.equals("Preset", last.preset)
    assert.equals(2, last.position.x)
    assert.equals(4, last.position.y)
    assert.equals(6, last.position.z)
  end)

  it("缺 EUI、锚点、标记或瞄准载荷时返回 nil 而非崩溃", function()
    local services = ClientHostAdapter.new({
      game_ui = {},
      zone_markers = {},
      weapon_aim = {},
    })
    assert.is_nil(services.find_lottery_anchor("x"))
    assert.is_nil(services.create_anchor_scene_node({ position = { x = 1, y = 2, z = 3 } }, 1))
    assert.is_nil(services.create_lottery_scene_node("P", nil, nil))
    assert.is_nil(services.aim_direction())
  end)

  it("create_scene_node_at 在 EUI 未就绪时报错", function()
    local services = ClientHostAdapter.new({ game_ui = {} })
    assert.has_error(function()
      services.create_scene_node_at({ x = 1, y = 2, z = 3 }, "A")
    end, "场景节点创建时 EUI 未就绪")
  end)

  it("store_writer 注入与 open_platform_shop 组合行为", function()
    local calls = {}
    local remote, sent = record_sent()
    local writer = {
      open_modal = function(_, id, payload) calls[#calls + 1] = { "open", id, payload } end,
      close_modal = function(_, id) calls[#calls + 1] = { "close", id } end,
      set_overlay = function(_, id, active) calls[#calls + 1] = { "overlay", id, active } end,
      show_notice = function(_, text) calls[#calls + 1] = { "notice", text } end,
    }
    local services = ClientHostAdapter.new({ remote = remote, store_writer = writer })

    services.open_modal("m", { a = 1 })
    services.close_modal("m")
    services.set_overlay("o", true)
    services.notify("hi")
    assert.same({ "open", "m", { a = 1 } }, calls[1])
    assert.same({ "close", "m" }, calls[2])
    assert.same({ "overlay", "o", true }, calls[3])
    assert.same({ "notice", "hi" }, calls[4])

    assert.is_true(services.open_platform_shop())
    assert.same({ "open", "platform" }, calls[5])
    assert.equals("PlatformAction", sent[#sent].name)
    assert.equals("OpenCoinShop", sent[#sent].payload.action)
  end)

  it("分辨率原始值为 nil 或字段读取抛错时记录无效并返回 nil", function()
    local lines = {}
    local log = function(...)
      lines[#lines + 1] = table.concat({ ... }, " ")
    end

    local nil_raw = ClientHostAdapter.new({ log = log, game_ui = make_game_ui(make_eui(nil)) })
    assert.is_nil(nil_raw.get_device_resolution())
    assert.matches("设备分辨率无效", table.concat(lines, "\n"))

    local x_throwing_mt = { __index = function() error("x-boom") end }
    local x_throwing = ClientHostAdapter.new({
      log = log,
      game_ui = make_game_ui(make_eui(setmetatable({}, x_throwing_mt))),
    })
    assert.is_nil(x_throwing.get_device_resolution())
    assert.matches("设备分辨率无效", table.concat(lines, "\n"))

    local y_throwing = { x = 10 }
    setmetatable(y_throwing, {
      __index = function(_, key)
        if key == "y" then error("y-boom") end
        return nil
      end,
    })
    local y_throwing_services = ClientHostAdapter.new({
      log = log,
      game_ui = make_game_ui(make_eui(y_throwing)),
    })
    assert.is_nil(y_throwing_services.get_device_resolution())
    assert.matches("设备分辨率无效", table.concat(lines, "\n"))
  end)

  it("EUI 对象存在但缺 GetDeviceResolution 时按未就绪处理", function()
    local lines = {}
    local services = ClientHostAdapter.new({
      log = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end,
      game_ui = { get_eui_manager = function() return {} end },
    })
    assert.is_nil(services.get_device_resolution())
    assert.matches("EUI 未就绪", table.concat(lines, "\n"))
  end)

  it("彩票节点偏移支持大写 X/Z、小写 y 与 nil offset", function()
    local eui = make_eui()
    local services = ClientHostAdapter.new({ game_ui = make_game_ui(eui) })
    local anchor = { Position = { x = 1, y = 2, z = 3 } }

    services.create_lottery_scene_node("A", anchor, { X = 10, y = 20, Z = 30 })
    local upper = eui.calls[#eui.calls]
    assert.equals(11, upper.position.x)
    assert.equals(22, upper.position.y)
    assert.equals(33, upper.position.z)

    services.create_lottery_scene_node("B", anchor, nil)
    local plain = eui.calls[#eui.calls]
    assert.equals(1, plain.position.x)
    assert.equals(2, plain.position.y)
    assert.equals(3, plain.position.z)
  end)

  it("EUI 未就绪或锚点缺 Position 时彩票节点返回 nil", function()
    local no_eui = ClientHostAdapter.new({ game_ui = {} })
    assert.is_nil(no_eui.create_lottery_scene_node(
      "P", { Position = { x = 1, y = 2, z = 3 } }, { x = 1 }
    ))

    local eui = make_eui()
    local no_position = ClientHostAdapter.new({ game_ui = make_game_ui(eui) })
    assert.is_nil(no_position.create_lottery_scene_node("P", {}, nil))
  end)
end)
