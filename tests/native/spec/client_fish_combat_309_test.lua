
local Eui = require("tests.support.eui_double")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local FishCombatView = require("client.views.fish_combat")
local FishSnapshot = require("server.runtime.fish_snapshot")
local SpokeClock = require("common.rules.spoke_clock")

local function mount(initial_now)
  local clock = SpokeClock.new(initial_now or 10)
  local store, writer = ClientStore.new({ clock = clock })
  local root = Eui.node({ Name = "UIRoot" })
  local created = {}
  local view = RootView.mount(root, store, {
    services = {
      create_scene_node_at = function(pos, name)
        local node = Eui.node({ Name = name, Kind = "EUISceneNode", Position = pos })
        node.IsSceneNode = true
        created[#created + 1] = node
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
  return { root = root, writer = writer, view = view, created = created }
end

local function alive_named(env, prefix)
  local n = 0
  for _, node in ipairs(env.created) do
    if not node.Destroyed and type(node.Name) == "string" and node.Name:find(prefix, 1, true) == 1 then
      n = n + 1
    end
  end
  return n
end

local function node_named(env, name)
  for _, node in ipairs(env.created) do
    if not node.Destroyed and node.Name == name then return node end
  end
end

describe("活鱼血条与预警投影（#309 客户端宿主）", function()
  it("战斗快照投影血条与标签，鱼消失或根销毁后零残留", function()
    local env = mount()
    assert.is_true(env.writer:ingest_event("FishCombatState", {
      list = {
        { id = "f1", fishId = "eel", name = "电鳗", health = 200, max_health = 300, label = "放电" },
        { id = "f2", fishId = "bass", name = "鲈鱼", health = 20, max_health = 20, label = "逃脱" },
      },
    }))
    assert.equals(2, alive_named(env, "FishBar_"))
    local bar = node_named(env, "FishBar_f1")
    assert.is_not_nil(bar)
    assert.equals("电鳗 200/300", bar.Text)
    local tag = node_named(env, "FishTag_f1")
    assert.is_not_nil(tag)
    assert.equals("放电", tag.Text)

    assert.is_true(env.writer:ingest_event("FishCombatState", {
      list = {
        { id = "f2", fishId = "bass", name = "鲈鱼", health = 10, max_health = 20, label = "逃脱" },
      },
    }))
    assert.equals(1, alive_named(env, "FishBar_"), "血条残留 " .. tostring(alive_named(env, "FishBar_")))
    local gone = node_named(env, "FishBar_f1")
    assert.is_nil(gone, "旧血条仍在 " .. tostring(gone and gone.Text))
    local kept = node_named(env, "FishBar_f2")
    assert.is_not_nil(kept, "剩余血条缺失")
    if kept.Text ~= "鲈鱼 10/20" then
      assert.is_true(false, "血条文本[" .. tostring(kept.Text) .. "]")
    end

    assert.is_true(env.writer:ingest_event("FishCombatState", { list = {} }))
    assert.equals(0, alive_named(env, "FishBar_"))
    assert.equals(0, alive_named(env, "FishTag_"))
    env.view:dispose()
  end)

  it("预警贴花随快照出现和消失，根销毁后零残留", function()
    local env = mount()
    assert.equals(0, alive_named(env, "FishWarn_"))
    assert.is_true(env.writer:ingest_event("FishCombatState", {
      list = {},
      warnings = {
        { id = "w1", fishId = "alligatorGar", kind = "bite", position = { x = 10, y = 2, z = 15 } },
      },
    }))
    assert.equals(1, alive_named(env, "FishWarn_"))
    local warn1 = node_named(env, "FishWarn_w1")
    assert.is_not_nil(warn1)
    assert.is_true(warn1.Parent ~= nil and warn1.Parent.IsSceneNode == true)
    assert.is_true(env.writer:ingest_event("FishCombatState", { list = {}, warnings = {} }))
    assert.equals(0, alive_named(env, "FishWarn_"))

    assert.is_true(env.writer:ingest_event("FishCombatState", {
      warnings = { { id = "w2", fishId = "fish56Boss", kind = "stomp", position = { x = 20, y = 2, z = 25 } } },
    }))
    assert.equals(1, alive_named(env, "FishWarn_"))
    env.root:Destroy()
    assert.equals(0, alive_named(env, "FishWarn_"))
    assert.is_false(env.view.is_alive:now())
  end)

  it("帝王蟹眩晕态快照透传 wake_at 与眩晕标签，视图同步显示眩晕倒计时与安全输出提示", function()
    local row = FishSnapshot.fish_row({
      Id = 23,
      fish_id = "fish23Elite",
      State = "stunned",
      wake_at = 105,
      combat_position = { x = 12, y = 2, z = 18 },
      carrier = { Health = 900 },
    })
    assert.equals("stunned", row.state)
    assert.equals(105, row.wake_at)
    assert.equals("眩晕", row.label)

    local env = mount(100)
    assert.is_true(env.writer:ingest_event("FishCombatState", { list = { row } }))
    local tag = node_named(env, "FishTag_23")
    local safe_zone = node_named(env, "SleepZone_23")
    assert.is_not_nil(tag)
    assert.equals("眩晕 5秒", tag.Text)
    assert.is_not_nil(safe_zone)
    assert.equals("眩晕 · 安全输出", safe_zone.Text)

    env.writer:step_clock(2)
    assert.equals("眩晕 3秒", tag.Text)

    -- 眩晕结束后恢复战斗态：清除安全输出世界标签并切回战斗标签
    local awake_row = FishSnapshot.fish_row({
      Id = 23,
      fish_id = "fish23Elite",
      State = "combat",
      combat_position = { x = 12, y = 2, z = 18 },
      carrier = { Health = 850 },
    })
    assert.is_nil(awake_row.wake_at)
    assert.equals("战斗", awake_row.label)
    assert.is_true(env.writer:ingest_event("FishCombatState", { list = { awake_row } }))
    assert.equals("战斗", tag.Text)
    assert.is_nil(node_named(env, "SleepZone_23"))
    env.view:dispose()
  end)
end)
