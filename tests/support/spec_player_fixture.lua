-- Spec 条款测试共享玩家、信号与远程总线夹具：
-- 供 tests/native/spec/ 组装 ServerRuntime 黑盒请求环境，暴露真实引擎公开对象接口
-- （Player:GetAttribute/SetAttribute、EggyUnit:GetScale/SetScale、Controller.MaxHealth/WalkSpeed）。

local GameCfg = require("common.game_cfg")

local SpecPlayerFixture = {}

function SpecPlayerFixture.signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i, h in ipairs(handlers) do
            if h == fn then
              table.remove(handlers, i)
              return
            end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do
        fn(...)
      end
    end,
  }
end

---@param uid number
---@param x number?
---@param z number?
---@param opts { walk_speed?: number, max_health?: number, unit_pool?: table[] }?
function SpecPlayerFixture.make_player(uid, x, z, opts)
  opts = type(opts) == "table" and opts or {}
  local signal = SpecPlayerFixture.signal
  local max_hp = opts.max_health or GameCfg.Vitals.MaxHealth
  local walk_speed = opts.walk_speed or 16
  local unit_pool = opts.unit_pool

  local controller = {
    Health = max_hp,
    MaxHealth = max_hp,
    WalkSpeed = walk_speed,
    HealthChanged = signal(),
    Died = signal(),
    OnReborn = signal(),
  }

  local character = {
    Name = "Eggy_" .. tostring(uid),
    Controller = controller,
    Position = { x = x or 0, y = 0, z = z or 0 },
    Size = { y = 2 },
    attrs = {},
    _scale = { x = 1, y = 1, z = 1 },
  }
  function character:SetScale(v)
    self._scale = { x = v.x, y = v.y, z = v.z }
  end
  function character:GetScale()
    return { x = self._scale.x, y = self._scale.y, z = self._scale.z }
  end
  function character:SetAttribute(k, v)
    self.attrs[k] = v
  end
  function character:GetAttribute(k)
    return self.attrs[k]
  end
  function character:IsA(kind)
    return kind == "Character" or kind == "EggyUnit"
  end
  function character:GetChildren()
    local out = {}
    for _, child in ipairs(unit_pool or {}) do
      if child.Parent == self and not child.destroyed then
        out[#out + 1] = child
      end
    end
    return out
  end
  function character:FindFirstChildOfClass()
    return nil
  end
  function character:Destroy()
    self.destroyed = true
  end

  local player = {
    UserId = uid,
    Name = "玩家" .. tostring(uid),
    attrs = {},
    CharacterAdded = signal(),
    CharacterRemoving = signal(),
    Character = character,
  }
  function player:SetAttribute(k, v)
    self.attrs[k] = v
  end
  function player:GetAttribute(k)
    return self.attrs[k]
  end
  return player
end

--- 在最小 World.CreateAsset 沙盒中加载真实 attr_rule 官方包，使 AttrLeaf 真实投影 SetScale 与 WalkSpeed。
---@param unit_pool table[]
---@return table attr_api
function SpecPlayerFixture.load_real_attr_api(unit_pool)
  local cache = {}
  local world = {}
  function world:CreateAsset()
    local u = { Parent = world, attrs = {} }
    function u:GetAttribute(k) return self.attrs[k] end
    function u:SetAttribute(k, v) self.attrs[k] = v end
    function u:IsA(kind) return kind == "Script" end
    function u:GetChildren() return {} end
    function u:FindFirstChildOfClass(kind)
      if kind == "PresetLink" then
        return { GetAttribute = function() return "AttrUnit" end }
      end
      return nil
    end
    function u:Destroy()
      self.Parent = nil
      self.destroyed = true
    end
    unit_pool[#unit_pool + 1] = u
    return { u }
  end
  local sandbox = setmetatable({
    game = { GetService = function() return world end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
  }, { __index = _G })
  sandbox.require = function(name)
    if cache[name] then return cache[name] end
    cache[name] = assert(loadfile(name:gsub("%.", "/") .. ".lua", "t", sandbox))()
    return cache[name]
  end
  return sandbox.require("server.packages.attr_rule.api")
end

--- 构造内存 RemoteEvent 总线，记录下行与广播载荷。
function SpecPlayerFixture.make_remote_bus()
  local events = {}
  local signal = SpecPlayerFixture.signal
  local function get_event(name)
    if not events[name] then
      events[name] = {
        clients = {},
        OnServerEvent = signal(),
        FireClient = function(self, player, payload)
          self.clients[#self.clients + 1] = { player = player, payload = payload }
        end,
        FireAllClients = function(self, payload)
          self.clients[#self.clients + 1] = { player = "all", payload = payload }
        end,
      }
    end
    return events[name]
  end
  return {
    events = events,
    get_event = get_event,
    re_util = {
      check_recd = function() return false end,
      get_re = function(_, name) return get_event(name) end,
    },
    fire_server = function(_, name, player, payload)
      get_event(name).OnServerEvent:Fire(player, payload)
    end,
    last_client = function(_, name, player)
      local found
      for _, row in ipairs(get_event(name).clients) do
        if row.player == player then
          found = row.payload
        end
      end
      return found
    end,
    last_broadcast = function(_, name)
      local list = get_event(name).clients
      local last = list[#list]
      return last and last.payload or nil
    end,
  }
end

return SpecPlayerFixture
