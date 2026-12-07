-- 服务端角色体型表现无状态单向投影（L3 server.host）：
-- 仅订阅 states.character / memos.body_scale / memos.body_scale_capped，
-- 单向投影角色 SetScale 与 CameraDistance / InteractRange / BodyScaleCapped，
-- 不持有外部包对象，也不订阅 hunger 或 attr_plan。

local EngineRead = require("common.host.engine_read")
local BodyScale = require("common.rules.body_scale")

local BodyProjection = {}

--- 单向投影角色体型缩放与派生属性（CameraDistance / InteractRange / BodyScaleCapped）。
---@param character any
---@param scale number
---@param capped boolean
---@return boolean ok, table|string derived_or_err
function BodyProjection.apply_body_presentation(character, scale, capped)
  if not EngineRead.is_object(character) then return false, "no-character" end
  local sanitized = BodyScale.sanitize(scale)
  local derived = BodyScale.derive(sanitized)
  local ok, err = pcall(function()
    character:SetScale(Vector3.New(sanitized, sanitized, sanitized))
    character:SetAttribute("CameraDistance", derived.CameraDistance)
    character:SetAttribute("InteractRange", derived.InteractRange)
    character:SetAttribute("BodyScaleCapped", capped == true)
  end)
  if not ok then return false, tostring(err) end
  return true, derived
end

--- 在 Player 作用域挂载体型表现单向投影。
---@param s table EffectBuilder
---@param player_ctx table
---@param opts? { on_error?: fun(msg: string) }
function BodyProjection.mount(s, player_ctx, opts)
  opts = type(opts) == "table" and opts or {}
  local user_id = player_ctx and player_ctx.user_id
  return s:effect("Leaf:BodyPresentation", function(ps)
    local states = player_ctx and player_ctx.states or {}
    local memos = player_ctx and player_ctx.memos or {}
    local char_sig = states.character
    local character = char_sig and ps:d(char_sig) or nil
    if not EngineRead.is_object(character) then return end
    local scale_sig = memos.body_scale
    local capped_sig = memos.body_scale_capped
    local scale = scale_sig and ps:d(scale_sig) or nil
    local capped = capped_sig and ps:d(capped_sig) == true or false
    local sanitized = BodyScale.sanitize(scale)
    local ok, derived_or_err = BodyProjection.apply_body_presentation(character, sanitized, capped)
    if not ok then
      local msg = "BodyPresentation: " .. tostring(derived_or_err)
      if type(opts.on_error) == "function" then
        opts.on_error(msg)
      else
        print("[BodyProjection]", user_id, msg)
      end
    end
  end)
end

return BodyProjection
