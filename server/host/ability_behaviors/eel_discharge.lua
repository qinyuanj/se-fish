-- 电鳗范围放电行为（纯 Lua 回调形态，不再依赖 AnchorStart / BindableEvent）。
local Number = require("common.rules.number")

---@class EelDischargeModule
---@field services { Vitals?: any, FishCarrier?: any }
local M = { services = {} }

function M.discharge(owner, radius, damage, hit)
    local Vitals = assert(M.services.Vitals, "[EelDischarge] 缺少 Vitals 注入")
    local FishCarrier = assert(M.services.FishCarrier, "[EelDischarge] 缺少 FishCarrier 注入")
    if not owner or not owner.Position then return 0 end
    if not Number.is_finite_number(radius) or radius <= 0 then return 0 end
    if not Number.is_finite_number(damage) or damage <= 0 then return 0 end
    hit = hit or Vitals:new_hit(FishCarrier:resolve_carrier(owner) or owner, "fishAttack")
    local position = owner.Position
    local hits = 0
    local players = game:GetService("Players") ---@cast players Players?
    local player_list = players and players:GetPlayers() or {}
    for _, player in ipairs(player_list) do
        local character = player.Character
        local controller = character and character.Controller
        if controller and controller.Health > 0 then
            local pos = character.Position
            local dx, dy, dz = pos.x - position.x, pos.y - position.y, pos.z - position.z
            if dx * dx + dy * dy + dz * dz <= radius * radius then
                if Vitals:apply_hit(hit, player, damage) then
                    hits = hits + 1
                    print("[EelDischarge] 命中", player.UserId, damage, "health=" .. tostring(controller.Health))
                end
            end
        end
    end
    return hits
end

function M.start(owner, params, services)
    if services then M.services = services end
    if not owner or not owner.Controller or owner.Controller.Health <= 0 then return nil end
    local radius = params and (params.radius or params.DischargeRadius)
    local damage = params and (params.damage or params.DischargeDamage)
    M.discharge(owner, radius, damage)
    return nil
end

return M
