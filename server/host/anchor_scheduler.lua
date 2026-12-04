-- 服务端技能锚点时间轴调度器（L3 宿主层）：
-- 替代业务侧对官方包内部模块 server.packages.ability_system.anchor_logic 的深 require。
-- 契约与官方锚点一致：
--   1. 在锚点脚本下创建/复用 AnchorStart / AnchorBreak / AnchorEnd / AnchorStop 四个 BindableEvent；
--   2. 按 Phase（1=蓄力 / 2=施法）订阅宿主技能的公开事件单位（CastStart/CastEnd/CastBreak 等）；
--   3. 按 StartTime 与 Duration 排程点火，并在锚点销毁时断开全部连接、取消定时器并回收信号单位。

local AnchorScheduler = {}

local CAST_PHASE = 2
local ACCUMULATE_PHASE = 1

local ANCHOR_EVENTS = { "AnchorStart", "AnchorBreak", "AnchorEnd", "AnchorStop" }

local PHASE_REQUIRED_EVENTS = {
  [ACCUMULATE_PHASE] = { "AccumulateStart", "AccumulateBreak", "AccumulateEnd", "CastBreak" },
  [CAST_PHASE] = { "CastStart", "CastEnd", "CastBreak" },
}

local attached_anchors = setmetatable({}, { __mode = "k" })

local function find_child(parent, name)
  if not parent or type(parent.FindFirstChild) ~= "function" then return nil end
  return parent:FindFirstChild(name)
end

local function signals_ready(ability_script, required)
  for _, name in ipairs(required) do
    if not find_child(ability_script, name) then return false end
  end
  return true
end

local function create_anchor_signals(anchor_script)
  local signals = {}
  for _, name in ipairs(ANCHOR_EVENTS) do
    local existing = find_child(anchor_script, name)
    if existing then
      signals[name] = existing
    elseif game then
      local ok, unit = pcall(function() return game:CreateUnit("BindableEvent", { Name = name }) end)
      if ok and unit then
        unit.Parent = anchor_script
        signals[name] = unit
      else
        print("[AnchorScheduler] CreateUnit BindableEvent failed: " .. tostring(name) .. " err=" .. tostring(unit))
      end
    end
  end
  return signals
end

local function read_unit_id(anchor_script)
  local ok, unit_id = pcall(function() return anchor_script.UnitId end) -- 引擎脚本节点可能未暴露 UnitId 属性，回退为对象标识
  if ok and unit_id then return unit_id end
  return tostring(anchor_script)
end

local function read_attr(anchor_script, key, fallback)
  if type(anchor_script.GetAttribute) ~= "function" then return fallback end
  local v = anchor_script:GetAttribute(key)
  return v ~= nil and v or fallback
end

local function build_runner(anchor_script, ability_script, phase, anchor_signals)
  local start_time = read_attr(anchor_script, "StartTime", 0)
  local duration = read_attr(anchor_script, "Duration", 0)
  local group_id = read_unit_id(anchor_script)
  local task_svc = game and game:GetService("Task") ---@cast task_svc any
  local is_running = false
  local destroyed = false
  local gen = 0
  local start_timer = nil
  local end_timer = nil
  local connections = {}

  local function fire_event(name)
    local ability_sig = find_child(ability_script, name)
    if ability_sig and type(ability_sig.Fire) == "function" then
      ability_sig:Fire(ability_script, group_id)
    end
    local anchor_sig = anchor_signals[name]
    if anchor_sig and type(anchor_sig.Fire) == "function" then
      anchor_sig:Fire(ability_script)
    end
  end

  local function clear_timers()
    if start_timer and task_svc and type(task_svc.Cancel) == "function" then
      task_svc:Cancel(start_timer)
    end
    start_timer = nil
    if end_timer and task_svc and type(task_svc.Cancel) == "function" then
      task_svc:Cancel(end_timer)
    end
    end_timer = nil
  end

  local function stop()
    clear_timers()
    if not is_running then return end
    is_running = false
    fire_event("AnchorStop")
  end

  local function finish()
    if not is_running then return end
    fire_event("AnchorEnd")
    stop()
  end

  local function on_break()
    if not is_running then return end
    fire_event("AnchorBreak")
    stop()
  end

  local function finish_cast(is_break)
    gen = gen + 1
    clear_timers()
    if is_break then on_break() else finish() end
  end

  local function start(run_gen)
    if destroyed or run_gen ~= gen or is_running then return end
    is_running = true
    fire_event("AnchorStart")
    if duration > 0 and task_svc and type(task_svc.Delay) == "function" then
      end_timer = task_svc:Delay(duration, function()
        if destroyed or run_gen ~= gen then return end
        finish()
      end)
    end
  end

  local function begin_process()
    if destroyed then return end
    clear_timers()
    gen = gen + 1
    local run_gen = gen
    if start_time > 0 and task_svc and type(task_svc.Delay) == "function" then
      start_timer = task_svc:Delay(start_time, function()
        if destroyed or run_gen ~= gen then return end
        start(run_gen)
      end)
    else
      start(run_gen)
    end
  end

  local function connect_host(name, fn)
    local sig = find_child(ability_script, name)
    if sig and type(sig.Connect) == "function" then
      connections[#connections + 1] = sig:Connect(fn)
    end
  end

  if phase == ACCUMULATE_PHASE then
    connect_host("AccumulateStart", begin_process)
    connect_host("AccumulateBreak", function() finish_cast(true) end)
    connect_host("AccumulateEnd", function() finish_cast(false) end)
    connect_host("CastBreak", function() finish_cast(true) end)
  else
    connect_host("CastStart", begin_process)
    connect_host("CastEnd", function() finish_cast(false) end)
    connect_host("CastBreak", function() finish_cast(true) end)
  end

  return {
    destroy = function()
      if destroyed then return end
      destroyed = true
      gen = gen + 1
      clear_timers()
      if is_running then on_break() end
      for i = 1, #connections do
        local conn = connections[i]
        if conn and type(conn.Disconnect) == "function" then
          pcall(function() conn:Disconnect() end) -- 宿主事件单位可能已先于锚点销毁
        end
        connections[i] = nil
      end
    end,
  }
end

---为锚点脚本挂接时间轴调度（幂等：同一锚点重复调用跳过）。
---@param anchor_script any 锚点脚本单位（需已 parent 到宿主技能单位）
---@return boolean attached 是否成功进入挂接流程
function AnchorScheduler.attach(anchor_script)
  local run_service = game and game:GetService("RunService") ---@cast run_service any
  if run_service and type(run_service.IsServer) == "function" and not run_service:IsServer() then
    return false
  end
  if not anchor_script or attached_anchors[anchor_script] then
    return false
  end

  local ability_script = anchor_script.Parent
  if not ability_script then
    print("[AnchorScheduler] anchor has no parent ability, skip: " .. tostring(anchor_script.Name))
    return false
  end

  local phase = read_attr(anchor_script, "Phase", CAST_PHASE)
  local required = PHASE_REQUIRED_EVENTS[phase]
  if not required then
    print("[AnchorScheduler] unsupported phase anchor, skip: " .. tostring(anchor_script.Name) .. " phase=" .. tostring(phase))
    return false
  end

  attached_anchors[anchor_script] = true

  local anchor_signals = create_anchor_signals(anchor_script)
  local runner = nil
  local pending_conn = nil
  local destroyed = false

  local function start_runner()
    if runner or destroyed then return end
    runner = build_runner(anchor_script, ability_script, phase, anchor_signals)
  end

  if signals_ready(ability_script, required) then
    start_runner()
  elseif ability_script.ChildAdded and type(ability_script.ChildAdded.Connect) == "function" then
    local function try_start()
      if runner or destroyed then return end
      if signals_ready(ability_script, required) then
        if pending_conn then
          pcall(function() pending_conn:Disconnect() end) -- 宿主 ChildAdded 信号可能已卸载
          pending_conn = nil
        end
        start_runner()
      end
    end
    pending_conn = ability_script.ChildAdded:Connect(try_start)
    try_start()
  end

  if anchor_script.Destroying and type(anchor_script.Destroying.Connect) == "function" then
    anchor_script.Destroying:Connect(function()
      destroyed = true
      attached_anchors[anchor_script] = nil
      if pending_conn then
        pcall(function() pending_conn:Disconnect() end) -- 锚点销毁时宿主 ChildAdded 可能已先释放
        pending_conn = nil
      end
      if runner then
        runner.destroy()
        runner = nil
      end
      for name, unit in pairs(anchor_signals) do
        anchor_signals[name] = nil
        if unit and type(unit.Destroy) == "function" then
          pcall(function() unit:Destroy() end) -- 锚点销毁时事件单位可能已被引擎级联回收
        end
      end
    end)
  end

  return true
end

return AnchorScheduler
