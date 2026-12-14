local Host = require("tests.support.client_hud_host")
local FishCombatView = require("client.views.fish_combat")
local FishSnapshot = require("server.runtime.fish_snapshot")

describe("活鱼血条与预警投影（#309 客户端宿主）", function()
  local function mount(initial_now)
    return Host.mount({
      initial_now = initial_now or 10,
      touch_default = false,
      docks = { fish_combat = FishCombatView.bar_spec(), fish_warning = FishCombatView.warning_spec() },
    })
  end

  it("战斗快照投影血条与标签，鱼消失或根销毁后零残留", function()
    local env = mount()
    assert.is_true(env:ingest("FishCombatState", {
      list = {
        { id = "f1", fishId = "eel", name = "电鳗", health = 200, max_health = 300, label = "放电" },
        { id = "f2", fishId = "bass", name = "鲈鱼", health = 20, max_health = 20, label = "逃脱" },
      },
    }))
    assert.equals(2, env:alive_count("FishBar_"))
    assert.equals("电鳗 200/300", env:node_alive("FishBar_f1").Text)
    assert.equals("放电", env:node_alive("FishTag_f1").Text)

    assert.is_true(env:ingest("FishCombatState", {
      list = { { id = "f2", fishId = "bass", name = "鲈鱼", health = 10, max_health = 20, label = "逃脱" } },
    }))
    assert.equals(1, env:alive_count("FishBar_"), "血条残留 " .. tostring(env:alive_count("FishBar_")))
    assert.is_nil(env:node_alive("FishBar_f1"))
    assert.equals("鲈鱼 10/20", env:node_alive("FishBar_f2").Text)

    assert.is_true(env:ingest("FishCombatState", { list = {} }))
    assert.equals(0, env:alive_count("FishBar_"))
    assert.equals(0, env:alive_count("FishTag_"))
    env:dispose()
  end)

  it("预警贴花随快照出现和消失，根销毁后零残留", function()
    local env = mount()
    assert.equals(0, env:alive_count("FishWarn_"))
    assert.is_true(env:ingest("FishCombatState", {
      list = {},
      warnings = { { id = "w1", fishId = "alligatorGar", kind = "bite", position = { x = 10, y = 2, z = 15 } } },
    }))
    assert.equals(1, env:alive_count("FishWarn_"))
    local warn1 = env:node_alive("FishWarn_w1")
    assert.is_true(warn1.Parent ~= nil and warn1.Parent.IsSceneNode == true)
    assert.is_true(env:ingest("FishCombatState", { list = {}, warnings = {} }))
    assert.equals(0, env:alive_count("FishWarn_"))

    assert.is_true(env:ingest("FishCombatState", {
      warnings = { { id = "w2", fishId = "fish56Boss", kind = "stomp", position = { x = 20, y = 2, z = 25 } } },
    }))
    assert.equals(1, env:alive_count("FishWarn_"))
    env.root:Destroy()
    assert.equals(0, env:alive_count("FishWarn_"))
    assert.is_false(env.view.is_alive:now())
  end)

  it("帝王蟹眩晕态快照透传 wake_at 与眩晕标签，视图同步显示眩晕倒计时与安全输出提示", function()
    local row = FishSnapshot.fish_row({
      Id = 23, fish_id = "fish23Elite", State = "stunned", wake_at = 105,
      combat_position = { x = 12, y = 2, z = 18 }, carrier = { Health = 900 },
    })
    assert.equals("stunned", row.state)
    assert.equals(105, row.wake_at)
    assert.equals("眩晕", row.label)

    local env = mount(100)
    assert.is_true(env:ingest("FishCombatState", { list = { row } }))
    local tag = env:node_alive("FishTag_23")
    assert.equals("眩晕 5秒", tag.Text)
    assert.equals("眩晕 · 安全输出", env:node_alive("SleepZone_23").Text)

    env:step(2)
    assert.equals("眩晕 3秒", tag.Text)

    local awake_row = FishSnapshot.fish_row({
      Id = 23, fish_id = "fish23Elite", State = "combat",
      combat_position = { x = 12, y = 2, z = 18 }, carrier = { Health = 850 },
    })
    assert.is_nil(awake_row.wake_at)
    assert.equals("战斗", awake_row.label)
    assert.is_true(env:ingest("FishCombatState", { list = { awake_row } }))
    assert.equals("战斗", tag.Text)
    assert.is_nil(env:node_alive("SleepZone_23"))
    env:dispose()
  end)
end)
