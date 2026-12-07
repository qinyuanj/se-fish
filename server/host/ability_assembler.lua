-- 服务端 ability_system 公共 L3 技能装配器（server.host）：
-- 统一承载 AbilityAdapter（玩家）与 FishAbility（电鳗等 NPC）共用的技能装配流程：
--   1. 技能管理器预设创建与挂载（mount_manager）；
--   2. 锚点预设创建、属性覆盖（支持 {x, y, z} 表转 Vector3）与行为挂接（create_anchor）；
--   3. 单条目 AddAbility + CdTime / CastTime 写入与失败回收（equip_entry）。

local EngineRead = require("common.host.engine_read")

local AbilityAssembler = {}

---@class AbilityAssemblerOpts
---@field create_asset? fun(preset_key: string): table?
---@field attach_anchor? fun(anchor: any, behavior_module: any): boolean?
---@field on_error? fun(msg: string)
---@field destroy_tag? string
---@field check_character? boolean
---@field strict_attributes? boolean

local function default_create_asset(preset_key)
  local world = game:GetService("World")
  ---@cast world World?
  return world and world:CreateAsset(preset_key) or nil
end

local function report_error(opts, msg)
  if opts and type(opts.on_error) == "function" then
    opts.on_error(msg)
  else
    print("[AbilityAssembler] " .. msg)
  end
end

local function create_first_asset(opts, preset_key)
  local create_asset = (opts and type(opts.create_asset) == "function")
    and opts.create_asset or default_create_asset
  local ok, assets = pcall(create_asset, preset_key) -- 预设创建失败由外层 mount_manager / create_anchor 统一上报日志
  if not ok then
    return nil, tostring(assets)
  end
  return type(assets) == "table" and assets[1] or nil, nil
end

local function parent_asset(asset, parent, opts, destroy_tag, message)
  local ok_parent, parent_err = pcall(function() asset.Parent = parent end)
  if ok_parent then return true end
  EngineRead.destroy_unit(asset, destroy_tag)
  report_error(opts, message .. tostring(parent_err))
  return false
end

local function set_script_attribute(script, key, value, opts)
  if value == nil then return true end
  local ok_set, err_set = pcall(script.SetAttribute, script, key, value)
  if ok_set then return true end
  report_error(opts, "设置 " .. key .. " 失败: " .. tostring(err_set))
  return false
end

--- 创建技能管理器预设并挂载到宿主角色/载体下，挂载失败时自动回收。
---@param character any
---@param preset_key string
---@param opts? AbilityAssemblerOpts
---@return any manager
function AbilityAssembler.mount_manager(character, preset_key, opts)
  opts = type(opts) == "table" and opts or {}
  local destroy_tag = opts.destroy_tag or "AbilityAssembler.mount_manager"
  local manager, create_err = create_first_asset(opts, preset_key)
  if not manager then
    local suffix = create_err and (" (" .. create_err .. ")") or ""
    report_error(opts, "技能管理器预设创建失败: " .. tostring(preset_key) .. suffix)
    return nil
  end
  if not parent_asset(manager, character, opts, destroy_tag, "技能管理器挂载失败: ") then
    return nil
  end
  return manager
end

--- 创建技能锚点预设、挂载到技能脚本下、覆盖实例属性（{x, y, z} 转 Vector3）并挂接行为。
--- 任一步失败时自动销毁已创建的锚点并返回 nil。
---@param ability_script any
---@param entry table
---@param opts? AbilityAssemblerOpts
---@return any anchor
function AbilityAssembler.create_anchor(ability_script, entry, opts)
  opts = type(opts) == "table" and opts or {}
  local destroy_tag = opts.destroy_tag or "AbilityAssembler.create_anchor"
  local anchor, create_err = create_first_asset(opts, entry.Anchor)
  if not anchor then
    local suffix = create_err and (" (" .. create_err .. ")") or ""
    report_error(opts, "锚点预设创建失败: " .. tostring(entry.Anchor) .. suffix)
    return nil
  end
  if not parent_asset(anchor, ability_script, opts, destroy_tag, "锚点挂载失败: ") then
    return nil
  end
  if type(entry.AnchorAttributes) == "table" then
    for key, value in pairs(entry.AnchorAttributes) do
      local written_val = type(value) == "table"
        and Vector3.New(value.x or 0, value.y or 0, value.z or 0) or value
      local ok, err = pcall(anchor.SetAttribute, anchor, key, written_val)
      if not ok then
        report_error(opts, "锚点属性覆盖失败: " .. tostring(entry.Anchor) .. " " .. tostring(key) .. " " .. tostring(err))
        EngineRead.destroy_unit(anchor, destroy_tag)
        return nil
      end
    end
  end
  if type(opts.attach_anchor) == "function" then
    local ok_attach, attached = pcall(opts.attach_anchor, anchor, entry.AnchorBehavior)
    if not ok_attach or attached == false then
      EngineRead.destroy_unit(anchor, destroy_tag)
      report_error(opts, "锚点行为挂接失败: " .. tostring(ok_attach and entry.AnchorBehavior or attached))
      return nil
    end
  end
  return anchor
end

--- 为目标单位装配单条技能：AddAbility + 写入 CdTime/CastTime + 挂接可选锚点。
--- 返回：
---   - 成功：`true, ability_script, anchor`
---   - 失败：`false, reason, detail`（reason 为 "character-unreadable" | "not-ready" | "add-error" | "attribute-error" | "anchor-failed"）
---@param ability_api table
---@param character any
---@param entry table
---@param opts? AbilityAssemblerOpts
---@return boolean ok
---@return any ability_or_reason
---@return any anchor_or_detail
function AbilityAssembler.equip_entry(ability_api, character, entry, opts)
  opts = type(opts) == "table" and opts or {}
  local destroy_tag = opts.destroy_tag or "AbilityAssembler.equip_entry"
  if opts.check_character then
    if not EngineRead.is_object(character) or not pcall(function() return character:GetChildren() end) then -- 兼容引擎 userdata 角色销毁后不可读
      return false, "character-unreadable", nil
    end
  end

  local ok_add, ability_script = pcall(ability_api.AddAbility, character, entry.AssetId, entry.Index)
  if not ok_add then
    report_error(opts, "AddAbility 失败: " .. tostring(entry.AssetId) .. " " .. tostring(ability_script))
    return false, "add-error", ability_script
  end
  if not ability_script then
    return false, "not-ready", nil
  end

  local ok_cd = set_script_attribute(ability_script, "CdTime", entry.CdSec, opts)
  local ok_cast = set_script_attribute(ability_script, "CastTime", entry.CastSec, opts)
  if opts.strict_attributes and (not ok_cd or not ok_cast) then
    EngineRead.destroy_unit(ability_script, destroy_tag)
    return false, "attribute-error", nil
  end

  local anchor = nil
  if entry.Anchor and entry.Anchor ~= "" then
    anchor = AbilityAssembler.create_anchor(ability_script, entry, opts)
    if not anchor then
      return false, "anchor-failed", ability_script
    end
  end
  return true, ability_script, anchor
end

return AbilityAssembler
