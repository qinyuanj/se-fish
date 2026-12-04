local EngineRead = require('common.host.engine_read')
local GameCfg = require('common.rules.game_cfg')
local Protocol = require('common.rules.protocol')
local RemoteSend = require('server.host.remote_send')
local WorldSignalRouter = require('server.host.world_signal_router')

---@class PlatformHost
---@field SpokeHost boolean
---@field flows table<any, any>
---@field next_flow_id integer
---@field shop_action (fun(player: any, payload: table): boolean)?
---@field remote any
---@field router any
local PlatformHost = { SpokeHost = true, flows = {}, next_flow_id = 0 }

function PlatformHost:now()
    return EngineRead.server_time(self)
end

function PlatformHost:reply(player, payload)
    local remote = (self and self.remote) or WorldSignalRouter.default_remote()
    RemoteSend.fire_client(remote, Protocol.S2C.PlatformResult, player, payload, 'PlatformHost.reply')
end

---@return boolean
local function debugEnabled()
    return GameCfg.Debug and GameCfg.Debug.Enabled == true
end

local function placeholderAllowed()
    local config = GameCfg.platform_placeholder()
    if config == nil or config.Enabled ~= true then return false end
    return debugEnabled() or config.AllowInPublish == true
end

local function closedReason()
    local config = GameCfg.platform_placeholder()
    return (config ~= nil and config.Enabled == true) and 'not_open' or 'unavailable'
end

local function coinAmount(offer)
    local config = GameCfg.platform_placeholder()
    local unit = config and config.CoinPage and config.CoinPage.CoinPerUnit
    if type(offer) ~= 'table' or type(offer.price) ~= 'number' or type(unit) ~= 'number' or unit <= 0 then
        return nil
    end
    return math.floor(offer.price * unit + 0.5)
end

local function placeholderGoodsId(kind, key)
    local config = GameCfg.platform_placeholder()
    if not config or type(key) ~= 'string' then return nil end
    local id
    if kind == 'coin' then
        local offer = GameCfg.platform_coin_offer(key)
        id = type(offer) == 'table' and offer.goodsId or nil
    else
        local ids = kind == 'ad' and config.Ads or config.Goods
        id = type(ids) == 'table' and ids[key] or nil
    end
    return (type(id) == 'string' and id ~= '') and id or nil
end

function PlatformHost:has_flow(player)
    local flow = player and self.flows[player.UserId]
    return flow ~= nil and flow.player == player
end

local function notifyFlow(mgr, player, flow, open)
    if flow.placeholder then
        local config = GameCfg.platform_placeholder() or {}
        local page = config.CoinPage or {}
        local pcfg = GameCfg.Platform
        local offer = flow.kind == 'coin' and GameCfg.platform_coin_offer(flow.coin) or nil
        local row = flow.goods and pcfg.Goods[flow.goods] or nil
        local adRow = (flow.kind == 'ad' and flow.ad) and pcfg.Ads[flow.ad] or nil
        local ok, err = pcall(mgr.reply, mgr, player, {
            ok = true, action = 'PlaceholderFlow', open = open, kind = flow.kind,
            key = (type(offer) == 'table' and offer.key) or flow.goods or flow.ad,
            goodsId = flow.goodsId, purpose = flow.purpose,
            name = (type(offer) == 'table' and offer.name) or (type(row) == 'table' and row.name) or (type(adRow) == 'table' and adRow.name),
            beans = type(row) == 'table' and row.beans or nil,
            price = type(offer) == 'table' and offer.price or nil,
            coin = coinAmount(offer),
            currency = (offer and page.Unit) or (row and pcfg.BeanCurrency),
            notice = (flow.kind == 'ad' and config.AdsNotice) or config.Notice,
        })
        if not ok then print('[PlatformHost] 占位通道通知失败', player.UserId, tostring(err)) end
        return
    end
    if flow.real then return end
    local ok, err = pcall(mgr.reply, mgr, player, {
        ok = true, action = 'TestFlow', open = open, kind = flow.kind, key = flow.goods or flow.ad, purpose = flow.purpose,
    })
    if not ok then print('[PlatformHost] 测试 flow 通知失败', player.UserId, tostring(err)) end
end

local function resolve(mgr, player, flow, outcome, payload)
    if mgr.flows[player.UserId] == flow then mgr.flows[player.UserId] = nil end
    notifyFlow(mgr, player, flow, false)
    print('[PlatformHost] flow 结算', player.UserId, flow.kind, tostring(flow.goods or flow.ad), outcome)
    if type(flow.onResult) == 'function' then
        local callback = flow.onResult
        local function deliver()
            local ok, err = pcall(callback, outcome, payload)
            if not ok then print('[PlatformHost] flow 回调失败', player.UserId, tostring(err)) end
        end
        local task = game and game.GetService and game:GetService('Task')
        ---@cast task Task?
        if task and type(task.Spawn) == 'function' then task:Spawn(deliver) else deliver() end
    end
end

function PlatformHost.can_purchase(_self, _player, goodsKey)
    if type(GameCfg.Platform.Goods[goodsKey]) ~= 'table' then return false, 'invalid' end
    if debugEnabled() or (placeholderAllowed() and placeholderGoodsId('goods', goodsKey)) then return true end
    return false, closedReason()
end

local function openFlow(self, player, intent, onResult)
    if not EngineRead.is_valid_player(player) then return false, 'invalid' end
    if self:has_flow(player) then return false, 'busy' end
    local key = intent.kind == 'coin' and intent.coin or (intent.kind == 'ad' and intent.ad or intent.goods)
    local pcfg = GameCfg.Platform
    local row = intent.kind == 'coin' and GameCfg.platform_coin_offer(key)
        or (intent.kind == 'ad' and (pcfg.Ads[key] or pcfg.Goods[key]) or pcfg.Goods[key])
    if type(row) ~= 'table' then return false, 'invalid' end
    local goodsId = placeholderAllowed() and placeholderGoodsId(intent.kind, key) or nil
    local label = goodsId and '占位' or (debugEnabled() and '测试' or nil)
    if not label then return false, closedReason() end
    self.next_flow_id = self.next_flow_id + 1
    local now = self:now()
    local flow = {
        id = self.next_flow_id, player = player, kind = intent.kind, goods = intent.goods,
        ad = intent.ad, coin = intent.coin, purpose = intent.purpose, goodsId = goodsId, real = nil,
        placeholder = label == '占位', onResult = onResult, startedAt = now,
        deadline = now + pcfg.FlowTimeoutSec,
    }
    self.flows[player.UserId] = flow
    print('[PlatformHost] flow 建立', player.UserId, intent.kind, tostring(key), label, 'flow=' .. tostring(flow.id))
    notifyFlow(self, player, flow, true)
    return true
end

function PlatformHost:purchase(player, goodsKey, purpose, onResult)
    return openFlow(self, player, { kind = 'purchase', goods = goodsKey, purpose = purpose }, onResult)
end

function PlatformHost:show_ad(player, adKey, purpose, onResult)
    return openFlow(self, player, { kind = 'ad', ad = adKey, purpose = purpose }, onResult)
end

function PlatformHost:cancel_flow(player)
    if not self:has_flow(player) then return false end
    print('[PlatformHost] flow 被业务取消', player.UserId)
    local flow = self.flows[player.UserId]
    self.flows[player.UserId] = nil
    notifyFlow(self, player, flow, false)
    return true
end

function PlatformHost:open_coin_flow(player, key, onResult)
    if not GameCfg.platform_coin_offer(key) or type(onResult) ~= 'function' then return false end
    return openFlow(self, player, { kind = 'coin', coin = key, purpose = 'coinpage' }, onResult)
end

local VALID_OUTCOMES = { success = true, cancel = true, fail = true }

function PlatformHost:resolve_placeholder(player, outcome)
    if not VALID_OUTCOMES[outcome] then return false end
    local flow = player and self.flows[player.UserId]
    if not flow or flow.player ~= player or not flow.placeholder then return false end
    resolve(self, player, flow, outcome, { placeholder = true })
    return true
end

function PlatformHost.on_goods_purchase_completed(_self, goodsId, _num, _player)
    -- 公开信号无订单身份，旧单/重复单无法与当前 flow 安全关联，保持关闭。
    print('[PlatformHost] 缺可信交付身份，忽略真实购买信号', tostring(goodsId))
end

function PlatformHost:handle_test_action(player, payload)
    if not debugEnabled() then
        print('[PlatformHost] 生产构建拒绝测试驱动器', player and player.UserId)
        return false
    end
    if type(payload) ~= 'table' or payload.action ~= 'ResolveFlow' or not VALID_OUTCOMES[payload.outcome] then
        return false
    end
    local flow = player and self.flows[player.UserId]
    if not flow or flow.player ~= player or flow.placeholder then return false end
    resolve(self, player, flow, payload.outcome, { driver = true })
    return true
end

function PlatformHost:share(player, purpose)
    if not EngineRead.is_valid_player(player) then return false, 'invalid' end
    local pcfg = GameCfg.Platform
    local share = pcfg.Share or {}
    local reason = (share.Enabled ~= true and not placeholderAllowed()) and closedReason()
        or (share.Enabled == true and 'unavailable' or 'placeholder')
    local text = reason == 'not_open' and pcfg.NotOpenText or share.UnavailableText
    self:reply(player, { ok = false, action = 'Share', purpose = purpose, reason = reason, text = text })
    return false, reason
end

local SHOP_ACTIONS = { OpenAdrenaline = true, OpenCoinShop = true, Purchase = true, BuyCoin = true, Query = true }

function PlatformHost:handle_action(player, payload)
    if type(payload) ~= 'table' then return false end
    if self.shop_action and SHOP_ACTIONS[payload.action] then return self.shop_action(player, payload) end
    if payload.action == 'Share' then
        self:share(player, payload.purpose)
        return true
    end
    if payload.action == 'PlaceholderOutcome' then
        return self:resolve_placeholder(player, payload.outcome)
    end
    return false
end

function PlatformHost:update()
    local now = self:now()
    for _, flow in pairs(self.flows) do
        if now >= flow.deadline then resolve(self, flow.player, flow, 'timeout') end
    end
end

function PlatformHost:on_player_removing(player)
    self.flows[player.UserId] = nil
end

local function disconnect_signals(self)
    if type(self._conns) ~= 'table' then
        self._conns = nil
        return
    end
    for i = #self._conns, 1, -1 do
        local conn = self._conns[i]
        self._conns[i] = nil
        EngineRead.disconnect(conn, 'PlatformHost.stop')
    end
    self._conns = nil
end

function PlatformHost:start()
    disconnect_signals(self)
    self._conns = {}
    local ok_svc, commodity = EngineRead.get_service('CommodityService', 'PlatformHost.start')
    ---@cast commodity CommodityService?
    if ok_svc and commodity and commodity.GoodsPurchaseCompleted then
        local ok, conn = pcall(function()
            return commodity.GoodsPurchaseCompleted:Connect(function(goodsId, goodsNum, player)
                self:on_goods_purchase_completed(goodsId, goodsNum, player)
            end)
        end)
        if ok and conn then
            self._conns[#self._conns + 1] = conn
        elseif not ok then
            print('[PlatformHost] 订阅购买完成信号失败', tostring(conn))
        end
    else
        print('[PlatformHost] CommodityService 不可用，平台购买入口全部降级为不可用')
    end
    local target = self.router or self.remote or WorldSignalRouter.default()
    if target then
        local c1 = WorldSignalRouter.bind_re(target, Protocol.C2S.PlatformAction, {
            cooldown = GameCfg.Platform.ActionCooldownSec,
        }, function(player, payload)
            self:handle_action(player, payload)
        end)
        if c1 then self._conns[#self._conns + 1] = c1 end
        local c2 = WorldSignalRouter.bind_re(target, Protocol.C2S.PlatformTestAction, {
            cooldown = 0.2,
        }, function(player, payload)
            self:handle_test_action(player, payload)
        end)
        if c2 then self._conns[#self._conns + 1] = c2 end
    end
end

function PlatformHost:stop()
    disconnect_signals(self)
    self.flows = {}
    self.next_flow_id = 0
    self.Save = nil
    self.player_data = nil
    self.shop_action = nil
    self.remote = nil
    self.router = nil
end

return PlatformHost
