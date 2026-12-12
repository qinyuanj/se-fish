-- ClientStore 入站通道清单与快照/离散事件处理器（归属 L3 client.store，由 client_store 单向引用）。

local GarBiteNotice = require("common.rules.gar_bite_notice")
local Number = require("common.rules.number")
local Protocol = require("common.rules.protocol")
local ClientStoreSanitize = require("client.store.client_store.sanitize")

local ClientStoreInbound = {}

local S2C = Protocol.S2C
local DEFAULT_CHANNELS = {
  S2C.ItemBarState, S2C.SurvivalState, S2C.SquadState, S2C.CastState, S2C.SpecialItemState,
  S2C.FishCombatState, S2C.LootState, S2C.QuestState, S2C.StoryState, S2C.FerryState,
  S2C.GrillState, S2C.CompendiumState, S2C.RecordsState,
  S2C.ItemBarResult, S2C.SurvivalResult, S2C.SquadResult, S2C.SpecialItemResult,
  S2C.WeaponResult, S2C.LootResult, S2C.InteractResult, S2C.ShopResult,
  S2C.FerryResult, S2C.GrillResult, S2C.LotteryResult, S2C.BlindboxResult,
  S2C.PlatformResult, S2C.GMResult, S2C.DamageNotice, S2C.GarBiteNotice,
  S2C.StoryNotice, S2C.SurvivalHelp, S2C.ReelState,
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
---@param snapshot_seq? table<string, number>
local function apply_item_bar_snapshot(states, normalized, payload, prev, snapshot_seq)
  local payload_seq = type(payload) == "table" and ClientStoreSanitize.finite_or(payload.seq) or nil
  local shop_result_seq = type(snapshot_seq) == "table" and snapshot_seq._shop_result_seq or nil
  local stale_shop_coin = payload_seq ~= nil
    and Number.is_finite_number(shop_result_seq)
    and payload_seq < shop_result_seq
  if not stale_shop_coin then
    if type(payload) == "table" and Number.is_finite_number(payload.coin) then
      states.coin:set(math.floor(payload.coin))
    end
    if type(payload) == "table" and (payload.shopPurchases ~= nil or payload.shopUpgrades ~= nil) then
      local cur_shop = states.shop:now()
      local purchases = {}
      if type(payload.shopPurchases) == "table" then
        for k, v in pairs(payload.shopPurchases) do
          if Number.is_finite_number(v) then
            local nk = tonumber(k) or k
            purchases[nk] = math.floor(v)
          end
        end
      elseif type(cur_shop) == "table" and type(cur_shop.purchases) == "table" then
        for k, v in pairs(cur_shop.purchases) do purchases[k] = v end
      end
      local upgrade_levels = {}
      if type(payload.shopUpgrades) == "table" then
        for k, v in pairs(payload.shopUpgrades) do
          if Number.is_finite_number(v) then
            upgrade_levels[k] = math.floor(v)
          end
        end
      elseif type(cur_shop) == "table" and type(cur_shop.upgrade_levels) == "table" then
        for k, v in pairs(cur_shop.upgrade_levels) do upgrade_levels[k] = v end
      end
      local upgrade_level = Number.is_finite_number(payload.upgrade_level) and math.floor(payload.upgrade_level)
        or (type(cur_shop) == "table" and cur_shop.upgrade_level or 0)
      states.shop:set(ClientStoreSanitize.freeze_snapshot({
        purchases = purchases,
        upgrade_levels = upgrade_levels,
        upgrade_level = upgrade_level,
      }, 0, "ClientStore.shop"))
    elseif type(payload) == "table" and Number.is_finite_number(payload.upgrade_level) then
      local cur_shop = states.shop:now()
      local cur_lvl = type(cur_shop) == "table" and cur_shop.upgrade_level or 0
      local next_lvl = math.floor(payload.upgrade_level)
      if next_lvl ~= cur_lvl then
        local purchases, upgrade_levels = {}, {}
        if type(cur_shop) == "table" then
          for k, v in pairs(cur_shop.purchases or {}) do purchases[k] = v end
          for k, v in pairs(cur_shop.upgrade_levels or {}) do upgrade_levels[k] = v end
        end
        states.shop:set(ClientStoreSanitize.freeze_snapshot({
          purchases = purchases,
          upgrade_levels = upgrade_levels,
          upgrade_level = next_lvl,
        }, 0, "ClientStore.shop"))
      end
    end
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
---@param _now any
---@param snapshot_seq? table<string, number>
local function apply_shop_result(states, _, payload, _now, snapshot_seq)
  if type(payload) ~= "table" then return end
  local item_bar_seq = Number.is_finite_number(payload.itemBarSeq) and math.floor(payload.itemBarSeq) or nil
  local last_bar_seq = type(snapshot_seq) == "table" and snapshot_seq[S2C.ItemBarState] or nil
  local last_shop_seq = type(snapshot_seq) == "table" and snapshot_seq._shop_result_seq or nil
  local latest_seq = math.max(
    Number.is_finite_number(last_bar_seq) and last_bar_seq or 0,
    Number.is_finite_number(last_shop_seq) and last_shop_seq or 0
  )
  if item_bar_seq ~= nil and latest_seq > 0 and item_bar_seq < latest_seq then
    return
  end
  if item_bar_seq ~= nil and type(snapshot_seq) == "table" then
    snapshot_seq._shop_result_seq = math.max(snapshot_seq._shop_result_seq or 0, item_bar_seq)
  end
  local previous = states.shop:now()
  local purchases, upgrade_levels = {}, {}
  for k, v in pairs(previous.purchases or {}) do purchases[k] = v end
  for k, v in pairs(previous.upgrade_levels or {}) do upgrade_levels[k] = v end
  local upgrade_level = previous.upgrade_level or 0
  if payload.ok then
    local delta = (Number.is_finite_number(payload.count) and payload.count >= 1)
      and math.floor(payload.count) or 1
    if payload.number then
      local num_key = tonumber(payload.number) or payload.number
      if Number.is_finite_number(payload.purchaseTotal) then
        local next_total = math.floor(payload.purchaseTotal)
        if (purchases[num_key] or 0) > next_total then
          return
        end
        purchases[num_key] = next_total
      else
        purchases[num_key] = (purchases[num_key] or 0) + delta
      end
    end
    if payload.kind and payload.level then
      upgrade_levels[payload.kind] = math.max(upgrade_levels[payload.kind] or 0, payload.level)
    end
    if payload.action == "UpgradeStorage" and Number.is_finite_number(payload.level) then
      upgrade_level = math.max(upgrade_level, math.floor(payload.level))
    end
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
      ownerFishId = Number.is_finite_number(payload.ownerFishId) and payload.ownerFishId or nil,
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
  [S2C.CastState] = { key = "cast", ordered_seq = true },
  [S2C.SpecialItemState] = { key = "special_item", ordered_seq = true },
  [S2C.FishCombatState] = { key = "fish_combat", ordered_seq = true },
  [S2C.LootState] = { key = "loot", ordered_seq = true },
  [S2C.FerryState] = { key = "ferry", ordered_seq = true },
  [S2C.GrillState] = { key = "grill", ordered_seq = true },
  [S2C.LotteryResult] = { key = "lottery_result" },
  [S2C.BlindboxResult] = { key = "blindbox_result" },
  [S2C.PlatformResult] = { key = "platform_result" },
  [S2C.GMResult] = { key = "gm_result" },
}

---@param states table<string, table>
---@return table<string, table>
function ClientStoreInbound.snapshot_handlers_of(states)
  local map = {
    [S2C.ItemBarState] = {
      state = states.item_bar,
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      after = apply_item_bar_snapshot,
      ordered_seq = true,
    },
    [S2C.SurvivalState] = { state = states.survival, normalize = ClientStoreSanitize.normalize_survival, ordered_seq = true },
    [S2C.SquadState] = { state = states.squad, normalize = ClientStoreSanitize.normalize_squad, ordered_seq = true },
    [S2C.QuestState] = {
      state = states.quest,
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      after = apply_quest_snapshot,
    },
    [S2C.StoryState] = {
      state = states.story,
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      after = apply_story_snapshot,
    },
    [S2C.CompendiumState] = {
      state = states.compendium,
      normalize = ClientStoreSanitize.normalize_compendium,
      after = apply_compendium_snapshot,
      ordered_seq = true,
    },
    [S2C.RecordsState] = {
      state = states.records,
      normalize = ClientStoreSanitize.normalize_records,
      ordered_seq = true,
    },
  }
  for channel, spec in pairs(TABLE_SNAPSHOTS) do
    map[channel] = {
      state = states[spec.key],
      normalize = ClientStoreSanitize.normalize_table_snapshot,
      ordered_seq = spec.ordered_seq == true,
    }
  end
  return map
end

ClientStoreInbound.DISCRETE_HANDLERS = {
  [S2C.GarBiteNotice] = apply_gar_bite_notice,
  [S2C.StoryNotice] = apply_story_notice,
  [S2C.ShopResult] = apply_shop_result,
}

return ClientStoreInbound
