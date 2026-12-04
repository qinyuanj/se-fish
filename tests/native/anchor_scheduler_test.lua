local function make_signal()
  local listeners = {}
  return {
    Connect = function(_, fn)
      local entry = { fn = fn, active = true }
      listeners[#listeners + 1] = entry
      return {
        Disconnect = function()
          entry.active = false
        end,
      }
    end,
    Fire = function(_, ...)
      for i = 1, #listeners do
        if listeners[i].active then
          listeners[i].fn(...)
        end
      end
    end,
    Destroy = function(self)
      self.destroyed = true
      listeners = {}
    end,
  }
end

local function make_container(name, attrs)
  local children = {}
  local child_added = make_signal()
  local destroying = make_signal()
  local obj = {
    Name = name,
    UnitId = name .. "_id",
    ChildAdded = child_added,
    Destroying = destroying,
    _children = children,
    FindFirstChild = function(_, child_name)
      return children[child_name]
    end,
    GetAttribute = function(_, key)
      return attrs and attrs[key]
    end,
  }
  return obj
end

local function add_child(parent, name, child)
  child = child or make_signal()
  child.Name = name
  child.Parent = parent
  parent._children[name] = child
  parent.ChildAdded:Fire(child)
  return child
end

describe("AnchorScheduler", function()
  local saved_game
  local saved_mod
  local pending_delays
  local cancelled_timers
  local AnchorScheduler

  before_each(function()
    saved_game = rawget(_G, "game")
    saved_mod = package.loaded["server.host.anchor_scheduler"]
    pending_delays = {}
    cancelled_timers = {}

    local task_svc = {
      Delay = function(_, sec, fn)
        local handle = { sec = sec, fn = fn, cancelled = false }
        pending_delays[#pending_delays + 1] = handle
        return handle
      end,
      Cancel = function(_, handle)
        handle.cancelled = true
        cancelled_timers[#cancelled_timers + 1] = handle
      end,
    }

    _G.game = {
      GetService = function(_, name)
        if name == "RunService" then return { IsServer = function() return true end } end
        if name == "Task" then return task_svc end
        return nil
      end,
      CreateUnit = function(_, class_name, props)
        assert.same("BindableEvent", class_name)
        local sig = make_signal()
        sig.Name = props and props.Name or "BindableEvent"
        return setmetatable(sig, {
          __newindex = function(t, k, v)
            rawset(t, k, v)
            if k == "Parent" and v and v._children then
              v._children[t.Name] = t
            end
          end,
        })
      end,
    }

    package.loaded["server.host.anchor_scheduler"] = nil
    AnchorScheduler = require("server.host.anchor_scheduler")
  end)

  after_each(function()
    _G.game = saved_game
    package.loaded["server.host.anchor_scheduler"] = saved_mod
  end)

  it("在施法阶段按 StartTime 与 Duration 调度 AnchorStart/End/Stop 并支持幂等", function()
    local ability = make_container("SlashAbility")
    local cast_start = add_child(ability, "CastStart")
    add_child(ability, "CastEnd")
    add_child(ability, "CastBreak")

    local anchor = make_container("MeleeAnchor", { StartTime = 0.1, Duration = 0.3, Phase = 2 })
    anchor.Parent = ability

    assert.is_true(AnchorScheduler.attach(anchor))
    assert.is_false(AnchorScheduler.attach(anchor))

    local events = {}
    for _, ev in ipairs({ "AnchorStart", "AnchorEnd", "AnchorBreak", "AnchorStop" }) do
      local sig = anchor:FindFirstChild(ev)
      assert.is_not_nil(sig)
      sig:Connect(function() events[#events + 1] = ev end)
    end

    cast_start:Fire()
    assert.same({}, events)
    assert.same(1, #pending_delays)
    assert.same(0.1, pending_delays[1].sec)

    pending_delays[1].fn()
    assert.same({ "AnchorStart" }, events)
    assert.same(2, #pending_delays)
    assert.same(0.3, pending_delays[2].sec)

    pending_delays[2].fn()
    assert.same({ "AnchorStart", "AnchorEnd", "AnchorStop" }, events)
  end)

  it("施法被打断时取消未到期计时器并派发 AnchorBreak 与 AnchorStop", function()
    local ability = make_container("SlashAbility")
    local cast_start = add_child(ability, "CastStart")
    add_child(ability, "CastEnd")
    local cast_break = add_child(ability, "CastBreak")

    local anchor = make_container("MeleeAnchor", { StartTime = 0, Duration = 0.5, Phase = 2 })
    anchor.Parent = ability
    assert.is_true(AnchorScheduler.attach(anchor))

    local events = {}
    for _, ev in ipairs({ "AnchorStart", "AnchorEnd", "AnchorBreak", "AnchorStop" }) do
      anchor:FindFirstChild(ev):Connect(function() events[#events + 1] = ev end)
    end

    cast_start:Fire()
    assert.same({ "AnchorStart" }, events)
    assert.same(1, #pending_delays)

    cast_break:Fire()
    assert.same(1, #cancelled_timers)
    assert.is_true(pending_delays[1].cancelled)
    assert.same({ "AnchorStart", "AnchorBreak", "AnchorStop" }, events)
  end)

  it("宿主信号延迟就绪时通过 ChildAdded 补连，锚点销毁时断开并清理事件单位", function()
    local ability = make_container("EelAbility")
    local anchor = make_container("EelAnchor", { StartTime = 0, Duration = 0, Phase = 2 })
    anchor.Parent = ability

    assert.is_true(AnchorScheduler.attach(anchor))
    local fired = 0
    local start_sig = anchor:FindFirstChild("AnchorStart")
    start_sig:Connect(function() fired = fired + 1 end)

    local cast_start = add_child(ability, "CastStart")
    add_child(ability, "CastEnd")
    add_child(ability, "CastBreak")

    cast_start:Fire()
    assert.same(1, fired)

    anchor.Destroying:Fire()
    assert.is_true(start_sig.destroyed)
    cast_start:Fire()
    assert.same(1, fired)
  end)

  it("挂载前校验失败不残留状态，补齐父技能后可再次 attach", function()
    local ability = make_container("RetryAbility")
    add_child(ability, "CastStart")
    add_child(ability, "CastEnd")
    add_child(ability, "CastBreak")

    local anchor = make_container("OrphanAnchor", { StartTime = 0, Duration = 0, Phase = 2 })
    assert.is_false(AnchorScheduler.attach(anchor))

    anchor.Parent = ability
    assert.is_true(AnchorScheduler.attach(anchor))
    assert.is_false(AnchorScheduler.attach(anchor))
  end)

  it("连续触发 CastStart 取消前序定时器，过期或销毁后到达的延迟回调不误发事件", function()
    local ability = make_container("ReplayAbility")
    local cast_start = add_child(ability, "CastStart")
    add_child(ability, "CastEnd")
    add_child(ability, "CastBreak")

    local anchor = make_container("ReplayAnchor", { StartTime = 0.2, Duration = 0.4, Phase = 2 })
    anchor.Parent = ability
    assert.is_true(AnchorScheduler.attach(anchor))

    local events = {}
    for _, ev in ipairs({ "AnchorStart", "AnchorEnd", "AnchorBreak", "AnchorStop" }) do
      anchor:FindFirstChild(ev):Connect(function() events[#events + 1] = ev end)
    end

    cast_start:Fire()
    assert.same(1, #pending_delays)
    cast_start:Fire()
    assert.same(2, #pending_delays)
    assert.is_true(pending_delays[1].cancelled)

    -- 即使旧代次回调仍被外部触发，也不应派发事件
    pending_delays[1].fn()
    assert.same({}, events)

    -- 新代次生效
    pending_delays[2].fn()
    assert.same({ "AnchorStart" }, events)
    assert.same(3, #pending_delays)

    -- 销毁后再触发残留 end 回调不应补发 AnchorEnd
    anchor.Destroying:Fire()
    assert.same({ "AnchorStart", "AnchorBreak", "AnchorStop" }, events)
    pending_delays[3].fn()
    assert.same({ "AnchorStart", "AnchorBreak", "AnchorStop" }, events)
  end)
end)
