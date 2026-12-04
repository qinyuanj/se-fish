-- EUI 坐标：左下原点、Y 向上；矩形中心为 {x,y}，尺寸为 {w,h}。
local GameCfg = require('common.rules.game_cfg')

local MainHudLayout = {}

local DESIGN_W, DESIGN_H = 1920, 1238
local SAFE, GAP, PAD = 16, 12, 12

-- 引擎控件占位实测（#173）
---@type { name: string, anchor: string, l: number, r: number, b: number, t: number }[]
local ENGINE_RESERVED = {
    { name = 'SystemButtons', anchor = 'top-left', l = 49, r = 393, b = 1057, t = 1161 },
    { name = 'WarningKey', anchor = 'top-right', l = 1817, r = 1873, b = 1108, t = 1164 },
    { name = 'Joystick', anchor = 'bottom-left', l = 227, r = 372, b = 191, t = 336 },
    { name = 'Jump', anchor = 'bottom-right', l = 1543, r = 1807, b = 164, t = 429 },
    { name = 'Roll', anchor = 'bottom-right', l = 1353, r = 1493, b = 191, t = 330 },
    { name = 'SkillKey', anchor = 'bottom-right', l = 1458, r = 1597, b = 26, t = 166 },
    { name = 'Avatar', anchor = 'bottom-right', l = 1710, r = 1920, b = 0, t = 140 },
    { name = 'Version', anchor = 'bottom-left', l = 14, r = 710, b = 15, t = 45 },
}
local JOYSTICK_ZONE_EXTRA = 28

local function rect(x, y, w, h)
    return { x = x, y = y, w = w, h = h }
end

local function fromEdges(left, right, bottom, top)
    return rect((left + right) / 2, (bottom + top) / 2, right - left, top - bottom)
end

local function edgesOf(r)
    return r.x - r.w / 2, r.x + r.w / 2, r.y - r.h / 2, r.y + r.h / 2
end

local function floor4(v) return math.floor(v / 4) * 4 end
local function ceil4(v) return math.ceil(v / 4) * 4 end

local function bounds(controls, pad)
    local l, r, b, t
    for _, c in pairs(controls) do
        local cl, cr, cb, ct = edgesOf(c)
        l, r, b, t = math.min(l or cl, cl), math.max(r or cr, cr), math.min(b or cb, cb), math.max(t or ct, ct)
    end
    if not l or not r or not b or not t then return nil end
    return fromEdges(l - pad, r + pad, b - pad, t + pad)
end

local BAR_W, BAR_H = 180, 40
local COIN_ICON, COIN_LABEL_W, COIN_LABEL_H = 40, 120, 40
local MENU_W, MENU_H = 128, 52
local MENU_DRAWER_W, MENU_ITEM_H, MENU_ITEM_GAP, MENU_PAD = 224, 48, 8, 16
local QUEST_W, QUEST_TOGGLE_H, QUEST_PANEL_H = 360, 48, 112
local LOOT_FEED_W, LOOT_FEED_MAX_H, LOOT_FEED_MIN_H = QUEST_W, 168, 48
local CELL, SLOT_STEP, GROUP_GAP = 80, 84, 12
local BACKPACK_W, ATTACK = 128, 176
local ACTION_W, ACTION_H = 176, 64
local RELOAD_W, RELOAD_H, AMMO_H = 112, 56, 40
local BACKPACK_PANEL_W, BACKPACK_PANEL_H = 864, 692
local POPUP_STEP = 88
local CENTER_HALF_W, CENTER_HALF_H_RATIO = 280, 0.18

function MainHudLayout.compute(input)
    local opts = type(input) == 'table' and input or {}
    local W = type(opts.width) == 'number' and opts.width or DESIGN_W
    local H = type(opts.height) == 'number' and opts.height or 1080
    local itemsCfg = GameCfg.Items
    local rawSlots = type(opts.itemBarSlots) == 'number' and math.floor(opts.itemBarSlots) or itemsCfg.InitialItemBarSlots
    local slots = math.max(itemsCfg.InitialItemBarSlots, math.min(itemsCfg.ItemBarSlots, rawSlots))

    local reserved, zone = {}, {}
    for _, spec in ipairs(ENGINE_RESERVED) do
        local l, r, b, t = spec.l, spec.r, spec.b, spec.t
        if spec.anchor:find('top', 1, true) then b, t = b - DESIGN_H + H, t - DESIGN_H + H end
        if spec.anchor:find('right', 1, true) then l, r = l - DESIGN_W + W, r - DESIGN_W + W end
        local rr = fromEdges(l - PAD, r + PAD, b - PAD, t + PAD)
        reserved[#reserved + 1] = { name = spec.name, rect = rr }
        zone[spec.name] = rr
    end
    local stick = zone.Joystick or error("missing Joystick reserved zone")
    local stickZone = rect(stick.x, stick.y, stick.w + 2 * JOYSTICK_ZONE_EXTRA, stick.h + 2 * JOYSTICK_ZONE_EXTRA)
    reserved[#reserved + 1] = { name = 'JoystickZone', rect = stickZone }
    local function left(r) return (edgesOf(r)) end
    local function right(r) local _, x = edgesOf(r) return x end
    local function bottom(r) local _, _, y = edgesOf(r) return y end
    local function top(r) local _, _, _, y = edgesOf(r) return y end

    local statusTop = floor4(bottom(zone.SystemButtons) - GAP)
    local barCenterY = statusTop - BAR_H / 2
    local x0 = SAFE + 8
    local status = { HealthBar = rect(x0 + BAR_W / 2, barCenterY, BAR_W, BAR_H) }
    status.HungerBar = rect(right(status.HealthBar) + GAP + BAR_W / 2, barCenterY, BAR_W, BAR_H)
    local coinX = right(status.HungerBar) + GAP + COIN_ICON / 2
    status.coin_icon = rect(coinX, barCenterY, COIN_ICON, COIN_ICON)
    status.coin_label = rect(coinX + COIN_ICON / 2 + 8 + COIN_LABEL_W / 2, barCenterY, COIN_LABEL_W, COIN_LABEL_H)

    local entryY = floor4(bottom(zone.WarningKey) - GAP - MENU_H / 2)
    local entryRight = floor4(left(zone.WarningKey) - GAP)
    local entries = { MenuEntry = rect(entryRight - MENU_W / 2, entryY, MENU_W, MENU_H) }

    local hintTop = floor4(H - SAFE - 4)
    local hints = { hint_primary = rect(W / 2, hintTop - 28, 520, 56) }
    hints.hint_secondary = rect(W / 2, bottom(hints.hint_primary) - 8 - 24, 520, 48)
    hints.hint_transient = rect(W / 2, bottom(hints.hint_secondary) - 8 - 28, 720, 56)

    local lootBottom = ceil4(top(stickZone) + GAP)
    local questLeft = SAFE + 4
    local compact_left = (floor4(barCenterY - BAR_H / 2 - GAP - 4) - QUEST_TOGGLE_H - 8 - QUEST_PANEL_H - GAP - lootBottom) < 116
    local questTop = floor4(barCenterY - BAR_H / 2 - (compact_left and 8 or (GAP + 4)))
    local questToggleH = compact_left and 40 or QUEST_TOGGLE_H
    local questPanelH = compact_left and 76 or QUEST_PANEL_H
    local questPanelGap = compact_left and 4 or 8
    local quest = {
        quest_toggle = rect(questLeft + QUEST_W / 2, questTop - questToggleH / 2, QUEST_W, questToggleH),
    }
    quest.quest_panel = rect(questLeft + QUEST_W / 2, bottom(quest.quest_toggle) - questPanelGap - questPanelH / 2, QUEST_W, questPanelH)
    local questBounds = bounds(quest, 4)

    local lootMaxTop = floor4(bottom(quest.quest_panel) - (compact_left and 8 or GAP))
    local lootH = math.max(LOOT_FEED_MIN_H, math.min(LOOT_FEED_MAX_H, floor4(lootMaxTop - lootBottom)))
    local lootFeed = {
        loot_feed = rect(questLeft + LOOT_FEED_W / 2, lootBottom + lootH / 2, LOOT_FEED_W, lootH),
    }

    local bandLeft, bandRight = ceil4(right(stickZone) + GAP), floor4(left(zone.SkillKey) - GAP)
    local barY = ceil4(top(zone.Version) + GAP + 8 + CELL / 2)
    local slotsW = CELL + SLOT_STEP * (slots - 1)
    local total = CELL + GROUP_GAP + slotsW + GROUP_GAP + BACKPACK_W + GROUP_GAP + CELL
    local barLeft = floor4(math.max(bandLeft, math.min(bandRight - total, W / 2 - total / 2)))
    local equip = { WeaponBar = rect(barLeft + CELL / 2, barY, CELL, CELL) }
    local itemBar = {}
    local firstSlot = right(equip.WeaponBar) + GROUP_GAP + CELL / 2
    for i = 1, slots do
        local r = rect(firstSlot + (i - 1) * SLOT_STEP, barY, CELL, CELL)
        itemBar[i] = r
        equip['ItemBarSlot' .. i] = r
    end
    equip.backpack_button = rect(right(itemBar[slots]) + GROUP_GAP + BACKPACK_W / 2, barY, BACKPACK_W, CELL)
    equip.BaitBar = rect(right(equip.backpack_button) + GROUP_GAP + CELL / 2, barY, CELL, CELL)
    local equipBounds = fromEdges(bandLeft, bandRight, barY - CELL / 2 - 8, barY + CELL / 2 + 8)

    local actionBase = ceil4(top(zone.Jump) + GAP)
    local action = { attack_control = rect(W - 228, actionBase + ATTACK / 2, ATTACK, ATTACK) }
    action.item_action = rect(left(action.attack_control) - GAP - ACTION_W / 2, action.attack_control.y, ACTION_W, ACTION_H)
    action.discard = rect(action.attack_control.x, top(action.attack_control) + GAP + ACTION_H / 2, ACTION_W, ACTION_H)
    action.reload_button = rect(right(action.attack_control) + GAP + RELOAD_W / 2, action.attack_control.y, RELOAD_W, RELOAD_H)
    action.ammo_label = rect(action.reload_button.x, top(action.reload_button) + GAP + AMMO_H / 2, RELOAD_W, AMMO_H)
    if opts.reeling then
        action.reel_close = rect(action.item_action.x, top(action.item_action) + GAP + ACTION_H / 2, ACTION_W, ACTION_H)
    end
    if bottom(entries.MenuEntry) < top(action.discard) + GAP then
        entryRight = ceil4(right(quest.quest_toggle) + 4 * GAP + MENU_DRAWER_W)
        entries.MenuEntry = rect(entryRight - MENU_W / 2, quest.quest_toggle.y, MENU_W, MENU_H)
    end

    local panelBottom = ceil4(top(equipBounds) + GAP)
    local panelY = floor4(math.max(panelBottom + BACKPACK_PANEL_H / 2, (panelBottom + H - SAFE) / 2))
    local drawerH = MENU_PAD * 2 + MENU_ITEM_H * 4 + MENU_ITEM_GAP * 3
    local drawerTop = bottom(entries.MenuEntry) - GAP

    local regions = {
        StatusTopLeft = { bounds = bounds(status, 4), controls = status },
        EntriesTopRight = { bounds = bounds(entries, 4), controls = entries },
        QuestLeft = { bounds = questBounds, controls = quest },
        LootFeedLeft = { bounds = bounds(lootFeed, 4), controls = lootFeed },
        HintTop = { bounds = bounds(hints, 4), controls = hints },
        EquipBottom = { bounds = equipBounds, controls = equip },
        ActionRight = { bounds = bounds(action, 4), controls = action },
        CenterClear = { bounds = rect(W / 2, H / 2, CENTER_HALF_W * 2, H * CENTER_HALF_H_RATIO * 2), controls = {} },
    }
    local rects = {}
    for _, region in pairs(regions) do
        for name, r in pairs(region.controls) do rects[name] = r end
    end
    return {
        regions = regions, rects = rects, ItemBarSlots = itemBar,
        panels = {
            BackpackPanel = rect(W / 2, panelY, BACKPACK_PANEL_W, BACKPACK_PANEL_H),
            MenuDrawer = rect(entryRight - MENU_DRAWER_W / 2, drawerTop - drawerH / 2, MENU_DRAWER_W, drawerH),
        },
        reserved = reserved,
        menu = { right = entryRight, top = drawerTop, width = MENU_DRAWER_W, item_h = MENU_ITEM_H, gap = MENU_ITEM_GAP, pad = MENU_PAD },
        popup = { left = bandLeft, right = floor4(left(zone.Roll) - GAP), firstY = ceil4(top(equipBounds) + GAP + CELL / 2), cell = CELL, step = POPUP_STEP },
    }
end

function MainHudLayout.from_resolution(resolution, item_bar_slots)
    return MainHudLayout.compute({ width = resolution.x, height = resolution.y, itemBarSlots = item_bar_slots })
end

function MainHudLayout.menu_items(layout, count)
    local m = layout and layout.menu
    if not m or type(count) ~= 'number' or count < 1 then return nil, {} end
    local n = math.floor(count)
    local h = m.pad * 2 + n * m.item_h + (n - 1) * m.gap
    local drawer = rect(m.right - m.width / 2, m.top - h / 2, m.width, h)
    local item_w, items = m.width - m.pad * 2, {}
    for i = 1, n do
        local top_y = m.top - m.pad - (i - 1) * (m.item_h + m.gap)
        items[i] = rect(drawer.x, top_y - m.item_h / 2, item_w, m.item_h)
    end
    return drawer, items
end

function MainHudLayout.popup_cells(layout, kind, count)
    local bar = layout and layout.rects and layout.rects[kind .. 'Bar']
    if not bar or type(count) ~= 'number' or count < 1 then return {} end
    local p = layout.popup
    local perRow = math.max(1, math.floor((p.right - p.left - p.cell) / p.step) + 1)
    local cells, remaining, row = {}, math.floor(count), 0
    while remaining > 0 do
        local n = math.min(perRow, remaining)
        local width = p.cell + p.step * (n - 1)
        local rowLeft = math.max(p.left, math.min(p.right - width, bar.x - width / 2))
        for i = 1, n do
            cells[#cells + 1] = rect(rowLeft + p.cell / 2 + (i - 1) * p.step, p.firstY + row * p.step, p.cell, p.cell)
        end
        remaining, row = remaining - n, row + 1
    end
    return cells
end

function MainHudLayout.bounds(rects, pad)
    return bounds(rects or {}, pad or 0)
end

function MainHudLayout.bottom_left(r)
    return r.x - r.w / 2, r.y - r.h / 2
end

return MainHudLayout
