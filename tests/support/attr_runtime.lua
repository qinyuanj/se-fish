-- 离线属性边界：驱动真实 BodyProjection + AttrModel + BodyScale + 官方包 attr_rule.api（仅测试夹具），引擎单位与 World 为替身。
local Model = require('common.rules.attr_model')
local BodyScale = require('common.rules.body_scale')
local GameCfg = require('common.rules.game_cfg')
local Number = require('common.rules.number')

local COMPONENT_NAMES = { 'Base', 'BaseExtra', 'Ratio', 'Bonus' }

local function validate_attr_config(attr_api, key)
    if type(attr_api) ~= 'table' or type(attr_api.Funcs) ~= 'table' then
        return false, 'attr-api-invalid'
    end
    local get_cfg = attr_api.Funcs.GetAttrConfig
    if type(get_cfg) == 'function' then
        local ok, config = pcall(get_cfg, key)
        if not ok then return false, 'get-attr-config-failed:' .. tostring(config) end
        if config and (config.Min ~= nil or config.Max ~= nil) then
            return false, '业务属性键不允许地图钳制配置: ' .. tostring(key)
        end
    end
    return true, nil
end

local function project_attr_components(attr_api, character, key, components)
    if character == nil then return false, 'no-character' end
    if type(components) ~= 'table' then return false, 'invalid-components:' .. tostring(key) end
    local cfg_ok, cfg_err = validate_attr_config(attr_api, key)
    if not cfg_ok then return false, cfg_err or 'invalid-attr-config' end
    local comp_types = attr_api.Enums and attr_api.Enums.AttrComponentType
    if type(comp_types) ~= 'table' then return false, 'attr-component-enum-missing' end
    local funcs = attr_api.Funcs
    for _, name in ipairs(COMPONENT_NAMES) do
        local ok_call, ok_set, err = pcall(funcs.SetAttrComponent, character, key, comp_types[name], components[name])
        if not ok_call then return false, tostring(ok_set) end
        if not ok_set then return false, tostring(err) end
    end
    local ok_get, value = pcall(funcs.GetAttr, character, key)
    if not ok_get then return false, tostring(value) end
    return true, value
end

local function write_walk_speed(character, speed)
    if type(character) ~= 'table' or type(character.Controller) ~= 'table' then return false, 'no-controller' end
    local clamped = Number.is_finite_number(speed) and math.max(0, speed) or 0
    local ok, err = pcall(function() character.Controller.WalkSpeed = clamped end)
    if not ok then return false, tostring(err) end
    return true, nil
end

local M = {}

function M.new(playerData, multiplier, opts)
    opts = type(opts) == 'table' and opts or {}
    local cache, all, prepared = {}, {}, {}
    local function prepare(unit, prefab)
        unit.attrs = unit.attrs or {}
        unit.GetAttribute = unit.GetAttribute or function(self, k) return self.attrs[k] end
        unit.SetAttribute = unit.SetAttribute or function(self, k, v) self.attrs[k] = v end
        if not prepared[unit] then
            prepared[unit] = true
            local original = unit.GetChildren
            unit.GetChildren = function(self)
                local children, seen = {}, {}
                for _, child in ipairs(original and original(self) or {}) do
                    children[#children + 1], seen[child] = child, true
                end
                for _, child in ipairs(all) do
                    if child.Parent == self and not seen[child] then children[#children + 1] = child end
                end
                return children
            end
        end
        unit.IsA = unit.IsA or function() return true end
        unit.FindFirstChildOfClass = unit.FindFirstChildOfClass or function(_, kind)
            if prefab and kind == 'PresetLink' then return { GetAttribute = function() return prefab end } end
        end
        unit.Destroy = unit.Destroy or function(self) self.Parent = nil self.destroyed = true end
        return unit
    end
    local world = { CreateAsset = function()
        local unit = prepare({}, 'AttrUnit')
        all[#all + 1] = unit
        return { unit }
    end }
    local env = setmetatable({
        game = { GetService = function() return world end },
        Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    }, { __index = _G })
    env.require = function(name)
        if cache[name] then return cache[name] end
        cache[name] = assert(loadfile(name:gsub('%.', '/') .. '.lua', 't', env))()
        return cache[name]
    end

    local attrAPI = env.require('server.packages.attr_rule.api')
    local BodyProjection = env.require('server.host.body_projection')
    local logFn = opts.log or print

    local mgr = {
        AttrAPI = attrAPI,
        States = {},
        player_data = playerData,
        move_multiplier_provider = multiplier,
    }

    function mgr:state(player)
        if player and player.Character then prepare(player.Character) end
        local state = self.States[player.UserId]
        if not state then
            state = { player = player }
            self.States[player.UserId] = state
        end
        if state.character ~= player.Character then
            if state.unit and state.owned then state.unit:Destroy() end
            state.character, state.unit, state.baseSpeed = player.Character, nil, nil
            state.owned = false
        end
        return state
    end

    function mgr:capture_base_speed(player)
        local state = self:state(player)
        if state.baseSpeed then return end
        local controller = state.character and state.character.Controller
        local speed = controller and controller.WalkSpeed
        state.baseSpeed = type(speed) == 'number' and speed > 0 and speed < math.huge and speed or GameCfg.Ability.MoveSpeed.Base
    end

    function mgr:input(player)
        self:capture_base_speed(player)
        local data = self.player_data and self.player_data:get_data_inst(player)
        local mult = self.move_multiplier_provider and self.move_multiplier_provider(player) or 1
        return {
            bodyPotions = data and data:potion_count(GameCfg.Ability.BodyScale.PotionItem) or 0,
            speedPotions = data and data:potion_count(GameCfg.Ability.SpeedPotion.Item) or 0,
            baseSpeed = self:state(player).baseSpeed,
            moveMultiplier = mult,
        }
    end

    function mgr:project(player, key, components)
        local state = self:state(player)
        if not state.character then return false, 'no-character' end
        local cfgOk, cfgErr = validate_attr_config(self.AttrAPI, key)
        if not cfgOk then return false, cfgErr end
        if not state.unit then
            local okEx, existing = pcall(self.AttrAPI.Funcs.GetAttrUnit, state.character) -- 兼容测试注入 GetChildren 故障
            if not okEx then return false, tostring(existing) end
            local okEn, unit, err = pcall(self.AttrAPI.Funcs.EnsureAttrUnit, state.character) -- 兼容测试注入创建故障
            if not okEn or not unit then return false, tostring(okEn and err or unit) end
            state.unit, state.owned = unit, existing == nil
        end
        return project_attr_components(self.AttrAPI, state.character, key, components)
    end

    function mgr:plan(player)
        return Model.plan(self:input(player))
    end

    function mgr:body_plan(player)
        local plan = self:plan(player)
        local ok, scale = self:project(player, 'PlayerBodyScale', plan.attributes.PlayerBodyScale)
        if not ok then return nil, scale end
        plan.body.Scale = BodyScale.sanitize(scale)
        return plan.body
    end

    function mgr:max_health(player)
        local plan = self:plan(player)
        local ok, value = self:project(player, 'PlayerMaxHealth', plan.attributes.PlayerMaxHealth)
        if not ok then error('[AttrLeaf] 血量上限投影失败: ' .. tostring(value)) end
        return math.max(1, math.min(GameCfg.Ability.BodyScale.HealthMax, value))
    end

    function mgr:refresh_move_speed(player)
        local plan = self:plan(player)
        local ok, speed = self:project(player, 'PlayerWalkSpeed', plan.attributes.PlayerWalkSpeed)
        if not ok then
            self:state(player).pending_speed = true
            return false, speed
        end
        local okWrite, err = write_walk_speed(player.Character, speed)
        if not okWrite then
            self:state(player).pending_speed = true
            logFn('[BodyProjection] 移速写入失败', player.UserId, tostring(err))
            return false, tostring(err)
        end
        self:state(player).pending_speed = nil
        return true
    end

    function mgr:apply_body_scale(player)
        local plan, err = self:body_plan(player)
        if not plan then return { Ok = false, Error = err } end
        local ok, derivedOrErr = BodyProjection.apply_body_presentation(player.Character, plan.Scale, plan.capped)
        if not ok then logFn('[BodyProjection] 体型写入失败', player.UserId, tostring(derivedOrErr)) end
        return {
            Ok = ok,
            Error = not ok and tostring(derivedOrErr) or nil,
            Scale = plan.Scale,
            Health = self:max_health(player),
            capped = plan.capped,
            derived = ok and derivedOrErr or BodyScale.derive(plan.Scale),
        }
    end

    function mgr:apply_growth(player)
        local applied = self:apply_body_scale(player)
        local errors = {}
        if not applied.Ok then errors[#errors + 1] = tostring(applied.Error) end
        if self.Vitals and (not self.Vitals.get_state or self.Vitals:get_state(player)) then
            local called, ok, err = pcall(self.Vitals.refresh_max_health, self.Vitals, player) -- 隔离测试替身 Vitals 异常
            if not called or not ok then errors[#errors + 1] = 'MaxHealth:' .. tostring(called and err or ok) end
        end
        local ok, err = self:refresh_move_speed(player)
        if not ok then errors[#errors + 1] = tostring(err) end
        applied.Ok = #errors == 0
        if not applied.Ok then
            applied.Error = table.concat(errors, '; ')
            self:state(player).pending = true
        else
            self:state(player).pending = nil
        end
        return applied
    end

    function mgr:project_hunger(player, value)
        local ok, result = self:project(player, 'PlayerHunger', Model.plan({ hunger = value }).attributes.PlayerHunger)
        if not ok then return false, result end
        return true, math.max(0, math.min(GameCfg.Vitals.MaxHunger, math.floor(result)))
    end

    function mgr:weapon_damage_scale(player, kind)
        if kind ~= 'melee' and kind ~= 'ranged' and kind ~= 'explosive' then return 1 end
        local data = self.player_data and self.player_data:get_data_inst(player)
        local components = Model.weapon_components(kind, data and data:shop_upgrade_level(kind) or 0)
        local ok, result = self:project(player, 'PlayerWeaponDamage_' .. kind, components)
        if not ok then error('[AttrLeaf] 武器属性投影失败: ' .. tostring(result)) end
        return result
    end

    function mgr:refresh_after_revive(player)
        local ok, result = pcall(self.apply_growth, self, player) -- 兼容复活时角色未就绪
        if not ok or not result.Ok then
            self:state(player).pending = true
            logFn('[AttrLeaf] 复活属性待重试', player.UserId, tostring(ok and result.Error or result))
            return false
        end
        return true
    end

    function mgr:on_player_added(player)
        local ok, err = pcall(self.apply_growth, self, player) -- 兼容入图时角色未就绪
        if not ok or not err.Ok then
            logFn('[AttrLeaf] 初始化待重试', player.UserId, tostring(ok and err.Error or err))
            self:state(player).pending = true
        end
    end

    function mgr:on_player_removing(player)
        local state = self.States[player.UserId]
        if not state then return end
        if state.unit and state.owned then state.unit:Destroy() end
        self.States[player.UserId] = nil
    end

    function mgr:update()
        for _, state in pairs(self.States) do
            if state.pending then
                local ok, result = pcall(self.apply_growth, self, state.player) -- 隔离重试异常，仅在错误变化时记录
                if ok and type(result) == 'table' and result.Ok then
                    state.pending, state.lastError = nil, nil
                else
                    local reason = tostring(ok and type(result) == 'table' and result.Error or result)
                    if state.lastError ~= reason then
                        logFn('[AttrLeaf] 属性重试失败', state.player.UserId, reason)
                        state.lastError = reason
                    end
                end
            elseif state.pending_speed then
                self:refresh_move_speed(state.player)
            end
        end
    end

    function mgr:start() end
    return mgr, world, all
end

return M
