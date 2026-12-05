local EarlyZones = require('common.cfg.boss_moves.early_zones')
local LateZones = require('common.cfg.boss_moves.late_zones')

local M = {}

M.Rows = {}
for _, chunk in ipairs({ EarlyZones, LateZones }) do
    for _, row in ipairs(chunk) do
        M.Rows[#M.Rows + 1] = row
    end
end

M.Phases = {
    godzilla = {
        Name = '哥斯拉',
        NormalName = '常态（陆上）',
        Thresholds = {
            { Percent = 60, Phase = 'water', PhaseName = '入水（切换沧龙式咬击）',
              Move = 'bite', BiteDamage = 1000 },
            { Percent = 20, Phase = 'enraged', PhaseName = '狂暴（重新上岸，伤害 +50%，吐息每 10 秒）',
              DamageBonusPercent = 50, BreathIntervalSec = 10 },
        },
        AttackSets = {
            normal = { 'claw', 'tail', 'breath', 'stomp' },
            water = { 'bite' },
            enraged = { 'claw', 'tail', 'breath', 'stomp' },
        },
    },
}

M.Index = {}
for _, row in ipairs(M.Rows) do
    local fish = M.Index[row.Fish]
    if not fish then
        fish = {}
        M.Index[row.Fish] = fish
    end
    assert(fish[row.Move] == nil, 'common/cfg/boss_moves.lua: 重复的一招一行 ' .. row.Fish .. '.' .. row.Move)
    fish[row.Move] = row
end

for fishKey, boss in pairs(M.Phases) do
    for _, set in pairs(boss.AttackSets) do
        for _, move in ipairs(set) do
            assert(M.Index[fishKey] and M.Index[fishKey][move] ~= nil,
                'common/cfg/boss_moves.lua: 阶段表引用了表外招式 ' .. fishKey .. '.' .. move)
        end
    end
    for _, threshold in ipairs(boss.Thresholds) do
        if threshold.Move then
            assert(M.Index[fishKey] and M.Index[fishKey][threshold.Move] ~= nil,
                'common/cfg/boss_moves.lua: 阶段阈值引用了表外招式 ' .. fishKey .. '.' .. threshold.Move)
        end
    end
end

---取一行；鱼键或招式不存在时返回 nil（调用方负责退化）。
function M.get(fishKey, move)
    local fish = M.Index[fishKey]
    return fish and fish[move] or nil
end

function M.key_of(species, fishId)
    local combat = species and species.Combat
    if combat and M.Index[combat] then return combat end
    return fishId
end

---某只鱼的全部招式行，按书写顺序（= AttackSets 的确定性顺序）。
function M.for_fish(fishKey)
    local rows = {}
    for _, row in ipairs(M.Rows) do
        if row.Fish == fishKey then rows[#rows + 1] = row end
    end
    return rows
end

function M.attack_table(fishKey)
    local attacks = {}
    for _, row in ipairs(M.for_fish(fishKey)) do
        local attack = { Range = row.Range }
        if type(row.Schedule.Sec) == 'number' then attack.IntervalSec = row.Schedule.Sec end
        if row.Damage.Kind == 'flat' or row.Damage.Kind == 'contact' then
            attack.Damage = row.Damage.Value
        elseif row.Damage.Kind == 'lethal' then
            attack.OneShot = true
        end
        if row.Warning.Kind ~= 'none' then
            if row.Warning.WindupSec and row.Warning.WindupSec > 0 then attack.WindupSec = row.Warning.WindupSec end
            if row.Warning.Width then attack.Width = row.Warning.Width end
        end
        attacks[row.Move] = attack
    end
    return attacks
end

function M.warning_of(fishKey, move)
    local row = M.get(fishKey, move)
    if not row then return nil end
    return { Kind = row.Warning.Kind, Shape = row.Warning.Kind,
        WindupSec = row.Warning.WindupSec, Width = row.Warning.Width,
        Notice = row.Warning.Notice, Range = row.Range }
end

local COMBAT_FIELDS = {
    ['dragon.rain'] = { RainRadius = 'Range', RainDamage = 'Damage', RainSec = 'DurationSec' },
    ['dragon.dive'] = { DiveRadius = 'Range', DiveDamage = 'Damage', StunSec = 'StunSec' },
    ['swordfish.jump'] = { JumpRadius = 'Range', JumpDamage = 'Damage', JumpIntervalSec = 'Sec', JumpDistance = 'Distance' },
    ['shark.jump'] = { JumpRadius = 'Range', JumpDamage = 'Damage', JumpIntervalSec = 'Sec', JumpDistance = 'Distance' },
    ['walrus.charge'] = { ChargeDamage = 'Damage', ChargeSec = 'Sec', ChargeDistance = 'Distance' },
    ['orca.roar'] = { RoarDamage = 'Damage', RoarSec = 'Sec', RoarRange = 'Range' },
    ['orca.tail'] = { TailRadius = 'Range', TailDamage = 'Damage', TailSec = 'Sec' },
    ['orca.jump'] = { JumpRadius = 'Range', JumpDamage = 'Damage', JumpIntervalSec = 'Sec', JumpDistance = 'Distance' },
    ['fish47Elite.dive'] = { DiveRadius = 'Range', DiveDamage = 'Damage', DiveIntervalSec = 'Sec' },
    ['fish48Boss.throw'] = { ThrowRadius = 'Range', ThrowDamage = 'Damage', ThrowIntervalSec = 'Sec' },
    ['fish48Boss.dive'] = { DiveRadius = 'Range', DiveDamage = 'Damage', DiveIntervalSec = 'Sec' },
}

local COLUMN_READERS = {
    Range = function(row) return row.Range end,
    Damage = function(row) return row.Damage.Value end,
    Sec = function(row) return row.Schedule.Sec end,
    DurationSec = function(row) return row.Schedule.DurationSec end,
    Distance = function(row) return row.Schedule.Distance end,
    StunSec = function(row) return row.Schedule.StunSec end,
}

function M.combat_params(params, fishKey)
    local out = {}
    for key, value in pairs(params or {}) do out[key] = value end
    for _, row in ipairs(M.Rows) do
        local fields = row.Fish == fishKey and COMBAT_FIELDS[row.Fish .. '.' .. row.Move] or nil
        if fields then
            for target, source in pairs(fields) do
                local reader = COLUMN_READERS[source]
                local value = reader and reader(row) or nil
                if value ~= nil then out[target] = value end
            end
        end
    end
    return out
end

return M
