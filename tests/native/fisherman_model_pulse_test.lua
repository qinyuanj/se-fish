local GameCfg = require("common.rules.game_cfg")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local FishermanView = require("client.views.fisherman")
local Eui = require("tests.support.eui_double")
local fs = require("tests.support.fs_fixture")

local function model(scale) return { Scale = { x = scale, y = scale, z = scale } } end
local function base(scale) return { x = scale, y = scale, z = scale } end

describe("钓鱼佬模型按区脉冲", function()
  local old_vector, arbiter
  before_each(function()
    old_vector = rawget(_G, "Vector3")
    _G.Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end }
    local positions = {}
    for index, npc in ipairs(GameCfg.Interact.Fishermen) do
      positions[npc.AnchorNames[1]] = { x = index * 20, y = 0, z = 0 }
    end
    arbiter = InteractPromptArbiter.new(nil, { snapshot = { ready = true, AnchorPositions = positions } })
  end)
  after_each(function()
    arbiter = nil
    _G.Vector3 = old_vector
  end)

  local function mount(models, resolve_model)
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local shared, sent = {}, {}
    local anchors = {}
    for index, npc in ipairs(GameCfg.Interact.Fishermen) do
      anchors[#anchors + 1] = {
        npc = npc, name = npc.AnchorNames[1], index = index,
        position = { x = index * 20, y = 0, z = 0 },
      }
    end
    local root = Eui.node({ Name = "UIRoot" })
    RootView.mount(root, store, {
      ui_coord = { interact_arbiter = arbiter },
      hud = { FishermanView.presentation_spec({ shared = shared, models = models, resolve_model = resolve_model }) },
      docks = { fisherman = FishermanView.bubble_spec({ shared = shared, anchors = anchors }) },
      services = {
        send_interact = function(payload) sent[#sent + 1] = payload end,
        next_seq = function() return #sent + 1 end,
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
          Text = props and (props.Text or props.ButtonText) or "",
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    local function feed(index)
      writer:update_spatial({ x = index * 20, y = 0, z = 0 }, {})
      local name = GameCfg.Interact.Fishermen[index].AnchorNames[1]
      local button = root:FindFirstChild("BtnFishermanFeed" .. index .. "_" .. name, true)
      assert.is_true(Eui.click(button))
      writer:ingest_event("InteractResult", { ok = true, action = "Feed", coins = 1 })
    end
    return root, writer, sent, feed
  end

  local function frames(writer, count)
    for _ = 1, count or 20 + 2 do
      writer:advance_clock(1 / 60)
    end
  end

  it("每区一个模型名，01 沿用 FishermanModel，名字互不重复", function()
    local names = {}
    for index, npc in ipairs(GameCfg.Interact.Fishermen) do names[index] = npc.ModelName end
    assert.same({ "FishermanModel", "Z2_FishermanModel", "Z3_FishermanModel", "Z4_FishermanModel",
      "Z5_FishermanModel", "Z6_FishermanModel", "Z7_FishermanModel" }, names)
  end)

  it("喂 03 只脉冲 03 的模型，结束还原基准缩放", function()
    local first, third = model(1), model(2)
    local root, writer, sent, feed = mount({
      [1] = { unit = first, baseScale = base(1) },
      [3] = { unit = third, baseScale = base(2) },
    })
    feed(3)
    assert.same("Feed", sent[1].action)
    local peak = 0
    for _ = 1, 20 + 2 do
      writer:advance_clock(1 / 60)
      peak = math.max(peak, third.Scale.x)
    end
    assert.is_true(peak > 2)
    assert.same({ x = 2, y = 2, z = 2 }, third.Scale)
    assert.same({ x = 1, y = 1, z = 1 }, first.Scale)
    root:Destroy()
  end)

  it("喂食所在区缺模型时不播，别区照常", function()
    local first = model(1)
    local root, writer, _, feed = mount({ [1] = { unit = first, baseScale = base(1) } })
    feed(5)
    frames(writer)
    assert.same({ x = 1, y = 1, z = 1 }, first.Scale)
    feed(1)
    writer:advance_clock(1 / 60)
    assert.is_true(first.Scale.x > 1)
    frames(writer)
    root:Destroy()
  end)

  it("7 个钓鱼区模型均可独立脉冲并互不串扰 (#407)", function()
    local units, models = {}, {}
    for index = 1, 7 do
      units[index] = model(1 + index * 0.1)
      models[index] = { unit = units[index], baseScale = base(1 + index * 0.1) }
    end
    local root, writer, _, feed = mount(models)
    for target = 1, 7 do
      feed(target)
      local peak = 0
      for _ = 1, 20 + 2 do
        writer:advance_clock(1 / 60)
        peak = math.max(peak, units[target].Scale.x)
      end
      assert.is_true(peak > 1 + target * 0.1)
      for other = 1, 7 do
        local expected = 1 + other * 0.1
        assert.is_true(math.abs(units[other].Scale.x - expected) < 1e-6)
      end
    end
    root:Destroy()
  end)

  it("写 Scale 失败后丢弃该模型，不再重试", function()
    local writes = 0
    local broken = setmetatable({}, {
      __index = function(_, key)
        if key == "Scale" then return { x = 1, y = 1, z = 1 } end
      end,
      __newindex = function() writes = writes + 1 error("locked") end,
    })
    local root, writer, _, feed = mount({ [1] = { unit = broken, baseScale = base(1) } })
    feed(1)
    frames(writer)
    assert.same(1, writes)
    root:Destroy()
  end)

  it("流式卸载后重新流入的新模型在喂食时重新解析，不再写已卸载的旧引用", function()
    local first, second, current, calls = model(1), model(1), nil, 0
    current = first
    local root, writer, _, feed = mount({}, function()
      calls = calls + 1
      if current == nil then return nil end
      return { unit = current, baseScale = base(1) }
    end)
    feed(3)
    writer:advance_clock(1 / 60)
    assert.is_true(first.Scale.x > 1)
    frames(writer)
    current = nil
    feed(3)
    frames(writer)
    current = second
    feed(3)
    writer:advance_clock(1 / 60)
    assert.is_true(second.Scale.x > 1)
    assert.same({ x = 1, y = 1, z = 1 }, first.Scale)
    frames(writer)
    assert.same(3, calls)
    root:Destroy()
  end)

  it("启动阶段不阻塞等待模型，延迟加载的模型在喂食时按需解析并脉冲", function()
    local client_main = assert(fs.slurp("client/main.lua"))
    assert.is_nil(client_main:find("wait_for_child", 1, true), "client/main.lua 不得在 HUD 初始化调用阻塞 wait_for_child")

    local store, writer = ClientStore.new({ initial_now = 1000 })
    local shared, resolved_calls = {}, 0
    local late_unit = model(1.5)
    local anchors = {
      {
        npc = GameCfg.Interact.Fishermen[2],
        name = GameCfg.Interact.Fishermen[2].AnchorNames[1],
        index = 2,
        position = { x = 40, y = 0, z = 0 },
      },
    }
    local root = Eui.node({ Name = "UIRoot" })
    RootView.mount(root, store, {
      ui_coord = { interact_arbiter = arbiter },
      hud = {
        FishermanView.presentation_spec({
          shared = shared,
          models = {},
          resolve_model = function(index)
            resolved_calls = resolved_calls + 1
            if index == 2 then return { unit = late_unit, baseScale = base(1.5) } end
          end,
        }),
      },
      docks = { fisherman = FishermanView.bubble_spec({ shared = shared, anchors = anchors }) },
      services = { send_interact = function() end, next_seq = function() return 1 end },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
          Text = props and (props.Text or props.ButtonText) or "",
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
    assert.equals(0, resolved_calls)
    writer:update_spatial({ x = 40, y = 0, z = 0 }, {})
    local btn = root:FindFirstChild("BtnFishermanFeed2_" .. anchors[1].name, true)
    assert.is_true(Eui.click(btn))
    writer:ingest_event("InteractResult", { ok = true, action = "Feed", coins = 5 })
    assert.equals(1, resolved_calls)
    writer:advance_clock(1 / 60)
    assert.is_true(late_unit.Scale.x > 1.5)
    frames(writer)
    assert.same({ x = 1.5, y = 1.5, z = 1.5 }, late_unit.Scale)
    root:Destroy()
  end)

  it("钓鱼佬兑换成功提示映射为可读中文品名，缺失定义时回退原 ID", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local notices = {}
    local root = Eui.node({ Name = "UIRoot" })
    RootView.mount(root, store, {
      hud = { FishermanView.presentation_spec() },
      services = { notify = function(text) notices[#notices + 1] = text end },
      create_node = function(kind, props) return Eui.node({ Kind = kind, Name = props and props.Name }) end,
    })
    writer:ingest_event("InteractResult", {
      ok = true, action = "Feed", exchange = { from = "item31", to = "item121" },
    })
    writer:ingest_event("InteractResult", {
      ok = true, action = "Feed", exchange = { from = "unknownFrom", to = "unknownTo" },
    })
    assert.same({
      "交付完成：虾尾 → 夜明珠",
      "交付完成：unknownFrom → unknownTo",
    }, notices)
    root:Destroy()
  end)

  it("终局通关后重复交付信物返回 already-completed 时提示且不触发模型脉冲", function()
    local store, writer = ClientStore.new({ initial_now = 1000 })
    local notices = {}
    local shared = { last_feed_index = 7 }
    local unit = model(1)
    local root = Eui.node({ Name = "UIRoot" })
    RootView.mount(root, store, {
      hud = { FishermanView.presentation_spec({ shared = shared, models = { [7] = { unit = unit, baseScale = base(1) } } }) },
      services = { notify = function(text) notices[#notices + 1] = text end },
      create_node = function(kind, props) return Eui.node({ Kind = kind, Name = props and props.Name }) end,
    })
    writer:ingest_event("InteractResult", { ok = false, reason = "already-completed" })
    assert.same({ "通关成就已达成，不会重复消耗信物" }, notices)
    writer:advance_clock(1 / 60)
    assert.same({ x = 1, y = 1, z = 1 }, unit.Scale)
    root:Destroy()
  end)
end)
