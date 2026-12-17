-- 跨设施与世界交互气泡统一互斥仲裁（ADR-0013 / #410）：
-- 在全图 5 类静态设施（商店/渔民/抽奖/烧烤/摆渡）与动态世界交互（抢救/地面掉落物/组队邀请）中
-- 按「距离优先 + 平距按优先级决胜 + 标识字典序兜底」选出唯一激活气泡，防止叠字误触。
local ClientHostAdapter = require("client.host.host_adapter")
local FerryVehicleRules = require("common.rules.ferry_vehicle_rules")
local GameCfg = require("common.rules.game_cfg")
local Spoke = require("common.packages.spoke.api")
local ViewUtil = require("client.views.view_util")

local State = Spoke.State
local FerryPhase = FerryVehicleRules.Phase
local InteractPromptArbiter = {}

--- 统一仲裁优先级（数值越小平距优先级越高；保持 5 类设施既有相对顺序）。
InteractPromptArbiter.PRIORITY = {
  squad_rescue = 0,
  rescue = 1,
  shop = 2,
  fisherman = 3,
  lottery = 4,
  grill = 5,
  ferry = 6,
  ground_loot = 7,
  squad_invite = 8,
}

--- 标准气泡文案预设（格式「名字 · 动词」，供本切片与 Wave 2 统一引用）。
InteractPromptArbiter.PROMPTS = {
  fisherman = { name = "钓鱼佬", verb = "交谈" },
  shop = { name = "商店", verb = "看看" },
  grill = { name = "烧烤架", verb = "烧烤" },
  ferry = { name = "渡船", verb = "乘船" },
  ferry_return = { name = "渡船", verb = "返程" },
  ferry_cart = { name = "摆渡车", verb = "乘车" },
  ferry_cart_hitch = { name = "摆渡车", verb = "搭车" },
  ferry_cart_return = { name = "摆渡车", verb = "返程" },
  ferry_boat = { name = "摆渡船", verb = "乘船" },
  ferry_boat_hitch = { name = "摆渡船", verb = "搭船" },
  ferry_boat_return = { name = "摆渡船", verb = "返程" },
  lottery = { name = "抽奖机", verb = "抽奖" },
  rescue = { name = "玩家", verb = "抢救" },
  squad_rescue = { name = "队友", verb = "抢救" },
  ground_loot = { name = "拾取", verb = "" },
  squad_invite = { name = "玩家", verb = "邀请组队" },
}

local PRIORITY = InteractPromptArbiter.PRIORITY

--- 将气泡主体名与动词统一格式化为「名字 · 动词」。
---@param name string|nil
---@param verb string|nil
---@return string
function InteractPromptArbiter.format_prompt(name, verb)
  local valid_name = type(name) == "string" and name ~= "" and name or nil
  local valid_verb = type(verb) == "string" and verb ~= "" and verb or nil
  if valid_name ~= nil and valid_verb ~= nil then return valid_name .. " · " .. valid_verb end
  if valid_name ~= nil then return valid_name end
  if valid_verb ~= nil then return valid_verb end
  return ""
end

--- 按设施/交互类型取标准「名字 · 动词」气泡文案，可选覆盖动词。
---@param kind string
---@param verb_override string|nil
---@return string
function InteractPromptArbiter.facility_prompt(kind, verb_override)
  local entry = InteractPromptArbiter.PROMPTS[kind]
  if type(entry) ~= "table" then
    return InteractPromptArbiter.format_prompt(nil, verb_override)
  end
  return InteractPromptArbiter.format_prompt(entry.name, verb_override ~= nil and verb_override or entry.verb)
end

local function normalize_candidates(candidates)
  local out = {}
  if type(candidates) ~= "table" then return out end
  for _, entry in ipairs(candidates) do
    if type(entry) == "table" and type(entry.id) == "string" and entry.id ~= ""
      and entry.position ~= nil and type(entry.radius) == "number" and entry.radius >= 0 then
      local px, py, pz = ViewUtil.read_vec3(entry.position)
      if px ~= nil then
        local kind = type(entry.kind) == "string" and entry.kind or "dynamic"
        local rank = type(entry.rank) == "number" and entry.rank or (PRIORITY[kind] or 50)
        out[#out + 1] = {
          id = entry.id,
          position = { x = px, y = py, z = pz },
          radius = entry.radius,
          kind = kind,
          rank = rank,
          use_xyz = entry.use_xyz == true,
        }
      end
    end
  end
  return out
end

local function candidates_equal(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
  for i = 1, #a do
    local x, y = a[i], b[i]
    if x.id ~= y.id or x.kind ~= y.kind or x.rank ~= y.rank
      or x.radius ~= y.radius or x.use_xyz ~= y.use_xyz
      or x.position.x ~= y.position.x or x.position.y ~= y.position.y or x.position.z ~= y.position.z then
      return false
    end
  end
  return true
end

--- 登记一个静态候选设施；名称或半径非法时跳过（只读导出表可能缺字段）。
---@param list table[]
---@param name any
---@param base_radius any
---@param kind string
---@param rank integer
local function add_facility(list, name, base_radius, kind, rank)
  if type(name) == "string" and name ~= "" and type(base_radius) == "number" then
    list[#list + 1] = { name = name, base_radius = base_radius, kind = kind, rank = rank }
  end
end

local function collect_shop(list)
  for _, stand in ipairs((GameCfg.Shop and GameCfg.Shop.Stands) or {}) do
    add_facility(list, stand.AnchorName, GameCfg.Shop.Radius, "shop", PRIORITY.shop)
  end
end

local function collect_fishermen(list)
  for _, npc in ipairs((GameCfg.Interact and GameCfg.Interact.Fishermen) or {}) do
    for _, name in ipairs(npc.AnchorNames or {}) do
      add_facility(list, name, GameCfg.Interact.Fisherman.Radius, "fisherman", PRIORITY.fisherman)
    end
  end
end

local function collect_lottery(list, snapshot)
  local machine_anchors = GameCfg.Lottery and GameCfg.Lottery.machine_anchors
  local names = machine_anchors and machine_anchors(snapshot) or nil
  for _, name in ipairs(names or {}) do
    add_facility(list, name, GameCfg.Lottery.Radius, "lottery", PRIORITY.lottery)
  end
end

local function collect_grill(list)
  for _, point in ipairs((GameCfg.Grill and GameCfg.Grill.Points) or {}) do
    add_facility(list, point.AnchorName, GameCfg.Grill.Radius, "grill", PRIORITY.grill)
  end
end

local function collect_ferry(list)
  for _, route in ipairs((GameCfg.Ferry and GameCfg.Ferry.Routes) or {}) do
    local outbound, inbound = route.Outbound, route.Return
    if outbound and type(outbound.AnchorName) == "string" and outbound.AnchorName ~= ""
      and type(outbound.Radius) == "number" then
      list[#list + 1] = {
        name = outbound.AnchorName, base_radius = outbound.Radius,
        kind = "ferry", rank = PRIORITY.ferry, route = route, is_outbound = true,
      }
    end
    if inbound then add_facility(list, inbound.AnchorName, inbound.Radius, "ferry", PRIORITY.ferry) end
  end
end

--- 候选是否优于当前最优：先比距离平方，平距再比优先级，最后比标识字典序以保证结果唯一。
---@param candidate { source: string, id: string, dist_sq: number, rank: integer }
---@param best { source: string|nil, id: string|nil, dist_sq: number, rank: integer }
---@return boolean
local function candidate_better(candidate, best)
  if candidate.dist_sq < best.dist_sq - 1e-9 then return true end
  if math.abs(candidate.dist_sq - best.dist_sq) > 1e-9 then return false end
  if candidate.rank ~= best.rank then return candidate.rank < best.rank end
  if candidate.id ~= best.id then return candidate.id < tostring(best.id) end
  return candidate.source < tostring(best.source)
end

---@class InteractPromptArbiterInstance
---@field current_snapshot table|nil
---@field cached_facilities { name: string, base_radius: number, kind: string, rank: integer, route?: table, is_outbound?: boolean }[]|nil
---@field cached_facilities_snapshot table|nil
---@field cached_ferry_plans table<string, table|false>|nil
---@field cached_ferry_plans_snapshot table|nil
---@field ferry_phases table<string, string>
---@field dynamic_sources table<string, table[]>
---@field dynamic_revision table
local ArbiterBehavior = {}

function ArbiterBehavior.bump_revision(self)
  self.dynamic_revision:set(self.dynamic_revision:now() + 1)
end

---@param snapshot table|nil
function ArbiterBehavior.set_snapshot(self, snapshot)
  self.current_snapshot = snapshot
  self.cached_facilities = nil
  self.cached_facilities_snapshot = nil
  self.cached_ferry_plans = nil
  self.cached_ferry_plans_snapshot = nil
end

---@return table|nil
function ArbiterBehavior.get_snapshot(self)
  return self.current_snapshot
end

--- 在 Spoke 响应式作用域中订阅动态气泡候选变更。
---@param scope table EffectScope / MemoScope
---@return integer
function ArbiterBehavior.watch(self, scope)
  if type(scope) == "table" and type(scope.d) == "function" then
    return scope:d(self.dynamic_revision)
  end
  return self.dynamic_revision:now()
end

--- 注册或更新一个动态气泡候选源（如 ground_loot / rescue:squad / squad_invite）。
---@param source_key string
---@param candidates table[]|nil
function ArbiterBehavior.set_source(self, source_key, candidates)
  if type(source_key) ~= "string" or source_key == "" then return end
  local next_list = normalize_candidates(candidates)
  if #next_list == 0 then
    if self.dynamic_sources[source_key] ~= nil then
      self.dynamic_sources[source_key] = nil
      self:bump_revision()
    end
    return
  end
  if candidates_equal(self.dynamic_sources[source_key], next_list) then return end
  self.dynamic_sources[source_key] = next_list
  self:bump_revision()
end

--- 注销一个动态气泡候选源。
---@param source_key string
function ArbiterBehavior.clear_source(self, source_key)
  if type(source_key) ~= "string" or source_key == "" then return end
  if self.dynamic_sources[source_key] ~= nil then
    self.dynamic_sources[source_key] = nil
    self:bump_revision()
  end
end

--- 同步单条去程摆渡航线的客户端阶段（供外推停泊甲板仲裁与隐藏期退让）。
---@param route_id string
---@param phase string|nil
function ArbiterBehavior.set_ferry_phase(self, route_id, phase)
  if type(route_id) ~= "string" or route_id == "" then return end
  local normalized = (type(phase) == "string" and phase ~= "" and phase ~= FerryPhase.Docked) and phase or nil
  if self.ferry_phases[route_id] == normalized then return end
  self.ferry_phases[route_id] = normalized
  self:bump_revision()
end

--- 清空所有摆渡航线阶段缓存（回落默认停泊态）。
function ArbiterBehavior.clear_ferry_phases(self)
  if next(self.ferry_phases) == nil then return end
  self.ferry_phases = {}
  self:bump_revision()
end

--- 按 snapshot 懒缓存单条去程航线的停泊甲板计划，避免移动热路径重复计算。
---@param route table
---@param snap table
---@return table|nil
function ArbiterBehavior.ferry_route_plan(self, route, snap)
  if type(route) ~= "table" or type(route.Id) ~= "string" or type(snap) ~= "table" then return nil end
  if self.cached_ferry_plans_snapshot ~= snap or self.cached_ferry_plans == nil then
    self.cached_ferry_plans = {}
    self.cached_ferry_plans_snapshot = snap
  end
  local cached = self.cached_ferry_plans[route.Id]
  if cached ~= nil then return cached ~= false and cached or nil end
  local plan = FerryVehicleRules.build_route_plan(route, snap)
  self.cached_ferry_plans[route.Id] = plan or false
  return plan
end

--- 清空所有动态气泡候选源。
function ArbiterBehavior.reset_dynamic(self)
  if next(self.dynamic_sources) == nil then return end
  self.dynamic_sources = {}
  self:bump_revision()
end

--- 构建全图 5 类设施的扁平配置清单并缓存在实例上，避免心跳热路径重复遍历配置与分配临时表。
---@param snapshot table|nil
---@return { name: string, base_radius: number, kind: string, rank: integer }[]
function ArbiterBehavior.facility_list(self, snapshot)
  if self.cached_facilities and self.cached_facilities_snapshot == snapshot then return self.cached_facilities end
  local list = {}
  collect_shop(list)
  collect_fishermen(list)
  collect_lottery(list, snapshot)
  collect_grill(list)
  collect_ferry(list)
  self.cached_facilities = list
  self.cached_facilities_snapshot = snapshot
  return list
end

function ArbiterBehavior.resolve_snapshot(self, snapshot)
  local snap = snapshot or self.current_snapshot
  if type(snap) ~= "table" or not snap.ready then return nil end
  return snap
end

--- 在静态设施与所有已注册动态气泡候选中选出唯一最优候选。
---@param position any
---@param character any
---@param snapshot? table
---@return { source: string, id: string, kind: string, dist_sq: number, rank: integer }|nil
function ArbiterBehavior.nearest_candidate(self, position, character, snapshot)
  if position == nil then return nil end
  ---@type { source: string|nil, id: string|nil, kind: string|nil, dist_sq: number, rank: integer }
  local best = { source = nil, id = nil, kind = nil, dist_sq = math.huge, rank = 99 }

  local snap = self:resolve_snapshot(snapshot)
  local positions = snap and snap.AnchorPositions
  if type(positions) == "table" then
    local scale_factor = ClientHostAdapter.interaction_radius(character, 1)
    for _, entry in ipairs(self:facility_list(snap)) do
      local center = positions[entry.name]
      if center ~= nil then
        local dist_sq = ViewUtil.distance_sq_xz(position, center)
        local radius = entry.base_radius * scale_factor
        ---@type number|nil
        local cand_dist_sq = nil
        if entry.kind == "ferry" and entry.is_outbound == true and entry.route ~= nil then
          local phase = self.ferry_phases[entry.route.Id] or FerryPhase.Docked
          if not FerryVehicleRules.is_outbound_prompt_hidden(phase) then
            local plan = self:ferry_route_plan(entry.route, snap)
            local on_deck = plan ~= nil
              and FerryVehicleRules.is_on_deck(plan.dock_start, position, nil, plan.vehicle_spec, plan.dock_yaw)
            local in_anchor = dist_sq ~= nil and dist_sq <= radius * radius
            if FerryVehicleRules.is_hitchhike_phase(phase) then
              -- 倒计时/等待期在甲板上隐藏去程气泡，同步退出仲裁避免遮挡同位其他交互
              if not on_deck and in_anchor then cand_dist_sq = dist_sq end
            else
              -- 未开班时岸边交互圈或停泊甲板（含水路外推泊位）均参与仲裁
              local deck_dist_sq = (on_deck and plan ~= nil) and ViewUtil.distance_sq_xz(position, plan.dock_start) or nil
              if in_anchor and dist_sq ~= nil and deck_dist_sq ~= nil then
                cand_dist_sq = math.min(dist_sq, deck_dist_sq)
              elseif in_anchor and dist_sq ~= nil then
                cand_dist_sq = dist_sq
              elseif deck_dist_sq ~= nil then
                cand_dist_sq = deck_dist_sq
              end
            end
          end
        elseif dist_sq ~= nil and dist_sq <= radius * radius then
          cand_dist_sq = dist_sq
        end
        if cand_dist_sq ~= nil then
          local cand = {
            source = "facility", id = entry.name, kind = entry.kind, dist_sq = cand_dist_sq, rank = entry.rank,
          }
          if candidate_better(cand, best) then best = cand end
        end
      end
    end
  end

  for source_key, list in pairs(self.dynamic_sources) do
    for _, entry in ipairs(list) do
      local dist_sq = entry.use_xyz
        and ViewUtil.distance_sq_xyz(position, entry.position)
        or ViewUtil.distance_sq_xz(position, entry.position)
      if dist_sq ~= nil and dist_sq <= entry.radius * entry.radius then
        local cand = { source = source_key, id = entry.id, kind = entry.kind, dist_sq = dist_sq, rank = entry.rank }
        if candidate_better(cand, best) then best = cand end
      end
    end
  end

  if best.source == nil or best.id == nil or best.kind == nil then return nil end
  return {
    source = best.source,
    id = best.id,
    kind = best.kind,
    dist_sq = best.dist_sq,
    rank = best.rank,
  }
end

--- 在全图 5 类交互设施（及已注册动态交互）中选出距离当前角色最近的唯一静态设施锚点名。
--- 若当前唯一胜者是动态交互（如抢救/掉落物），则返回 nil，让静态设施退让。
---@param position any
---@param character any
---@param snapshot? table
---@return string|nil
function ArbiterBehavior.nearest_anchor(self, position, character, snapshot)
  local snap = self:resolve_snapshot(snapshot)
  if position == nil or not snap or type(snap.AnchorPositions) ~= "table" then
    return nil
  end
  local winner = self:nearest_candidate(position, character, snap)
  if winner ~= nil and winner.source == "facility" then
    return winner.id
  end
  return nil
end

--- 判断目标静态锚点是否拥有当前跨设施互斥提示权；未就绪、名称非法或导出表缺锚点一律拒绝。
---@param position any
---@param character any
---@param anchor_name string|nil
---@param snapshot? table
---@return boolean
function ArbiterBehavior.is_exclusive(self, position, character, anchor_name, snapshot)
  if type(anchor_name) ~= "string" or anchor_name == "" then
    return false
  end
  local snap = self:resolve_snapshot(snapshot)
  local positions = snap and snap.AnchorPositions
  if type(positions) ~= "table" or positions[anchor_name] == nil then
    return false
  end
  return self:nearest_anchor(position, character, snap) == anchor_name
end

--- 判断目标动态交互候选是否拥有当前唯一世界交互气泡提示权。
---@param source_key string
---@param id string|nil
---@param position any
---@param character any
---@param snapshot? table
---@return boolean
function ArbiterBehavior.is_winner(self, source_key, id, position, character, snapshot)
  if type(source_key) ~= "string" or source_key == "" or type(id) ~= "string" or id == "" then
    return false
  end
  local winner = self:nearest_candidate(position, character, snapshot)
  return winner ~= nil and winner.source == source_key and winner.id == id
end

--- 构造挂载作用域隔离的交互提示仲裁器实例。
---@param scope table|nil Spoke scope（非空时随 scope:on_cleanup 自动清空缓存与动态源）
---@param opts table|nil { snapshot? }
---@return InteractPromptArbiterInstance
function InteractPromptArbiter.new(scope, opts)
  opts = type(opts) == "table" and opts or {}
  ---@type InteractPromptArbiterInstance
  local self = ViewUtil.merge_methods({
    current_snapshot = opts.snapshot,
    cached_facilities = nil,
    cached_facilities_snapshot = nil,
    cached_ferry_plans = nil,
    cached_ferry_plans_snapshot = nil,
    ferry_phases = {},
    dynamic_sources = {},
    dynamic_revision = State.new("InteractPromptArbiter.dynamic_revision", 0),
  }, ArbiterBehavior)
  if type(scope) == "table" and type(scope.on_cleanup) == "function" then
    scope:on_cleanup(function()
      self.dynamic_sources = {}
      self.ferry_phases = {}
      self.cached_facilities = nil
      self.cached_facilities_snapshot = nil
      self.cached_ferry_plans = nil
      self.cached_ferry_plans_snapshot = nil
      self.current_snapshot = nil
      self.dynamic_revision:set(0)
    end)
  end
  return self
end

return InteractPromptArbiter
