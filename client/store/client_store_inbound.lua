-- ClientStore 入站通道清单与快照/离散事件处理器（归属 L3 client.store，由 client_store 单向引用）。

local GarBiteNotice = require("common.gar_bite_notice")
local Number = require("common.number")
local ClientStoreSanitize = require("client.store.client_store_sanitize")

local ClientStoreInbound = {}

local DEFAULT_CHANNELS = {
  "ItemBarState", "SurvivalState", "PartyState", "CastState", "SpecialItemState",
  "FishCombatState", "LootState", "QuestState", "StoryState", "FerryState",
  "GrillState", "CompendiumState", "RecordsState",
  "ItemBarResult", "SurvivalResult", "PartyResult", "SpecialItemResult",
  "WeaponResult", "LootResult", "InteractResult", "ShopResult",
  "FerryResult", "GrillResult", "LotteryResult", "BlindboxResult",
  "PlatformResult", "GMResult", "DamageNotice", "GarBiteNotice",
  "StoryNotice", "ReelInRE", "CloseReelIn",
}

ClientStoreInbound.DEFAULT_CHANNELS = DEFAULT_CHANNELS

---@return string[]
function ClientStoreInbound.copy_default_channels()
  local copy = {}
  for i = 1, #DEFAULT_CHANNELS do copy[i] = DEFAULT_CHANNELS[i] end
  return copy
end

---@param states table<string, table>
---@param normalized table
local function apply_quest_snapshot(states, normalized)
  if type(normalized.notice) == "string" and normalized.notice ~= "" then
    states.message:set(ClientStoreSanitize.freeze_snapshot({ text = normalized.notice }, 0, "ClientStore.message"))
  end
end

---@param states table<string, table>
---@param normalized table
local function apply_story_snapshot(states, normalized)
  if normalized.read == true and states.active_modal:now() == "story" then
    local current = states.modal_payload:now()
    if type(current) ~= "table" or current.read_key == nil or current.read_key == normalized.read_key then
      states.active_modal:set(nil)
      states.modal_payload:set(nil)
    end
  end
end

---@param states table<string, table>
---@param key string
local function mark_red_dot(states, key)
  if states.red_dots == nil then return end
  if states.active_modal:now() == "menu" and states.menu_tab:now() == key then return end
  local cur = states.red_dots:now()
  if type(cur) == "table" and cur[key] == true then return end
  local next_dots = {
    backpack = type(cur) == "table" and cur.backpack == true or false,
    compendium = type(cur) == "table" and cur.compendium == true or false,
  }
  next_dots[key] = true
  states.red_dots:set(ClientStoreSanitize.freeze_snapshot(next_dots, 0, "ClientStore.red_dots"))
end

---@param snapshot any
---@return table<string, number>
local function count_inventory_items(snapshot)
  local counts = {}
  if type(snapshot) ~= "table" then return counts end
  for _, list_key in ipairs({ "slots", "backpack" }) do
    local list = snapshot[list_key]
    if type(list) == "table" then
      for _, entry in pairs(list) do
        if type(entry) == "table" then
          local id = entry.itemId or entry.id
          if type(id) == "string" and id ~= "" then
            local n = Number.is_finite_number(entry.count) and math.max(1, math.floor(entry.count)) or 1
            counts[id] = (counts[id] or 0) + n
          end
        end
      end
    end
  end
  return counts
end

---@param prev any
---@param cur any
---@return boolean
local function has_new_inventory_item(prev, cur)
  if type(prev) ~= "table" or type(cur) ~= "table" then return false end
  local prev_counts = count_inventory_items(prev)
  local cur_counts = count_inventory_items(cur)
  for id, count in pairs(cur_counts) do
    if count > (prev_counts[id] or 0) then return true end
  end
  return false
end

---@param prev any
---@param cur any
---@return boolean
local function has_new_compendium_fish(prev, cur)
  if type(prev) ~= "table" or type(cur) ~= "table" then return false end
  local prev_unlocked = type(prev.unlocked) == "table" and prev.unlocked or {}
  local cur_unlocked = type(cur.unlocked) == "table" and cur.unlocked or {}
  for id, unlocked in pairs(cur_unlocked) do
    if unlocked == true and prev_unlocked[id] ~= true then return true end
  end
  return false
end

---@param states table<string, table>
---@param normalized table
---@param payload any
---@param prev any
local function apply_item_bar_snapshot(states, normalized, payload, prev)
  if type(payload) == "table" and Number.is_finite_number(payload.coin) then
    states.coin:set(math.floor(payload.coin))
  end
  if has_new_inventory_item(prev, normalized) then
    mark_red_dot(states, "backpack")
  end
end

---@param states table<string, table>
---@param normalized table
---@param _ any
---@param prev any
local function apply_compendium_snapshot(states, normalized, _, prev)
  if has_new_compendium_fish(prev, normalized) then
    mark_red_dot(states, "compendium")
  end
end

---@param states table<string, table>
---@param cloned any
local function apply_story_notice(states, cloned)
  if type(cloned) ~= "table" then return end
  local story = ClientStoreSanitize.freeze_snapshot(cloned, 0, "ClientStore.story")
  states.story:set(story)
  states.active_modal:set("story")
  states.modal_payload:set(story)
end

---@param states table<string, table>
---@param _ any
---@param payload any
local function apply_shop_result(states, _, payload)
  if type(payload) ~= "table" then return end
  local previous = states.shop:now()
  local purchases, upgrade_levels = {}, {}
  for k, v in pairs(previous.purchases or {}) do purchases[k] = v end
  for k, v in pairs(previous.upgrade_levels or {}) do upgrade_levels[k] = v end
  local upgrade_level = previous.upgrade_level or 0
  if payload.ok then
    local delta = (Number.is_finite_number(payload.count) and payload.count >= 1)
      and math.floor(payload.count) or 1
    if payload.number then purchases[payload.number] = (purchases[payload.number] or 0) + delta end
    if payload.kind and payload.level then
      upgrade_levels[payload.kind] = math.max(upgrade_levels[payload.kind] or 0, payload.level)
    end
    if payload.action == "UpgradeStorage" and payload.level then upgrade_level = payload.level end
  end
  states.shop:set(ClientStoreSanitize.freeze_snapshot({
    purchases = purchases, upgrade_levels = upgrade_levels, upgrade_level = upgrade_level,
  }, 0, "ClientStore.shop"))
  if Number.is_finite_number(payload.coinAfter) then
    states.coin:set(math.floor(payload.coinAfter))
  end
end

---@param states table<string, table>
---@param _ any
---@param payload any
---@param now any
local function apply_gar_bite_notice(states, _, payload, now)
  if not GarBiteNotice.valid(payload) then return end
  local cur = states.world_warnings:now()
  local key = tostring(payload.fishId)
  if payload.kind == "clear" and cur[key] == nil then return end
  local next_map = ClientStoreSanitize.pruned_warnings(cur, now, key)
  if payload.kind == "lock" then
    local started_at = ClientStoreSanitize.finite_or(now, 0)
    local function str(v) return type(v) == "string" and v or nil end
    next_map[key] = {
      id = payload.fishId, fishId = payload.fishId, kind = "lock",
      position = ClientStoreSanitize.clone_vec3(payload.position), yaw = payload.yaw, range = payload.range,
      halfAngleDeg = ClientStoreSanitize.finite_or(payload.halfAngleDeg), duration = payload.duration,
      shape = str(payload.shape), width = ClientStoreSanitize.finite_or(payload.width),
      move = str(payload.move), notice = str(payload.notice),
      landingPoint = ClientStoreSanitize.clone_vec3(payload.landingPoint),
      flightOrigin = ClientStoreSanitize.clone_vec3(payload.flightOrigin),
      started_at = started_at, expires_at = started_at + payload.duration,
    }
  end
  states.world_warnings:set(ClientStoreSanitize.freeze_snapshot(next_map, 0, "ClientStore.world_warnings"))
end

local TABLE_SNAPSHOTS = {
  CastState = "cast", SpecialItemState = "special_item", FishCombatState = "fish_combat",
  LootState = "loot", FerryState = "ferry", GrillState = "grill",
  LotteryResult = "lottery_result", BlindboxResult = "blindbox_result",
  PlatformResult = "platform_result", GMResult = "gm_result",
}

---@param states table<string, table>
---@return table<string, table>
function ClientStoreInbound.snapshot_handlers_of(states)
  local map = {
    ItemBarState = {
      state = states.item_bar,
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      after = apply_item_bar_snapshot,
    },
    SurvivalState = { state = states.survival, normalize = ClientStoreSanitize.normalize_survival },
    PartyState = { state = states.party, normalize = ClientStoreSanitize.normalize_party },
    QuestState = {
      state = states.quest,
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      after = apply_quest_snapshot,
    },
    StoryState = {
      state = states.story,
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      after = apply_story_snapshot,
    },
    CompendiumState = {
      state = states.compendium,
      normalize = ClientStoreSanitize.normalize_compendium,
      after = apply_compendium_snapshot,
      ordered_seq = true,
    },
    RecordsState = {
      state = states.records,
      normalize = ClientStoreSanitize.normalize_records,
      ordered_seq = true,
    },
  }
  for channel, key in pairs(TABLE_SNAPSHOTS) do
    map[channel] = { state = states[key], normalize = ClientStoreSanitize.normalize_table_snapshot }
  end
  return map
end

ClientStoreInbound.DISCRETE_HANDLERS = {
  GarBiteNotice = apply_gar_bite_notice,
  StoryNotice = apply_story_notice,
  ShopResult = apply_shop_result,
}

return ClientStoreInbound
