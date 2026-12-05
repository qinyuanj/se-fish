-- 条款 17（docs/acceptance/17-tutorial-story-platform.md）：新手任务、剧情与平台边界。
-- 覆盖本节全部剩余 A/B 级条款：
--   新手任务：17-01、17-02、17-03、17-04、17-05、17-06、17-07；
--   剧情与 NPC：17-08、17-09、17-10、17-11、17-12、17-13、17-14；
--   平台边界：17-15、17-16、17-19、17-20、17-21、17-22。
--
-- 黑盒入口：EconomyWorld（真实 ServerRuntime + PlayerQuest + PlayerStory + PlatformHost + Records）、
-- PlayerData、NpcDialogue、PlaceholderAssets 以及 ClientStore + RootView + StoryView + MessageView。
local GameCfg = require('common.rules.game_cfg')
local NpcDialogue = require('common.rules.npc_dialogue')
local PlaceholderAssets = require('common.cfg.placeholder_assets')
local ClientStore = require('client.store.client_store')
local RootView = require('client.views.root')
local StoryView = require('client.views.story')
local MessageView = require('client.views.message')
local Eui = require('tests.support.eui_double')
local EconomyWorld = require('tests.support.economy_world')
local ZoneFixtures = require('tests.support.zone_fixtures')

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      return {
        Disconnect = function()
          for i = #handlers, 1, -1 do
            if handlers[i] == fn then table.remove(handlers, i); return end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in ipairs({ table.unpack(handlers) }) do fn(...) end
    end,
  }
end

local function mount_story_client()
  local sent = { story = {} }
  local store, writer = ClientStore.new()
  local root = Eui.node({ Name = 'UIRoot' })
  local view = RootView.mount(root, store, {
    services = {
      get_device_resolution = function() return { x = 1920, y = 1080 } end,
      open_modal = function(id, payload) writer:open_modal(id, payload) end,
      close_modal = function(id) writer:close_modal(id) end,
      send_story = function(payload) sent.story[#sent.story + 1] = payload end,
    },
    hud = { MessageView.spec() },
    modals = { story = StoryView.modal_spec() },
    create_node = function(kind, props)
      return Eui.node({
        Kind = kind, Name = props and props.Name, Parent = props and props.Parent,
        Visible = props and props.Visible, Text = props and props.Text,
        ButtonText = props and props.ButtonText, Position = props and props.Position,
        Size = props and props.Size, TouchEnabled = kind == 'EUIButton',
        Color = props and props.Color,
      })
    end,
  })
  return { root = root, store = store, writer = writer, view = view, sent = sent }
end

describe('条款 17-01～17-07：新手任务九步引导与新档经济', function()
  local world, old_debug

  before_each(function()
    old_debug = GameCfg.Debug
    world = EconomyWorld.new()
  end)

  after_each(function()
    if world then world:tear_down() end
    GameCfg.Debug = old_debug
    world = nil
  end)

  it('17-01 / 17-02 / 17-03 九步新手任务顺序、5 只蚯蚓计数与零表外奖励', function()
    local expected_kinds = {
      'PickBait', 'Feed', 'Buy', 'EquipBait', 'CastWater', 'Land', 'DropShore', 'Kill', 'Feed',
    }
    assert.same(#expected_kinds, #GameCfg.Quest.Steps)
    for i, kind in ipairs(expected_kinds) do
      assert.same(kind, GameCfg.Quest.Steps[i].Kind, '第 ' .. i .. ' 步类型不符')
    end
    assert.same('worm', GameCfg.Quest.Steps[1].ItemId)
    assert.same(5, GameCfg.Quest.Steps[1].Need)
    assert.same('worm', GameCfg.Quest.Steps[2].ItemId)
    assert.same(5, GameCfg.Quest.Steps[2].Need)
    assert.same('starterRod', GameCfg.Quest.Steps[3].ItemId)
    assert.same('fish', GameCfg.Quest.Steps[9].Category)

    local coin_before = world.data.data.coin
    local item_bar_before = #world.data.data.containers[GameCfg.Items.ContainerId.ItemBar]
    local backpack_before = #world.data.data.containers[GameCfg.Items.ContainerId.Backpack]

    -- 第一步：逐只拾取 4 只蚯蚓仍停在第 1 步，第 5 只推进到第 2 步。
    for i = 1, 4 do
      assert.is_true(world:notify('PickBait', { itemId = 'worm', count = 1, eventId = 'p-' .. i }))
      assert.same(1, world.data.extra.quest.step)
      assert.same(i, world.data.extra.quest.count)
    end
    assert.is_true(world:notify('PickBait', { itemId = 'worm', count = 1, eventId = 'p-5' }))
    assert.same(2, world.data.extra.quest.step)

    -- 第二步：逐只喂食 4 只蚯蚓仍停在第 2 步，第 5 只推进到第 3 步。
    for i = 1, 4 do
      assert.is_true(world:notify('Feed', { itemId = 'worm', count = 1, eventId = 'f-' .. i }))
      assert.same(2, world.data.extra.quest.step)
      assert.same(i, world.data.extra.quest.count)
    end
    assert.is_true(world:notify('Feed', { itemId = 'worm', count = 1, eventId = 'f-5' }))
    assert.same(3, world.data.extra.quest.step)

    -- 第三至九步按顺序推进完成。
    assert.is_true(world:notify('Buy', { itemId = 'starterRod', eventId = 'buy-1' }))
    assert.same(4, world.data.extra.quest.step)
    assert.is_true(world:notify('EquipBait', { itemId = 'worm', eventId = 'equip-1' }))
    assert.same(5, world.data.extra.quest.step)
    assert.is_true(world:notify('CastWater', { eventId = 'cast-1' }))
    assert.same(6, world.data.extra.quest.step)
    assert.is_true(world:landing('bass', 1, 1701))
    assert.same(7, world.data.extra.quest.step)
    assert.is_true(world:notify('DropShore', { itemId = 'bass', eventId = 'drop-1' }))
    assert.same(8, world.data.extra.quest.step)
    assert.is_true(world:notify('Kill', { itemId = 'bass', eventId = 'kill-1' }))
    assert.same(9, world.data.extra.quest.step)
    assert.is_true(world:notify('Feed', { category = 'fish', eventId = 'feed-fish-1' }))
    assert.same(#GameCfg.Quest.Steps + 1, world.data.extra.quest.step)

    -- 17-03：引导完成不发放任何表外金币或物品奖励。
    assert.same(coin_before, world.data.data.coin)
    assert.same(item_bar_before, #world.data.data.containers[GameCfg.Items.ContainerId.ItemBar])
    assert.same(backpack_before, #world.data.data.containers[GameCfg.Items.ContainerId.Backpack])
    assert.same(0, next(world.data.data.weapons) and 1 or 0)
  end)

  it('17-04 新手任务进度写入存档，退出重进后不丢失且可继续推进', function()
    assert.is_true(world:notify('PickBait', { itemId = 'worm', count = 5, eventId = 'save-p-1' }))
    assert.is_true(world:notify('Feed', { itemId = 'worm', count = 3, eventId = 'save-f-1' }))
    assert.same(2, world.data.extra.quest.step)
    assert.same(3, world.data.extra.quest.count)

    world:persist_ready()
    world:reconnect()
    assert.same(2, world.data.extra.quest.step)
    assert.same(3, world.data.extra.quest.count)

    -- 重进后继续喂食 2 只蚯蚓即可推进到第 3 步。
    assert.is_true(world:notify('Feed', { itemId = 'worm', count = 2, eventId = 'save-f-2' }))
    assert.same(3, world.data.extra.quest.step)
  end)

  it('17-05 重复执行已完成步骤不回退，提前执行后续步骤不跳步', function()
    assert.is_true(world:notify('PickBait', { itemId = 'worm', count = 5, eventId = 'ord-p-1' }))
    assert.is_true(world:notify('Feed', { itemId = 'worm', count = 5, eventId = 'ord-f-1' }))
    assert.same(3, world.data.extra.quest.step)

    -- 重复执行第 1、2 步不回退也不前进。
    assert.is_false(world:notify('PickBait', { itemId = 'worm', count = 5, eventId = 'ord-p-2' }))
    assert.is_false(world:notify('Feed', { itemId = 'worm', count = 5, eventId = 'ord-f-2' }))
    assert.same(3, world.data.extra.quest.step)

    -- 提前执行第 5 步（抛竿）与第 8 步（击杀）不跳过第 3 步。
    assert.is_false(world:notify('CastWater', { eventId = 'ord-cast-early' }))
    assert.is_false(world:notify('Kill', { itemId = 'bass', eventId = 'ord-kill-early' }))
    assert.same(3, world.data.extra.quest.step)
  end)

  it('17-06 / 17-07 新档不发调试资源，且初始金币加 5 只蚯蚓售价恰好等于新手鱼竿 5 金币', function()
    GameCfg.Debug = { Enabled = false }
    local PlayerData = require('server.rules.player_data')
    local fresh = PlayerData.new({ UserId = 170601, SetAttribute = function() end }, function() end)
    fresh:init()

    -- 17-06：新档无调试金币、物品栏、背包、鱼饵或武器。
    assert.same(0, fresh.data.coin)
    assert.same(0, #fresh.data.containers[GameCfg.Items.ContainerId.ItemBar])
    assert.same(0, #fresh.data.containers[GameCfg.Items.ContainerId.Backpack])
    assert.is_nil(next(fresh.data.Bait))
    assert.is_nil(next(fresh.data.weapons))

    -- 17-07：新手鱼竿售价 5 金币，初始金币 + 5 只蚯蚓回收价恰好等于 5 金币。
    local starter_price
    for _, item in ipairs(GameCfg.Shop.Catalog or {}) do
      if item.itemKey == GameCfg.Items.Id.StarterRod then
        starter_price = item.price
        break
      end
    end
    assert.same(5, starter_price, '新手鱼竿售价必须为 5 金币')
    local worm_price = GameCfg.Interact.Fisherman.BaitPrice[GameCfg.Items.Id.Worm]
    assert.same(1, worm_price)
    assert.same(starter_price, fresh.data.coin + 5 * worm_price)
  end)
end)

describe('条款 17-08～17-14：开场剧情、七区 NPC 对话与兜底呈现边界', function()
  local world, client, old_vector, old_color, old_story_id

  before_each(function()
    old_vector, old_color = rawget(_G, 'Vector2'), rawget(_G, 'Color')
    old_story_id = GameCfg.Story.StoryId
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    world = EconomyWorld.new()
    client = mount_story_client()
  end)

  after_each(function()
    if client and client.view then client.view:dispose() end
    if world then world:tear_down() end
    GameCfg.Story.StoryId = old_story_id
    _G.Vector2, _G.Color = old_vector, old_color
    world, client = nil, nil
  end)

  it('17-08 / 17-09 / 17-13 开场以正式对话界面呈现、支持跳过，资源缺失时以可读对话兜底不中断', function()
    -- 资源缺失（StoryId = nil）时服务端下发可读兜底 StoryNotice，客户端挂载正式对话框 ScreenStory。
    GameCfg.Story.StoryId = nil
    world:clear_events()
    world:request('RequestStory')
    local notice = world:last_result('StoryNotice')
    assert.is_table(notice)
    assert.same('opening', notice.read_key)
    assert.is_true(type(notice.title) == 'string' and #notice.title > 0)
    assert.is_true(type(notice.lines) == 'table' and #notice.lines > 0)
    assert.is_nil(notice.title:find('TODO', 1, true), '开场标题不得为占位文本')
    assert.is_nil(notice.lines[1]:find('TODO', 1, true), '开场正文不得为占位文本')

    -- 客户端收到 StoryNotice 后呈现正式对话界面（ScreenStory），不退化为消息/聊天日志。
    client.writer:ingest_event('StoryNotice', notice)
    local screen = child(client.root, 'ScreenStory')
    assert.is_not_nil(screen, '开场必须以对话界面 ScreenStory 呈现')
    assert.is_true(#child(client.root, 'DialogueTitle').Text > 0)
    assert.is_true(#child(client.root, 'DialogueBody').Text > 0)
    local msg_label = child(client.root, 'LabelMessage')
    assert.same('', msg_label and msg_label.Text or '', '开场不得退化为消息日志代替对话界面')

    -- 17-09：点击跳过按钮立即上报已读意图，服务端确认后关闭对话框不中断流程。
    local skip_btn = child(client.root, 'BtnDialogueSkip')
    assert.is_not_nil(skip_btn, '开场对话必须提供跳过按钮')
    Eui.click(skip_btn)
    assert.same({ action = 'read', read_key = 'opening' }, client.sent.story[1])
    world:request('StoryRead', client.sent.story[1])
    local state = world:last_result('StoryState')
    assert.is_true(state and state.read)
    client.writer:ingest_event('StoryState', state)
    assert.is_nil(child(client.root, 'ScreenStory'))
  end)

  it('17-10 已读完或被跳过的开场对话写入存档，重进后不再重复强迫播放', function()
    world:clear_events()
    world:request('RequestStory')
    assert.is_not_nil(world:last_result('StoryNotice'))
    world:request('StoryRead', { action = 'read', read_key = 'opening' })
    assert.is_true(world.data.extra.story.read.opening)

    world:persist_ready()
    world:reconnect()
    world:clear_events()
    world:request('RequestStory')
    assert.is_nil(world:last_result('StoryNotice'), '已读重进后不得再次强迫弹出开场对话')
  end)

  it('17-11 / 17-12 七区 NPC 对话逐一解释当地信物链，并说明本区抽奖与烧烤入口', function()
    local snap = ZoneFixtures.snapshot(GameCfg)
    assert.same(7, #GameCfg.Zones)

    local function item_name(id)
      local ach = type(id) == 'string' and id:match('^achievement%.(.+)$')
      if ach then return GameCfg.Achievements[ach].Name end
      return GameCfg.Items.Definitions[id].Name
    end

    for _, zone in ipairs(GameCfg.Zones) do
      local text = NpcDialogue.describe(zone.Id, snap)
      assert.is_true(type(text) == 'string' and #text > 0, zone.Id .. ' 缺少 NPC 对话')
      assert.is_truthy(text:find(zone.Name, 1, true), zone.Id .. ' 对话未提及本区名称')

      local chain, npc
      for _, row in ipairs(GameCfg.Content.Exchanges) do
        if row.ZoneId == zone.Id then chain = row break end
      end
      for _, row in ipairs(GameCfg.Interact.Fishermen) do
        if row.ZoneId == zone.Id then npc = row break end
      end
      assert.is_not_nil(chain, zone.Id .. ' 缺少信物链配置')
      assert.is_not_nil(npc, zone.Id .. ' 缺少钓鱼佬兑换配置')

      -- 17-11：逐一解释精英信物 -> 首领饵、首领信物 -> 船票/通关成就。
      assert.is_truthy(text:find(item_name(chain.EliteToken), 1, true), zone.Id .. ' 未说明精英信物')
      assert.is_truthy(text:find(item_name(npc.Exchange[chain.EliteToken]), 1, true), zone.Id .. ' 未说明精英信物兑换产物')
      assert.is_truthy(text:find(item_name(chain.BossToken), 1, true), zone.Id .. ' 未说明首领信物')
      assert.is_truthy(text:find(item_name(npc.Exchange[chain.BossToken]), 1, true), zone.Id .. ' 未说明首领信物兑换产物')

      -- 17-12：说明本区烧烤入口与抽奖入口规则。
      assert.is_truthy(text:find('烧烤点', 1, true), zone.Id .. ' 未说明烧烤点情况')
      assert.is_truthy(text:find('抽奖', 1, true), zone.Id .. ' 未说明抽奖规则')
    end
  end)

  it('17-14 正式剧情不得仅凭 StartStory 调用成功判定完成，须有呈现信号或兜底确认', function()
    local PlayerStory = require('server.gameplay.player_tree.story')
    GameCfg.Story.StoryId = 'story_opening_formal'

    local started_calls = 0
    local notices = {}
    local now = 100
    local player = { UserId = 171401, Name = 'story_p' }
    local data = { Player = player, inited = true, extra = { story = { read = {} } } }
    local story_service = {
      OnStoryStart = signal(),
      OnStoryEnd = signal(),
      OnStorySkip = signal(),
      StartStory = function(_, target, sid)
        started_calls = started_calls + 1
        assert.same(player, target)
        assert.same('story_opening_formal', sid)
        return true
      end,
    }
    local session = setmetatable({
      States = {}, requested = {},
      player_data = { get_data_inst = function() return data end },
      Save = {
        next_operation = function() return { id = '171401:1' } end,
        execute = function(_, _, draft, _, transform, done)
          local result = transform(draft)
          if done then done(true, result) end
          return true
        end,
      },
      service = story_service,
      players_service = { GetPlayers = function() return { player } end },
      World = { GetServerTime = function() return now end },
      remote = {
        get_re = function(_, name)
          return {
            FireClient = function(_, _, payload)
              notices[name] = notices[name] or {}
              notices[name][#notices[name] + 1] = payload
            end,
          }
        end,
      },
    }, { __index = PlayerStory })

    -- 仅 StartStory 返回成功、无呈现信号时：不得记为已读。
    session:begin(player)
    assert.same(1, started_calls)
    assert.same('pending', session.States[player.UserId].phase)
    assert.is_nil(data.extra.story.read.opening, '仅凭 StartStory 成功不得判定剧情已完成')

    -- 超过 StartTimeoutSec 仍无 OnStoryStart 呈现信号时：自动降级为可读兜底对话，仍不记已完成。
    now = now + GameCfg.Story.StartTimeoutSec + 1
    session:update()
    assert.same('fallback', session.States[player.UserId].phase)
    assert.is_table(notices.StoryNotice)
    assert.same(1, #notices.StoryNotice)
    assert.is_nil(data.extra.story.read.opening, '未收到呈现结束或玩家确认前不得记已读')

    -- 另起会话：收到正式跳过信号 OnStorySkip（呈现证据）后才落账已读。
    session.States[player.UserId] = nil
    session:begin(player)
    session:on_signal('OnStoryStart', player, 'story_opening_formal')
    assert.same('started', session.States[player.UserId].phase)
    session:on_signal('OnStorySkip', player, 'story_opening_formal')
    assert.is_true(data.extra.story.read.opening, '收到 OnStorySkip 呈现证据后应落账已读')
  end)
end)

describe('条款 17-15～17-16 / 17-19～17-22：平台占位配置、适配层与生产边界', function()
  local world, saved

  before_each(function()
    world = EconomyWorld.new()
    local coin_page = GameCfg.Platform.Placeholder.CoinPage
    saved = {
      debug = GameCfg.Debug.Enabled,
      placeholder_enabled = GameCfg.Platform.Placeholder.Enabled,
      allow_in_publish = GameCfg.Platform.Placeholder.AllowInPublish,
      coin_per_unit = coin_page.CoinPerUnit,
      first_offer_id = coin_page.Offers[1].goodsId,
      ad_revive_id = GameCfg.Platform.Placeholder.Ads.revive,
    }
  end)

  after_each(function()
    local coin_page = GameCfg.Platform.Placeholder.CoinPage
    GameCfg.Debug.Enabled = saved.debug
    GameCfg.Platform.Placeholder.Enabled = saved.placeholder_enabled
    GameCfg.Platform.Placeholder.AllowInPublish = saved.allow_in_publish
    coin_page.CoinPerUnit = saved.coin_per_unit
    coin_page.Offers[1].goodsId = saved.first_offer_id
    GameCfg.Platform.Placeholder.Ads.revive = saved.ad_revive_id
    if world then world:tear_down() end
    world = nil
  end)

  it('17-15 地图商店使用共享配置的占位汇率与占位商品 ID 走通兑换，替换配置不改判定', function()
    GameCfg.Debug.Enabled = true
    GameCfg.Platform.Placeholder.Enabled = true

    local offer = GameCfg.Platform.Placeholder.CoinPage.Offers[1]
    assert.is_true(world:platform_action({ action = 'OpenCoinShop' }))
    local page = world:last_result('PlatformResult')
    assert.is_true(page.ok)
    assert.same('CoinShop', page.action)
    assert.same(offer.goodsId, page.offers[1].goodsId)
    assert.same(offer.price * saved.coin_per_unit, page.offers[1].coin)

    -- 仅替换共享配置中的商品 ID 与汇率，不改业务判定代码即可按新参数生效。
    GameCfg.Platform.Placeholder.CoinPage.CoinPerUnit = 250
    offer.goodsId = 'formal.goods.coin.pouch.v2'
    assert.is_true(world:platform_action({ action = 'BuyCoin', goods = offer.key, seq = 1 }))
    local flow = world:last_result('PlatformResult')
    assert.same('PlaceholderFlow', flow.action)
    assert.is_true(flow.open)
    assert.same('formal.goods.coin.pouch.v2', flow.goodsId)
    assert.same(offer.price * 250, flow.coin)
    assert.is_true(world.platform:resolve_placeholder(world.player, 'cancel'))
  end)

  it('17-16 广告位使用共享配置的占位标识走通广告路径，替换配置即生效', function()
    GameCfg.Debug.Enabled = true
    GameCfg.Platform.Placeholder.Enabled = true

    assert.is_true(world.platform:show_ad(world.player, 'revive', 'revive', function() end))
    local opened = world:last_result('PlatformResult')
    assert.same('PlaceholderFlow', opened.action)
    assert.same('ad', opened.kind)
    assert.same(saved.ad_revive_id, opened.goodsId)
    assert.is_true(world.platform:resolve_placeholder(world.player, 'cancel'))

    -- 替换共享配置中的广告位标识后，适配层直接按新标识打开。
    GameCfg.Platform.Placeholder.Ads.revive = 'formal.ad.revive.v2'
    assert.is_true(world.platform:show_ad(world.player, 'revive', 'revive', function() end))
    local updated = world:last_result('PlatformResult')
    assert.same('formal.ad.revive.v2', updated.goodsId)
    assert.is_true(world.platform:resolve_placeholder(world.player, 'cancel'))
  end)

  it('17-19 占位资产只补齐显示字段，不改动任何玩法判定参数且不覆盖正式交付字段', function()
    local mock_cfg = {
      Fish = {
        bass = { Id = 'bass', Tier = 'normal', BaseWeight = 2, Health = 40, Price = 10 },
        formalFish = { Id = 'formalFish', Tier = 'boss', BaseWeight = 80, Health = 500, VisualColor = { 1, 2, 3, 255 } },
      },
      Items = {
        Definitions = {
          bass = { Name = '鲈鱼', Type = '食物', Price = 10, EatPercent = 15 },
          starterRod = { Name = '新手鱼竿', Type = '鱼竿', Price = 5, ReelPower = 1 },
          formalRod = { Name = '正式鱼竿', Type = '鱼竿', Price = 99, Icon = 'formal://image/9999' },
        },
      },
    }
    PlaceholderAssets.apply(mock_cfg)

    -- 显示字段被补齐。
    assert.is_table(mock_cfg.Fish.bass.VisualColor)
    assert.is_string(mock_cfg.Items.Definitions.bass.Icon)
    assert.is_table(mock_cfg.Items.Definitions.starterRod.Visual)

    -- 玩法判定参数丝毫未动。
    assert.same(2, mock_cfg.Fish.bass.BaseWeight)
    assert.same(40, mock_cfg.Fish.bass.Health)
    assert.same(10, mock_cfg.Items.Definitions.bass.Price)
    assert.same(15, mock_cfg.Items.Definitions.bass.EatPercent)
    assert.same(5, mock_cfg.Items.Definitions.starterRod.Price)
    assert.same(1, mock_cfg.Items.Definitions.starterRod.ReelPower)

    -- 已交付的正式字段不被占位覆盖。
    assert.same({ 1, 2, 3, 255 }, mock_cfg.Fish.formalFish.VisualColor)
    assert.same('formal://image/9999', mock_cfg.Items.Definitions.formalRod.Icon)
  end)

  it('17-20 / 17-21 支付、广告与全服纪录均经可替换适配层，编辑器试玩与模拟环境不发放真实付费权益', function()
    GameCfg.Debug.Enabled = true
    GameCfg.Platform.Placeholder.Enabled = true

    local item_id = GameCfg.Survival.AdrenalineItemId
    local count_before = world.data:item_count(item_id)
    local coin_before = world.data.data.coin

    -- 1. 支付经适配层进入占位 flow，提示不发放真实付费权益，取消不改库存/金币。
    assert.is_true(world:platform_action({ action = 'Purchase', goods = 'adrenaline1', seq = 1 }))
    local pay_flow = world:last_result('PlatformResult')
    assert.same('PlaceholderFlow', pay_flow.action)
    assert.is_truthy(tostring(pay_flow.notice):find('不发放真实付费权益', 1, true))
    assert.is_true(world.platform:resolve_placeholder(world.player, 'cancel'))
    assert.same(count_before, world.data:item_count(item_id))
    assert.same(coin_before, world.data.data.coin)

    -- 2. 广告经适配层进入占位 flow，同样明确标注不发放真实付费权益。
    assert.is_true(world.platform:show_ad(world.player, 'revive', 'revive', function() end))
    local ad_flow = world:last_result('PlatformResult')
    assert.same('PlaceholderFlow', ad_flow.action)
    assert.is_truthy(tostring(ad_flow.notice):find('不发放真实付费权益', 1, true))
    assert.is_true(world.platform:resolve_placeholder(world.player, 'cancel'))

    -- 3. 全服纪录经适配层读写；平台不可读时明确返回 unavailable，不伪造全服纪录。
    world.failRecordReads = true
    world:request('RecordsRequest', { fishId = 'bass', seq = 1 })
    assert.same('unavailable', world:last_result('RecordsState').state)
  end)

  it('17-22 模拟与占位环境绝不作为生产环境的后备降级路径', function()
    -- 生产态（Debug.Enabled = false 且 AllowInPublish = false）：即使 Placeholder.Enabled = true，
    -- 真实平台未接入时也必须直接拒绝，不得降级回落到占位或测试通道。
    GameCfg.Debug.Enabled = false
    GameCfg.Platform.Placeholder.Enabled = true
    GameCfg.Platform.Placeholder.AllowInPublish = false

    local can_buy, buy_reason = world.platform:can_purchase(world.player, 'adrenaline1')
    assert.is_false(can_buy)
    assert.same('not_open', buy_reason)

    assert.is_true(world:platform_action({ action = 'Purchase', goods = 'adrenaline1', seq = 1 }))
    local pay_reply = world:last_result('PlatformResult')
    assert.is_false(pay_reply.ok)
    assert.same('not_open', pay_reply.reason)
    assert.is_false(world.platform:has_flow(world.player), '生产态不得回落到占位/测试 flow')

    local ad_ok, ad_reason = world.platform:show_ad(world.player, 'revive', 'revive', function()
      error('生产态不得降级到占位广告')
    end)
    assert.is_false(ad_ok)
    assert.same('not_open', ad_reason)
    assert.is_false(world.platform:has_flow(world.player))
  end)
end)
