local EngineRead = require('common.engine_read')
local GameCfg = require('common.game_cfg')

---@class PlatformHost
---@field SpokeHost boolean
---@field flows table<any, any>
---@field next_flow_id integer
---@field shop_action (fun(player: any, payload: table): boolean)?
local PlatformHost = { SpokeHost = true, flows = {}, next_flow_id = 0 }

local function cfg()
    return GameCfg.Platform
end

function PlatformHost:now()
    return EngineRead.server_time(self)
end

function PlatformHost:reply(player, payload)
    _G.REUtil:get_re('PlatformResult'):FireClient(player, payload)
end

local function service(name)
    local ok, svc = pcall(function() return game:GetService(name) end)
    return ok and svc or nil
end

---@return boolean
local function debugEnabled()
    return GameCfg.Debug and GameCfg.Debug.Enabled == true
end

local function placeholderConfigured()
    local config = GameCfg.platform_placeholder()
    return config ~= nil and config.Enabled == true
end

local function placeholderAllowed()
    local config = GameCfg.platform_placeholder()
    if config == nil or config.Enabled ~= true then return false end
    if debugEnabled() then return true end
    return config.AllowInPublish == true
end

local function closedReason()
    return placeholderConfigured() and 'not_open' or 'unavailable'
end

local function coinAmount(offer)
    local config = GameCfg.platform_placeholder()
    local unit = config and config.CoinPage and config.CoinPage.CoinPerUnit
    if type(offer) ~= 'table' or type(offer.price) ~= 'number' then return nil end
    if type(unit) ~= 'number' or unit <= 0 then return nil end
    return math.floor(offer.price * unit + 0.5)
end

--- 逻辑或链：按 Lua 的 `a or b or c` 语义取第一个真值，全假时返回最后一个。
local function first_of(...)
    local last
    for index = 1, select('#', ...) do
        last = select(index, ...)
        if last then return last end
    end
    return last
end

--- 读配置行字段；整行缺失（nil）时当没配，不抛错也不误取。
local function field_of(row, key)
    if type(row) ~= 'table' then return nil end
    return row[key]
end

--- 金币档的占位商品 id 挂在金币报价行上。
local function coin_placeholder_id(key)
    local offer = GameCfg.platform_coin_offer(key)
    if type(offer) ~= 'table' then return nil end
    return offer.goodsId
end

--- 广告位 / 商品档的占位商品 id 直接取自占位配置表。
local function table_placeholder_id(kind, key, config)
    local ids = kind == 'ad' and config.Ads or config.Goods
    if type(ids) ~= 'table' then return nil end
    return ids[key]
end

--- 占位通道下该 kind/key 对应的商品 id；未配置或空串一律当没配。
local function placeholderGoodsId(kind, key)
    local config = GameCfg.platform_placeholder()
    if not config then return nil end
    if type(key) ~= 'string' then return nil end
    local id
    if kind == 'coin' then
        id = coin_placeholder_id(key)
    else
        id = table_placeholder_id(kind, key, config)
    end
    if type(id) ~= 'string' or id == '' then return nil end
    return id
end

function PlatformHost:has_flow(player)
    local flow = player and self.flows[player.UserId]
    return flow ~= nil and flow.player == player
end

local function notifyTestFlow(mgr, player, flow, open)
    if flow.real then return end
    local ok, err = pcall(mgr.reply, mgr, player, { ok = true, action = 'TestFlow', open = open,
        kind = flow.kind, key = flow.goods or flow.ad, purpose = flow.purpose })
    if not ok then print('[PlatformHost] 测试 flow 通知失败', player.UserId, tostring(err)) end
end

--- 占位通知要用的三张配置行：金币档报价、商品行、广告行（各自缺失就给 nil）。
local function placeholder_rows(flow)
    local offer
    if flow.kind == 'coin' then offer = GameCfg.platform_coin_offer(flow.coin) end
    local row
    if flow.goods then row = cfg().Goods[flow.goods] end
    local adRow
    if flow.kind == 'ad' and flow.ad then adRow = cfg().Ads[flow.ad] end
    return offer, row, adRow
end

--- 占位 flow 的用户面：把金币档 / 商品行 / 广告行归一成同一份展示字段。
local function placeholder_payload(flow, open, config, page, offer, row, adRow)
    return {
        ok = true, action = 'PlaceholderFlow', open = open, kind = flow.kind,
        key = first_of(field_of(offer, 'key'), flow.goods, flow.ad), goodsId = flow.goodsId,
        purpose = flow.purpose,
        name = first_of(field_of(offer, 'name'), field_of(row, 'name'), field_of(adRow, 'name')),
        beans = field_of(row, 'beans'), price = field_of(offer, 'price'), coin = coinAmount(offer),
        currency = first_of(offer and page.Unit, row and cfg().BeanCurrency),
        notice = first_of(flow.kind == 'ad' and config.AdsNotice, config.Notice),
    }
end

local function notifyPlaceholder(mgr, player, flow, open)
    local config = GameCfg.platform_placeholder() or {}
    local page = config.CoinPage or {}
    local offer, row, adRow = placeholder_rows(flow)
    local payload = placeholder_payload(flow, open, config, page, offer, row, adRow)
    local ok, err = pcall(mgr.reply, mgr, player, payload)
    if not ok then print('[PlatformHost] 占位通道通知失败', player.UserId, tostring(err)) end
end

local function notifyFlow(mgr, player, flow, open)
    if flow.placeholder then return notifyPlaceholder(mgr, player, flow, open) end
    return notifyTestFlow(mgr, player, flow, open)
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
        if task and type(task.Spawn) == 'function' then task:Spawn(deliver) else deliver() end
    end
end

function PlatformHost:can_purchase(_player, goodsKey)
    if type(cfg().Goods[goodsKey]) ~= 'table' then return false, 'invalid' end
    if debugEnabled() then return true end
    if placeholderAllowed() and placeholderGoodsId('goods', goodsKey) then return true end
    return false, closedReason()
end

--- intent 的业务键：金币档 → coin，广告位 → ad，其余（含购买）→ goods。
local function intent_key(intent)
    if intent.kind == 'coin' then return intent.coin end
    if intent.kind == 'ad' then return intent.ad end
    return intent.goods
end

--- intent 认的那一行配置：金币档报价 / 广告行（缺则退回商品行）/ 商品行。
local function intent_row(intent, key)
    if intent.kind == 'coin' then return GameCfg.platform_coin_offer(key) end
    if intent.kind == 'ad' then return cfg().Ads[key] or cfg().Goods[key] end
    return cfg().Goods[key]
end

--- 通道标签：占位通道优先，其次调试构建的测试驱动器；都没有则由调用方按关闭原因拒绝。
local function flow_label(intent, key)
    if placeholderAllowed() then
        local goodsId = placeholderGoodsId(intent.kind, key)
        if goodsId then return '占位', goodsId end
    end
    if debugEnabled() then return '测试', nil end
    return nil, nil
end

local function openFlow(self, player, intent, onResult)
    if not EngineRead.is_valid_player(player) then return false, 'invalid' end
    if self:has_flow(player) then return false, 'busy' end
    local key = intent_key(intent)
    local row = intent_row(intent, key)
    if type(row) ~= 'table' then return false, 'invalid' end
    local label, goodsId = flow_label(intent, key)
    if not label then return false, closedReason() end
    self.next_flow_id = self.next_flow_id + 1
    local now = self:now()
    local flow = { id = self.next_flow_id, player = player, kind = intent.kind, goods = intent.goods,
        ad = intent.ad, coin = intent.coin, purpose = intent.purpose, goodsId = goodsId, real = nil,
        placeholder = label == '占位', onResult = onResult, startedAt = now,
        deadline = now + cfg().FlowTimeoutSec }
    self.flows[player.UserId] = flow
    print('[PlatformHost] flow 建立', player.UserId, intent.kind, tostring(key), label,
        'flow=' .. tostring(flow.id))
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

function PlatformHost:resolve_placeholder(player, outcome)
    if outcome ~= 'success' and outcome ~= 'cancel' and outcome ~= 'fail' then return false end
    local flow = player and self.flows[player.UserId]
    if not flow or flow.player ~= player or not flow.placeholder then return false end
    resolve(self, player, flow, outcome, { placeholder = true })
    return true
end

function PlatformHost:on_goods_purchase_completed(goodsId, _num, _player)
    -- 公开信号无订单身份，旧单/重复单无法与当前 flow 安全关联，保持关闭。
    print('[PlatformHost] 缺可信交付身份，忽略真实购买信号', tostring(goodsId))
end

--- 测试驱动器只认 { action = 'ResolveFlow', outcome = success | cancel | fail }。
local RESOLVE_OUTCOMES = { success = true, cancel = true, fail = true }

local function is_resolve_flow_payload(payload)
    if type(payload) ~= 'table' then return false end
    if payload.action ~= 'ResolveFlow' then return false end
    return RESOLVE_OUTCOMES[payload.outcome] == true
end

--- 该玩家当前 flow：存在、属于本人、且不是占位通道（占位走 PlaceholderOutcome）。
local function testable_flow(mgr, player)
    if not player then return nil end
    local flow = mgr.flows[player.UserId]
    if not flow then return nil end
    if flow.player ~= player then return nil end
    if flow.placeholder then return nil end
    return flow
end

function PlatformHost:handle_test_action(player, payload)
    if not debugEnabled() then
        print('[PlatformHost] 生产构建拒绝测试驱动器', player and player.UserId)
        return false
    end
    if not is_resolve_flow_payload(payload) then return false end
    local flow = testable_flow(self, player)
    if not flow then return false end
    resolve(self, player, flow, payload.outcome, { driver = true })
    return true
end

function PlatformHost:Share(player, purpose)
    if not EngineRead.is_valid_player(player) then return false, 'invalid' end
    local share = cfg().Share or {}
    local reason
    if share.Enabled ~= true and not placeholderAllowed() then
        reason = closedReason()
    else
        reason = share.Enabled == true and 'unavailable' or 'placeholder'
    end
    local text = share.UnavailableText
    if reason == 'not_open' then text = cfg().NotOpenText end
    self:reply(player, { ok = false, action = 'Share', purpose = purpose, reason = reason, text = text })
    return false, reason
end

--- 商店面板接管的动作名；其余动作名留给本宿主自己的分支。
local SHOP_ACTIONS = { OpenAdrenaline = true, OpenCoinShop = true, Purchase = true, BuyCoin = true,
    Query = true }

local function is_shop_action(payload)
    return SHOP_ACTIONS[payload.action] == true
end

function PlatformHost:handle_action(player, payload)
    if type(payload) ~= 'table' then return false end
    if self.shop_action and is_shop_action(payload) then return self.shop_action(player, payload) end
    if payload.action == 'Share' then
        self:Share(player, payload.purpose)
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
        if now >= flow.deadline then
            resolve(self, flow.player, flow, 'timeout')
        end
    end
end

function PlatformHost:on_player_removing(player)
    self.flows[player.UserId] = nil
end

function PlatformHost:start()
    local commodity = service('CommodityService')
    if commodity and commodity.GoodsPurchaseCompleted then
        local ok, err = pcall(function()
            commodity.GoodsPurchaseCompleted:Connect(function(goodsId, goodsNum, player)
                self:on_goods_purchase_completed(goodsId, goodsNum, player)
            end)
        end)
        if not ok then print('[PlatformHost] 订阅购买完成信号失败', tostring(err)) end
    else
        print('[PlatformHost] CommodityService 不可用，平台购买入口全部降级为不可用')
    end
    _G.REUtil:get_re('PlatformAction').OnServerEvent:Connect(function(player, payload)
        if _G.REUtil:check_recd(player, 'PlatformAction', cfg().ActionCooldownSec) then return end
        self:handle_action(player, payload)
    end)
    _G.REUtil:get_re('PlatformTestAction').OnServerEvent:Connect(function(player, payload)
        if _G.REUtil:check_recd(player, 'PlatformTestAction', 0.2) then return end
        self:handle_test_action(player, payload)
    end)
end

return PlatformHost
