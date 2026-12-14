local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root")
local BlindboxView = require("client.views.blindbox")
local CompendiumView = require("client.views.compendium")
local UnifiedMenuView = require("client.views.unified_menu")
local Eui = require("tests.support.eui_double")

local function child(root, name)
  return root:FindFirstChild(name, true)
end

local function count_occurrences(text, needle)
  local count, pos = 0, 1
  while true do
    local found = string.find(text, needle, pos, true)
    if not found then return count end
    count = count + 1
    pos = found + #needle
  end
end

describe("Issue #423：盲盒跨面板持久序号与图鉴全服纪录去重前缀", function()
  local root, store, writer, view, sent, old_vector, old_color

  before_each(function()
    old_vector, old_color = rawget(_G, "Vector2"), rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
    sent = { blindbox = {}, records = {} }
    store, writer = ClientStore.new()
    root = Eui.node({ Name = "UIRoot" })
    view = RootView.mount(root, store, {
      services = {
        get_device_resolution = function() return { x = 1920, y = 1080 } end,
        open_modal = function(id, payload) writer:open_modal(id, payload) end,
        close_modal = function(id) writer:close_modal(id) end,
        set_menu_tab = function(tab) writer:set_menu_tab(tab) end,
        clear_red_dot = function(key) writer:clear_red_dot(key) end,
        send_blindbox = function(payload) sent.blindbox[#sent.blindbox + 1] = payload end,
        request_records = function(fish_id) sent.records[#sent.records + 1] = fish_id end,
      },
      modals = {
        menu = UnifiedMenuView.modal_spec(),
        blindbox = BlindboxView.modal_spec(),
        compendium = CompendiumView.modal_spec(),
      },
      create_node = function(kind, props)
        return Eui.node({
          Kind = kind,
          Name = props and props.Name,
          Parent = props and props.Parent,
          Visible = props and props.Visible ~= false,
          Text = props and (props.Text or props.ButtonText) or "",
          Position = props and props.Position,
          Size = props and props.Size,
          TouchEnabled = kind == "EUIButton",
        })
      end,
    })
  end)

  after_each(function()
    if view then view:dispose() end
    _G.Vector2, _G.Color = old_vector, old_color
  end)

  it("盲盒关闭重开面板后序号严格单调递增，重连后归位 seq=1", function()
    writer:open_modal("blindbox")
    local first_panel = child(root, "PanelUnifiedMenu")
    assert.is_not_nil(first_panel)

    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 1 }, sent.blindbox[1])

    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 1,
      pityAfter = 1,
      operation = { id = "op-1" },
      draws = { { itemKey = "item7", itemName = "七号鱼饵" } },
    })

    writer:close_modal("blindbox")
    assert.is_true(first_panel.Destroyed)

    writer:open_modal("blindbox")
    local second_panel = child(root, "PanelUnifiedMenu")
    assert.is_not_nil(second_panel)

    Eui.click(child(root, "BtnBlindboxTen"))
    assert.same({ action = "Draw", count = 10, seq = 2 }, sent.blindbox[2])

    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 2,
      pityAfter = 2,
      operation = { id = "op-2" },
      draws = { { itemKey = "item7", itemName = "七号鱼饵" } },
    })

    writer:close_modal("blindbox")
    assert.is_true(second_panel.Destroyed)

    writer:open_modal("blindbox")
    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 3 }, sent.blindbox[3])

    writer:reset_session("reconnect")
    writer:open_modal("blindbox")
    Eui.click(child(root, "BtnBlindboxSingle"))
    assert.same({ action = "Draw", count = 1, seq = 1 }, sent.blindbox[4])
  end)

  it("盲盒收到 State 回包带 recovery.seq 时抬升会话序号", function()
    writer:open_modal("blindbox")
    writer:ingest_event("BlindboxResult", {
      ok = true,
      action = "State",
      pity = 3,
      recovery = { seq = 8, requestId = "tok:blindbox:8", reason = "pending" },
    })
    writer:ingest_event("BlindboxResult", {
      ok = true,
      seq = 8,
      pityAfter = 4,
      operation = { id = "op-8" },
      draws = { { itemKey = "item7" } },
    })

    Eui.click(child(root, "BtnBlindboxTen"))
    assert.same({ action = "Draw", count = 10, seq = 9 }, sent.blindbox[1])
  end)

  it("图鉴详情在未取得数据、尚无纪录、已有纪录及过期状态下均只显示单次全服纪录前缀", function()
    writer:open_modal("compendium")
    writer:ingest_event("CompendiumState", {
      state = "ready",
      unlocked = { bass = true },
      weights = { bass = 12.5 },
      total = 1,
    })
    Eui.click(child(root, "BtnCompendiumFish_bass"))

    -- 1. 初始未取得数据（record == nil）
    local detail_nil = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_nil, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_nil, "全服纪录："))
    assert.matches("全服纪录：未取得数据", detail_nil, 1, true)

    -- 2. 服务不可用（unavailable）
    writer:ingest_event("RecordsState", { seq = 1, fishId = "bass", state = "unavailable" })
    local detail_unavail = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_unavail, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_unavail, "全服纪录："))
    assert.matches("全服纪录：未取得数据", detail_unavail, 1, true)

    -- 3. 尚无纪录（missing）
    writer:ingest_event("RecordsState", { seq = 2, fishId = "bass", state = "missing" })
    local detail_missing = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_missing, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_missing, "全服纪录："))
    assert.matches("全服纪录：未取得数据", detail_missing, 1, true)

    -- 4. 已有纪录（ok）
    writer:ingest_event("RecordsState", {
      seq = 3,
      fishId = "bass",
      state = "ok",
      weight = 20,
      holder = "纪录保持者",
      userId = 9,
    })
    local detail_ok = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_ok, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_ok, "全服纪录："))
    assert.matches("全服纪录：20.00 kg（纪录保持者）", detail_ok, 1, true)

    -- 5. 已有纪录带过期标记（ok + stale）
    writer:ingest_event("RecordsState", {
      seq = 4,
      fishId = "bass",
      state = "ok",
      weight = 20,
      holder = "纪录保持者",
      userId = 9,
      stale = true,
    })
    local detail_stale = child(root, "LabelCompendiumDetail").Text
    assert.is_nil(string.find(detail_stale, "全服纪录：全服纪录：", 1, true))
    assert.equals(1, count_occurrences(detail_stale, "全服纪录："))
    assert.matches("全服纪录：20.00 kg（纪录保持者）", detail_stale, 1, true)
    assert.is_nil(string.find(detail_stale, "数据可能过期", 1, true))
  end)
end)

describe("ClientStore 边界契约（空间/队伍/告警/商店/绑定/有序事件）", function()
  local GameCfg = require("common.rules.game_cfg")
  local function new_store(now) return ClientStore.new({ initial_now = now or 100 }) end

  it("场景边界缺角或含非有限数都不判命中，位置非法时空间状态保持不变", function()
    local store, writer = new_store()
    local zone = assert(GameCfg.Zones[1])
    local nan = 0 / 0
    local zones = { [zone.Id] = { Boundary = { MinX = -50, MaxX = 50, MinZ = -50, MaxZ = 50 } } }
    assert.is_true(writer:update_spatial({ x = 0, y = 3, z = 0 }, zones))
    assert.same({ zone.Id, zone.Name }, { store.zone_id:now(), store.zone_name:now() })

    assert.is_true(writer:update_spatial({ x = 999, y = 3, z = 0 }, zones))
    assert.is_nil(store.zone_id:now())
    assert.is_nil(store.zone_name:now())

    for _, bad_boundary in ipairs({
      { MinX = -50, MaxX = 50, MinZ = -50 },
      { MinX = nan, MaxX = 50, MinZ = -50, MaxZ = 50 },
    }) do
      zones[zone.Id] = { Boundary = bad_boundary }
      assert.is_true(writer:update_spatial({ x = 0, y = 3, z = 0 }, zones))
      assert.is_nil(store.zone_id:now())
    end

    assert.is_true(writer:update_spatial(nil, zones))
    assert.is_nil(store.position:now())
    assert.is_nil(store.zone_id:now())
    assert.is_false(writer:update_spatial({ x = nan, y = 3, z = 0 }, zones))
    assert.is_false(writer:update_spatial({ x = 0, y = 3, z = nan }, zones))
    assert.is_nil(store.position:now())
  end)

  it("队友与邀请逐项校验：任一项非法整条丢弃，缺省字段按默认值补齐", function()
    local store, writer = new_store()
    assert.is_true(writer:ingest_event("SquadState", {
      state = "squad", squadId = 7, notice = 1,
      members = { { userId = 11, name = "甲", health = 120, max_health = 300, self = true } },
    }))
    local squad = store.squad:now()
    assert.same({ "squad", 7, "alive", true }, { squad.state, squad.squadId, squad.members[1].phase, squad.members[1].self })
    assert.is_nil(squad.notice)
    assert.is_nil(squad.invite)

    local nan = 0 / 0
    for i, payload in ipairs({
      { state = "squad", squadId = 7, members = { { userId = "11", name = "甲" } } },
      { state = "squad", squadId = 7, members = { { userId = 11 } } },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲", health = nan } } },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲", max_health = math.huge } } },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲", phase = "swimming" } } },
      { state = "squad", squadId = 7, members = {} },
      { state = "squad", members = { { userId = 11, name = "甲" } } },
      { state = "solo", squadId = 7, members = {} },
      { state = "none", members = "队员" },
      { state = "squad", squadId = 7, members = { { userId = 11, name = "甲" }, { userId = 12 } } },
      "队伍",
      { state = "none", members = {}, invite = { fromUserId = 9 } },
      { state = "none", members = {}, invite = { fromUserId = 9, expiresInSec = -1 } },
      { state = "none", members = {}, invite = { fromUserId = 9, expiresInSec = 30, expiresAt = "soon" } },
    }) do
      assert.is_false(writer:ingest_event("SquadState", payload), "第 " .. i .. " 条非法队伍快照被放行")
      assert.equals(11, store.squad:now().members[1].userId)
    end

    assert.is_true(writer:ingest_event("SquadState", {
      state = "none", members = {}, invite = { fromUserId = 9, fromName = 1, expiresInSec = 30 },
    }))
    local invited = store.squad:now()
    assert.same({ "none", 9, 30 }, { invited.state, invited.invite.fromUserId, invited.invite.expiresInSec })
    assert.is_nil(invited.invite.fromName)
    assert.is_nil(invited.invite.expiresAt)
  end)

  it("咬钩告警：几何不全不写入，clear 未命中不产生空表，过期清理与空战 ownerFishId 透传", function()
    local store, writer = new_store(100)
    local function lock_payload(fish_id, overrides)
      local p = { kind = "lock", fishId = fish_id, position = { x = 1, y = 0, z = 2 }, yaw = 0, range = 12, duration = 1 }
      for k, v in pairs(overrides or {}) do p[k] = v end
      return p
    end

    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(3)))
    local w3 = store.world_warnings:now()["3"]
    assert.same({ 101, 100, 1 }, { w3.expires_at, w3.started_at, w3.position.x })

    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(3, { range = 20 })))
    assert.equals(20, store.world_warnings:now()["3"].range)

    for i, payload in ipairs({
      lock_payload(0), lock_payload(1.5), lock_payload("3"),
      lock_payload(4, { width = 0 }), lock_payload(4, { width = -1 }),
      lock_payload(4, { position = { x = 1, y = 0 } }), lock_payload(4, { position = "岸边" }),
      lock_payload(4, { yaw = 0 / 0 }), lock_payload(4, { range = 0 }),
      lock_payload(4, { duration = 0 }), lock_payload(4, { kind = "warn" }), "告警",
    }) do
      assert.is_true(writer:ingest_event("GarBiteNotice", payload))
      assert.is_nil(store.world_warnings:now()["4"], "第 " .. i .. " 条非法告警被写入")
    end
    assert.equals(20, store.world_warnings:now()["3"].range)

    assert.is_true(writer:ingest_event("GarBiteNotice", { kind = "clear", fishId = 8 }))
    assert.is_nil(store.world_warnings:now()["8"])
    assert.is_true(writer:ingest_event("GarBiteNotice", { kind = "clear", fishId = 3 }))
    assert.is_nil(store.world_warnings:now()["3"])

    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(5)))
    assert.is_not_nil(store.world_warnings:now()["5"])
    writer:step_clock(5, 106)
    assert.is_nil(store.world_warnings:now()["5"])

    assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(-1, { ownerFishId = 42, move = "airDive" })))
    assert.equals(42, store.world_warnings:now()["-1"].ownerFishId)
    for _, bad_owner in ipairs({ 0 / 0, math.huge, -math.huge, "42" }) do
      assert.is_true(writer:ingest_event("GarBiteNotice", lock_payload(-2, { ownerFishId = bad_owner })))
      assert.is_nil(store.world_warnings:now()["-2"].ownerFishId)
    end
  end)

  it("商店回执：同编号购买累加、升级等级只涨不跌、金币非有限数不写", function()
    local store, writer = new_store()
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, number = "item11", coinAfter = 99.7 }))
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, number = "item11", coinAfter = 98 }))
    assert.same({ 2, 0, 98 }, { store.shop:now().purchases.item11, store.shop:now().upgrade_level, store.coin:now() })

    assert.is_true(writer:ingest_event("ShopResult", { ok = false, number = "item12", coinAfter = 97 }))
    assert.is_nil(store.shop:now().purchases.item12)
    assert.equals(97, store.coin:now())

    assert.is_true(writer:ingest_event("ShopResult", { ok = true, kind = "Rod", level = 2 }))
    assert.is_true(writer:ingest_event("ShopResult", { ok = true, kind = "Rod", level = 1 }))
    assert.equals(2, store.shop:now().upgrade_levels.Rod)

    assert.is_true(writer:ingest_event("ShopResult", { ok = true, action = "UpgradeStorage", level = 4 }))
    assert.equals(4, store.shop:now().upgrade_level)

    assert.is_true(writer:ingest_event("ShopResult", { ok = true, number = "item13", coinAfter = 0 / 0 }))
    assert.same({ 1, 97 }, { store.shop:now().purchases.item13, store.coin:now() })

    assert.is_true(writer:ingest_event("ShopResult", "商店"))
    assert.same({ 1, 4 }, { store.shop:now().purchases.item13, store.shop:now().upgrade_level })
  end)

  it("玩家绑定与心跳：属性非数回落配置上限、换玩家断开旧连接、缺读取器不更新传感态", function()
    local store, writer = new_store()
    assert.has_error(function() writer:bind_host() end)
    local player_a, player_b = { UserId = 1 }, { UserId = 2 }
    local attrs = { Health = "abc", MaxHealth = "abc", Hunger = "abc", MaxHunger = "abc", Coin = "5" }
    local sigs, events = { [player_a] = {}, [player_b] = {} }, {}
    local function signal_of(player, key)
      sigs[player] = sigs[player] or {}
      sigs[player][key] = sigs[player][key] or Eui.Signal()
      return sigs[player][key]
    end
    local heartbeat, local_player = Eui.Signal(), player_a
    local binding = writer:bind_host({
      get_re = function(name)
        events[name] = events[name] or { OnClientEvent = Eui.Signal() }
        return events[name]
      end,
      heartbeat = heartbeat,
      get_server_time = function() return 100 end,
      get_local_player = function() return local_player end,
      read_player_attr = function(p, k) return p == player_a and attrs[k] or nil end,
      get_player_attr_signal = signal_of,
    })

    local v = store.vitals:now()
    assert.same({ GameCfg.Vitals.MaxHealth, GameCfg.Vitals.MaxHealth, GameCfg.Vitals.MaxHunger, GameCfg.Vitals.MaxHunger, 5 },
      { v.health, v.max_health, v.hunger, v.max_hunger, store.coin:now() })

    attrs.Health = "120"
    signal_of(player_a, "Health"):Fire()
    assert.same({ 120, GameCfg.Vitals.MaxHunger }, { store.vitals:now().health, store.vitals:now().hunger })
    attrs.Health = "abc"
    signal_of(player_a, "Health"):Fire()
    assert.equals(GameCfg.Vitals.MaxHealth, store.vitals:now().health)

    local_player = player_b
    heartbeat:Fire(0.1)
    assert.same({ 0, 0, 1, 1, player_b }, {
      signal_of(player_a, "Health"):Count(), signal_of(player_a, "Coin"):Count(),
      signal_of(player_b, "Health"):Count(), signal_of(player_b, "Coin"):Count(),
      binding.bound_player,
    })
    binding:dispose()
    assert.equals(0, signal_of(player_b, "Health"):Count())

    -- 缺读取器时不更新对应传感状态
    local store2, writer2 = new_store()
    local hb2 = Eui.Signal()
    local binding2 = writer2:bind_host({
      heartbeat = hb2,
      get_server_time = function() return nil end,
      get_local_position = function() return { x = 0, y = 3, z = 0 } end,
    })
    assert.equals(GameCfg.Vitals.MaxHealth, store2.vitals:now().health)
    hb2:Fire(0.1)
    assert.equals(0, store2.position:now().x)
    assert.is_nil(store2.zone_id:now())
    assert.is_nil(store2.local_character:now())
    assert.is_nil(store2.camera_distance:now())
    binding2.resolved.get_local_character = function() return { Name = "Char" } end
    hb2:Fire(0.1)
    assert.is_not_nil(store2.local_character:now())
    assert.is_nil(store2.camera_distance:now())
  end)

  it("ingest_event：空频道名、非表载荷与过期序号都不落地", function()
    local store, writer = new_store()
    for _, c in ipairs({ { "", 1 }, { nil, 1 }, { 42, {} } }) do
      assert.is_false(writer:ingest_event(c[1], c[2]))
    end
    assert.is_true(writer:ingest_event("CompendiumState", { seq = 5, total = 1 }))
    assert.equals(1, store.compendium:now().total)
    assert.is_false(writer:ingest_event("CompendiumState", { seq = 5, total = 2 }))
    assert.is_false(writer:ingest_event("CompendiumState", { seq = 4, total = 3 }))
    assert.equals(1, store.compendium:now().total)
    assert.is_true(writer:ingest_event("CompendiumState", { seq = 6, total = 4 }))
    assert.equals(4, store.compendium:now().total)

    assert.is_false(writer:ingest_event("CompendiumState", { seq = 7, unlocked = "全开" }))
    assert.is_false(writer:ingest_event("RecordsState", { seq = 1 }))
    assert.is_false(writer:ingest_event("LootState", "战利品"))
    assert.is_true(writer:ingest_event("NopeState", { a = 1 }))
    assert.is_true(store.connected:now())
  end)
end)
