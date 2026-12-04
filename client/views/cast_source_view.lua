local EngineRead = require("common.host.engine_read")
local GameCfg = require("common.rules.game_cfg")
local FishCustomAssets = require("common.cfg.fish_custom_assets")
local ViewUtil = require("client.views.view_util")

local CastSourceView = {}

local function vector(p) return Vector3.New(p.x, p.y, p.z) end

---@return any
local function create_world(ctx, kind, props)
  local services = ctx.services or {}
  if type(services.create_unit) == "function" then return services.create_unit(kind, props) end
  local ok_w, world = EngineRead.get_service("World", "CastSourceView.create_world")
  if ok_w and world ~= nil and type(world.CreateUnit) == "function" then
    local ok_c, created = pcall(function() return world:CreateUnit(kind, props) end)
    if ok_c then return created else print("[CastSourceView] operation=create_world", tostring(kind), tostring(created)) end
  end
  return nil
end

--- 取这条抛竿对应的鱼配置；状态不是表或没有 fishId 时返回 nil。
local function reef_fish(state)
  if type(state) ~= "table" then return nil end
  if not state.fishId then return nil end
  return GameCfg.Fish[state.fishId]
end

--- 收线是否仍在进行：没有 reel 服务或服务没有 active 方法时一律算进行中。
local function reel_busy(ctx, state)
  local reel = ctx.ui_coord and ctx.ui_coord.reel
  if not reel then return true end
  if type(reel.active) ~= "function" then return true end
  return reel.active(state and state.reelSession)
end

--- 相位与鱼配置是否够资格挂来源：必须在上钩相位且鱼属于礁石岛。
local function hook_ready(state, fish)
  if type(state) ~= "table" then return false end
  return state.phase == "hooked" and fish ~= nil and fish.ZoneId == "reefIsland"
end

--- 上钩点位是否可读：castId 是数字且 hookPosition 是合法三维向量。
local function hook_position_ok(state)
  if type(state.castId) ~= "number" then return false end
  return ViewUtil.read_vec3(state.hookPosition) ~= nil
end

--- 本帧是否该显示礁石抛竿来源：能显示就返回鱼配置，否则 nil。
local function resolve_reef_hook(state, ctx)
  local fish = reef_fish(state)
  if not reel_busy(ctx, state) or not hook_ready(state, fish) or not hook_position_ok(state) then return nil end
  return fish
end

-- 抛竿来源句柄：来源单位、钓线与当前 castId:fishId 都留在句柄上；
-- 方法名沿用拆分前的局部函数名，挂载入口只做装配。
---@class CastSourceHandle: table<string, any>
---@type CastSourceHandle
local CastSourceBehavior = {}

--- 取本地角色：优先 store 里的角色，退化到引擎 Players 服务。
---@param self CastSourceHandle
---@return any
function CastSourceBehavior.character(self)
  local ctx = self.ctx
  local stored = ctx.store.local_character and ctx.store.local_character:now()
  if stored then return stored end
  local ok_p, players = EngineRead.get_service("Players", "CastSourceView.character")
  if not ok_p then return nil end
  local ok_lp, player = EngineRead.read_field(players, "LocalPlayer", "CastSourceView.character")
  if not ok_lp then return nil end
  local ok_ch, ch = EngineRead.read_character(player, "CastSourceView.character")
  return ok_ch and ch or nil
end

--- 销毁来源单位与钓线，并清掉当前键。
---@param self CastSourceHandle
function CastSourceBehavior.clear(self)
  for _, unit in ipairs({ self.body, self.line }) do
    if unit ~= nil then
      EngineRead.destroy_unit(unit, "CastSourceView.clear")
    end
  end
  self.body, self.line, self.current = nil, nil, nil
end

--- 按抛竿状态建/重建来源单位与钓线；同一 castId:fishId 不重建。
---@param self CastSourceHandle
---@param state any
function CastSourceBehavior.sync(self, state)
  local ctx = self.ctx
  local fish = resolve_reef_hook(state, ctx)
  if not fish then
    self:clear()
    return
  end
  local key = tostring(state.castId) .. ":" .. tostring(state.fishId)
  if self.current == key then return end
  self:clear()
  self.current = key
  local p = state.hookPosition
  local item_def = state.fishId and GameCfg.Items.Definitions[state.fishId] or nil
  local visual = FishCustomAssets.resolve_context_visual(state.fishId, fish, item_def, "preview", state.mult)
  local unit_props = {
    Name = "CastSource_" .. tostring(state.castId), Position = vector(p),
    RenderMeshId = visual.mesh,
    Scale = Vector3.New(visual.sx, visual.sy, visual.sz),
    PhysicsActive = false, CanQuery = false,
  }
  local rot = EngineRead.make_yaw_rotation(visual.yaw_offset)
  if rot ~= nil then
    unit_props.Rotation = rot
  end
  if not visual.is_custom then
    unit_props.ModelColor1 = ViewUtil.color(visual.color)
  end
  local ok, created = pcall(create_world, ctx, "WorldUnit", unit_props)
  if not ok or not created then
    self.current = nil
    print("[CastSourceView] 创建来源失败", tostring(created))
    return
  end
  self.body = created
  local line_ok, created_line = pcall(create_world, ctx, "LinkEffectUnit", {
    Name = "CastSourceLine_" .. tostring(state.castId), EffectId = GameCfg.Casting.LineEffect,
    Position = vector(p), EndPosition = vector(p),
  })
  if line_ok and created_line then
    self.line = created_line
  elseif not line_ok then
    print("[CastSourceView] 创建钓线失败", tostring(created_line))
  end
end

--- 读角色当前世界坐标；读不到时三个分量都是 nil。
local function target_vec(target)
  local ok, pos = EngineRead.read_position(target, "CastSourceView.on_frame")
  return ViewUtil.read_vec3(ok and pos or nil)
end

--- 读上钩点位；状态不是表时返回 nil。
local function hook_vec(state)
  if type(state) ~= "table" then return nil end
  return ViewUtil.read_vec3(state.hookPosition)
end

--- 收线进度：没有进度来源或读数不是数字时按 50（即 t=0）处理。
local function reel_progress(reel)
  if type(reel) ~= "table" then return 50 end
  if type(reel.progress) ~= "function" then return 50 end
  local progress = tonumber(reel.progress())
  if progress == nil then return 50 end
  return progress
end

--- 收线进度换算成 0..1 的插值比例：50 以下算 0，100 算 1。
local function lerp_factor(progress)
  return math.min(1, math.max(0, (progress - 50) / 50))
end

--- 写钓线位置：起点跟角色手部、终点跟来源；任一写失败返回 false。
local function write_line(self, dx, dy, dz, p)
  local ok_pos, line_pos = EngineRead.new_vector3(dx, dy + 1, dz, "CastSourceView.on_frame")
  if not ok_pos then return false end
  if not EngineRead.write_field(self.line, "Position", line_pos, "CastSourceView.on_frame") then return false end
  return EngineRead.write_field(self.line, "EndPosition", p, "CastSourceView.on_frame")
end

--- 位置没写全就整体收场：打印失败原因并清掉来源与钓线。
local function frame_written(self, ok_body, ok_line)
  if ok_body and ok_line then return end
  print("[CastSourceView] 更新来源失败")
  self:clear()
end

--- 逐帧把来源单位从入水点插值到角色手上，钓线跟随；写失败就清掉。
---@param self CastSourceHandle
function CastSourceBehavior.on_frame(self)
  local ctx = self.ctx
  if not self.body or not self.current then return end
  local target = self:character()
  local state = ctx.store.cast:now()
  local dx, dy, dz = target_vec(target)
  local ox, oy, oz = hook_vec(state)
  if dx == nil or ox == nil then return end
  local t = lerp_factor(reel_progress(ctx.ui_coord and ctx.ui_coord.reel))
  local ok_v, p = EngineRead.new_vector3(
    ox + (dx - ox) * t,
    oy + (dy + 2 - oy) * t,
    oz + (dz - oz) * t,
    "CastSourceView.on_frame"
  )
  if not ok_v then
    self:clear()
    return
  end
  local ok_b = EngineRead.write_field(self.body, "Position", p, "CastSourceView.on_frame")
  local ok_l = true
  if self.line then ok_l = write_line(self, dx, dy, dz, p) end
  frame_written(self, ok_b, ok_l)
end

--- 激活期内接同步投影、逐帧插值与清理。
---@param self CastSourceHandle
---@param ps table phase scope
function CastSourceBehavior.mount_phase(self, ps)
  local ctx = self.ctx
  ps:effect("CastSourceSync", function(es)
    self:sync(es:d(ctx.store.cast))
  end)
  ps:subscribe(ctx.clock.on_frame, function() self:on_frame() end)
  ps:on_cleanup(function() self:clear() end)
end

--- 挂载抛竿来源：造句柄、注册可见性 memo 与激活 phase。
---@param scope table
---@param ctx table
local function mount(scope, ctx)
  ---@type CastSourceHandle
  local self = {
    scope = scope,
    ctx = ctx,
    body = nil,
    line = nil,
    current = nil,
  }
  for name, method in pairs(CastSourceBehavior) do self[name] = method end

  local active = scope:memo("CastSourceActive", function(ms)
    return resolve_reef_hook(ms:d(ctx.store.cast), ctx) ~= nil
  end)

  scope:phase("CastSourceActivePhase", active, function(ps) self:mount_phase(ps) end)
end

function CastSourceView.spec()
  return {
    name = "CastSource",
    mount = mount,
  }
end

return CastSourceView
