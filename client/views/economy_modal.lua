local Tokens = require("client.ui.tokens")
local Primitives = require("client.ui.primitives")
local Controls = require("client.ui.controls")

local EconomyModal = {}
local DEFAULT_PANEL_W, DEFAULT_PANEL_H = 928, 640

---@param scope table
---@param ctx table
---@param opts table
---@return table shell
function EconomyModal.shell(scope, ctx, opts)
  opts = opts or {}
  local name, modal_id = opts.name or "PanelModal", opts.modal_id
  local on_close = opts.on_close or (modal_id ~= nil and function() EconomyModal.close_modal(ctx, modal_id) end or nil)
  return Controls.modal_shell(scope, ctx, {
    name = name, title = opts.title or "",
    width = opts.width or DEFAULT_PANEL_W, height = opts.height or DEFAULT_PANEL_H,
    title_name = opts.title_name or ("Label" .. name:gsub("^Screen", ""):gsub("^Panel", "") .. "Title"),
    close_name = opts.close_name, show_close = opts.show_close, on_close = on_close,
    backdrop_dismiss = opts.backdrop_dismiss ~= false, theme = opts.theme,
    z_mask = opts.z_mask, z_panel = opts.z_panel, animate = opts.animate, get_resolution = opts.get_resolution,
  })
end

---@param scope table
---@param ctx table
---@param name string
---@param title string
---@param opts table|nil
---@return any, table
function EconomyModal.panel(scope, ctx, name, title, opts)
  local merged = { name = name, title = title }
  for k, v in pairs(type(opts) == "table" and opts or {}) do merged[k] = v end
  if merged.show_close == nil then
    merged.show_close = merged.close_name ~= nil or merged.modal_id ~= nil or merged.on_close ~= nil
  end
  local shell = EconomyModal.shell(scope, ctx, merged)
  return shell.panel, shell
end

---@param scope table
---@param ctx table
---@param parent any
---@param name string
---@param rect { x: number, y: number, w: number, h: number }
---@param opts table|nil
---@return any
function EconomyModal.surface(scope, ctx, parent, name, rect, opts)
  opts = opts or {}
  return Primitives.image(scope, ctx, {
    name = name, parent = parent, rect = rect,
    image = opts.image or Tokens.ASSET.BLOCK, color = opts.color or Tokens.COLOR.MODAL_SURFACE,
    opacity = opts.opacity or Tokens.OPACITY.SOLID, stretch = opts.stretch,
    z_order = opts.z_order or 1, visible = opts.visible, touch = false, swallow = false,
  })
end

function EconomyModal.open_modal(ctx, modal_id, payload)
  local fn = type(ctx) == "table" and ctx.services and ctx.services.open_modal or nil
  if type(fn) == "function" then fn(modal_id, payload) end
end

function EconomyModal.close_modal(ctx, modal_id)
  local fn = type(ctx) == "table" and ctx.services and ctx.services.close_modal or nil
  if type(fn) == "function" then fn(modal_id) end
end

return EconomyModal
