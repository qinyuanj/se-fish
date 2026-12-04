-- #135 虾池真实试玩探针：只走公开请求与正常装备攻击，不加金币/库存、不改血量/时间/坐标。
-- 试玩就绪后：editor-cli exec -p server --file <本文件绝对路径> --json。
-- 持续输出每招、伤害前后血量和收招；需玩家正常钓出鱼并放到岸上，再站到目标鱼攻击距离内。
-- 若已拥有信物，在本区钓鱼佬旁选中信物后重跑会执行Feed；摆渡使用正常board请求。
local cfg = require('common.rules.game_cfg')
local pd = require('server.host.player_data_host')
local ServerRuntime = require('server.runtime.server_runtime')
local runtime = ServerRuntime.current()
local units = (runtime and runtime.fish_host) or require('server.gameplay.fish.fish_tree')
local life = runtime and runtime.life
local ferry = runtime and runtime:get_world() and runtime:get_world().ferry
local function equippedWeapon(d)
    if not d then return nil end
    local held = d.extra and d.extra.inventory and d.extra.inventory.selection
        and d.extra.inventory.selection.held
    if type(held) == 'table' and held.kind == 'weapon' and d:weapon_count(held.id) > 0 then
        return held.id
    end
    local selected = d.data and d.data.selected_weapon
    if selected and d:weapon_count(selected) > 0 then return selected end
    return nil
end
local world, task = game:GetService('World'), game:GetService('Task')
local player = game:GetService('Players'):GetPlayers()[1]
if not player then print('SHRIMP135 ABORT 没有玩家') return end
local data = pd:get_data_inst(player)
if not data then print('SHRIMP135 ABORT 存档未就绪') return end
_G.Shrimp135 = _G.Shrimp135 or { token = 0, seq = 135000 }
local rt = _G.Shrimp135
rt.token, rt.seq = rt.token + 1, rt.seq + 1
local token = rt.token
local tag = 'S135-' .. tostring(math.floor(world:GetServerTime()))
local function log(...) print('SHRIMP135', tag, ...) end
local function ledger()
    log('库存', 'coin=' .. tostring(data.data.FishCoin), 'zone=' .. tostring(data.data.Zone),
        'tail=' .. data:item_count('item31'), 'pearl=' .. data:item_count('item121'),
        'tendon=' .. data:item_count('item32'), 'ticket=' .. data:item_count('item147'),
        'weapon=' .. tostring(equippedWeapon(data)))
end
ledger()
local snap = data:get_item_bar_snapshot()
local slot = snap.selectedSlot and snap.slots[snap.selectedSlot]
if slot and (slot.itemId == 'item31' or slot.itemId == 'item32') then
    log('兑换请求', slot.itemId)
    local runtime = ServerRuntime.current and ServerRuntime.current()
    if runtime then runtime:dispatch_interact(player, { target = 'fisherman', action = 'Feed', seq = rt.seq }) end
end
-- 外部选择rt.routeId后可重跑：日志记录实际航线与扣款，不默认移动玩家。
if rt.route_id then
    ferry:handle(player, { action = 'Board', route_id = rt.route_id, seq = rt.seq + 1 })
    log('摆渡请求', rt.route_id)
    rt.route_id = nil
end
local last = {}
task:Spawn(function()
    local untilAt = world:GetServerTime() + 75
    while rt.token == token and world:GetServerTime() < untilAt do
        for id, fish in pairs(units.Fish) do
            if fish.fish_id == 'fish15Elite' or fish.fish_id == 'fish16Boss' then
                local move = fish.Move and fish.Move.Name or '-'
                local state = fish.State .. ':' .. move
                if last[id] ~= state then
                    log('招式', id, fish.fish_id, state, 'health=' .. tostring(fish.carrier.Health),
                        'wake=' .. tostring(fish.wake_at), 'flee=' .. tostring(fish.flee_at))
                    last[id] = state
                end
                local p, cp = fish.carrier.body.Position, player.Character and player.Character.Position
                local weaponId = equippedWeapon(data)
                local weapon = cfg.Ability.MeleeWeapons[weaponId]
                -- 自然购买的金币近战武器才计正常击杀；探针不装备或赠送武器。
                if weapon and p and cp and (p.x-cp.x)^2 + (p.z-cp.z)^2 <= weapon.Range^2 then
                    local before = fish.carrier.Health
                    local ok = life and life:weapon_action(player, { action = 'attack' }) or false
                    if ok then log('正常攻击', fish.fish_id, weaponId, 'before=' .. tostring(before)) end
                end
            end
        end
        for id in pairs(last) do
            if not units.Fish[id] then log('鱼已移除', id); last[id] = nil; ledger() end
        end
        log('玩家血量', player.Character and player.Character.Controller.Health)
        task:Wait(0.5)
    end
    ledger()
    log('观察结束')
end)
