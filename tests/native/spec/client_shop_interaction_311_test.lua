local GameCfg = require("common.rules.game_cfg")
local InteractPromptArbiter = require("client.views.interact_prompt_arbiter")
local ShopView = require("client.views.shop")
local FishermanView = require("client.views.fisherman")
local Eui = require("tests.support.eui_double")
local Host = require("tests.support.client_hud_host")

describe("客户端商店弹窗与场景气泡（#311）", function()
  Host.use_globals()
  local arbiter, snap

  before_each(function()
    snap = { ready = true, AnchorPositions = {} }
    arbiter = InteractPromptArbiter.new(nil, { snapshot = snap })
  end)

  after_each(function() arbiter = nil end)

  local function mount_shop(options)
    options = options or {}
    return Host.mount({
      initial_now = 1000,
      ui_coord = { interact_arbiter = options.arbiter },
      modals = { shop = ShopView.modal_spec(), shop_keeper = ShopView.keeper_dialogue_spec() },
      docks = { shop = ShopView.bubble_spec({ anchors = options.anchors or {} }) },
      services = { next_seq = options.next_seq, send_shop = options.send_shop },
    })
  end

  local function make_rescue_target(phase)
    local cur = phase
    return {
      UserId = 2, Character = { Position = { x = 0, y = 0, z = 0 } },
      GetAttribute = function(_, key) return key == "SurvivalPhase" and cur or nil end,
      set_phase = function(next_p) cur = next_p end,
    }
  end

  it("进入范围建商店气泡，点击开弹窗，切换弹窗和离开范围均对称回收", function()
    local stand = GameCfg.Shop.Stands[1]
    snap.AnchorPositions[stand.AnchorName] = { x = 0, y = 0, z = 0 }
    local env = mount_shop({
      arbiter = arbiter,
      anchors = { { stand = stand, name = stand.AnchorName, position = { x = 0, y = 0, z = 0 } } },
    })
    env:spatial({ x = 100, y = 0, z = 0 })
    assert.is_nil(env:child("SceneNodeShop_" .. stand.AnchorName))

    env:spatial({ x = 0, y = 0, z = 0 })
    assert.is_true(env:click("BtnShopEnter_" .. stand.AnchorName))
    assert.equals("shop_keeper", env.store.active_modal:now())
    assert.is_not_nil(env:child("PanelShopKeeper"))
    assert.is_true(env:click("BtnDialogueSkip"))
    assert.is_true(env:click("BtnShopKeeperBrowse"))
    local panel, close = env:child("PanelShop"), env:child("BtnShopClose")
    assert.is_not_nil(panel)
    assert.is_not_nil(close)

    env.writer:open_modal("other", {})
    assert.is_nil(env:child("PanelShop"))
    env:assert_cleaned({ panel, close }, false, "切换弹窗")

    env.writer:open_modal("shop", { stand = stand, bubbleKey = "shop:" .. stand.AnchorName })
    assert.is_not_nil(env:child("PanelShop"))
    env:spatial({ x = 100, y = 0, z = 0 })
    assert.is_nil(env:child("SceneNodeShop_" .. stand.AnchorName))
    assert.is_nil(env:child("PanelShop"))
    assert.is_nil(env.store.active_modal:now())
    env.root:Destroy()
  end)

  it("商品行保留货架等级与升级状态，详情购买只发商品编号", function()
    local sent, seq = {}, 40
    local stand = GameCfg.Shop.Stands[1]
    local env = mount_shop({
      send_shop = function(payload) sent[#sent + 1] = payload end,
      next_seq = function() seq = seq + 1 return seq end,
    })
    env.writer:set_coin(100)
    env.writer:open_modal("shop", { stand = stand })
    local goods = GameCfg.Shop.list_for_page(stand.Level, GameCfg.Shop.Pages[1], true)[1]
    local row = env:child("ShopRow1")
    assert.is_true(Eui.click(row))
    assert.equals(goods.Name, env:child("LabelShopDetailName").Text)
    assert.is_true(env:click("BtnShopBuyDetail"))
    assert.same({ action = "Buy", number = goods.Number, seq = 41 }, sent[#sent])
    assert.is_nil(sent[#sent].price)
    env.root:Destroy()
    assert.equals(0, row.OnClicked:Count())
  end)

  it("钓鱼佬气泡上行喂食，对话与确认弹窗互斥且按钮监听随切换断开", function()
    local npc = GameCfg.Interact.Fishermen[1]
    local anchor_name = npc.AnchorNames[1]
    snap.AnchorPositions[anchor_name] = { x = 0, y = 0, z = 0 }
    local sent, confirmed, seq = {}, nil, 80
    local env = Host.mount({
      initial_now = 1000,
      ui_coord = { interact_arbiter = arbiter },
      modals = { fisherman = FishermanView.modal_spec(), confirm = FishermanView.confirm_modal_spec() },
      docks = { fisherman = FishermanView.bubble_spec({ anchors = { { npc = npc, name = anchor_name, index = 1, position = { x = 0, y = 0, z = 0 } } } }) },
      services = {
        next_seq = function() seq = seq + 1 return seq end,
        send_interact = function(payload) sent[#sent + 1] = payload end,
      },
    })
    env:spatial({ x = 0, y = 0, z = 0 })
    local feed, talk = env:child("BtnFishermanFeed1_" .. anchor_name), env:child("BtnFishermanTalk1_" .. anchor_name)
    assert.is_true(Eui.click(feed))
    assert.same({ target = "fisherman", action = "Feed", seq = 81 }, sent[#sent])
    assert.is_true(Eui.click(talk))
    local dialog, dialog_skip = env:child("PanelFisherman"), env:child("BtnDialogueSkip")
    assert.is_not_nil(dialog)
    assert.is_not_nil(dialog_skip)

    env.writer:open_modal("confirm", { msg = "确认交付信物？", call_back = function(yes) confirmed = yes end })
    env:assert_cleaned({ dialog, dialog_skip }, false, "对话切确认弹窗")
    assert.is_not_nil(env:child("PanelConfirm"))
    assert.is_nil(env:child("DialogNoticeConfirm"))
    assert.is_true(env:click("BtnYes"))
    assert.is_true(confirmed)
    assert.is_nil(env.store.active_modal:now())
    env:spatial({ x = 100, y = 0, z = 0 })
    assert.is_nil(env:child("SceneNodeFisherman_1_" .. anchor_name))
    env.root:Destroy()
    assert.equals(0, feed.OnClicked:Count())
  end)

  it("抢救气泡按濒死状态与距离建拆，点击只上行目标玩家和操作身份", function()
    local me, target, sent, seq = { UserId = 1 }, make_rescue_target("downed"), {}, 90
    local players = { me, target }
    local shared = FishermanView.rescue_state({ get_players = function() return players end, get_local_player = function() return me end })
    local env = Host.mount({
      initial_now = 1000,
      hud = { FishermanView.rescue_driver_spec(shared) },
      docks = { rescue = FishermanView.rescue_bubble_spec(shared) },
      services = { next_seq = function() seq = seq + 1 return seq end, send_interact = function(payload) sent[#sent + 1] = payload end },
    })
    env:spatial({ x = 0, y = 0, z = 0 })
    env:advance(0.1)
    local rescue = env:child("BtnRescue2")
    assert.is_true(Eui.click(rescue))
    assert.same({ target = GameCfg.Rescue.Target, action = GameCfg.Rescue.Action, targetUserId = 2, seq = 91 }, sent[#sent])

    target.set_phase("rescuing")
    env:advance(0.1)
    assert.equals(rescue, env:child("BtnRescue2"))
    target.set_phase("alive")
    env:advance(0.1)
    assert.is_nil(env:child("BtnRescue2"))
    assert.equals(0, rescue.OnClicked:Count())

    target.set_phase("downed")
    env:advance(1)
    rescue = env:child("BtnRescue2")
    assert.is_not_nil(rescue)
    players = { me }
    env:advance(0.1)
    assert.is_nil(env:child("BtnRescue2"))
    assert.equals(0, rescue.OnClicked:Count())
    env:spatial({ x = 100, y = 0, z = 0 })
    env:advance(0.1)
    env.root:Destroy()
  end)

  it("抢救驱动平时零 on_frame 空转，同目标稳定时不重复触发 DockSync 重建", function()
    local me, target, reads = { UserId = 1 }, make_rescue_target("alive"), 0
    local shared = FishermanView.rescue_state({
      get_players = function() reads = reads + 1 return { me, target } end,
      get_local_player = function() return me end,
    })
    local env = Host.mount({
      initial_now = 1000,
      hud = { FishermanView.rescue_driver_spec(shared) },
      docks = { rescue = FishermanView.rescue_bubble_spec(shared) },
    })
    env:spatial({ x = 0, y = 0, z = 0 })
    local baseline = reads
    env:advance(0.05)
    env:advance(0.05)
    assert.equals(baseline, reads)

    local changes = 0
    local unsub = shared.rows:subscribe(function() changes = changes + 1 end)
    target.set_phase("downed")
    env:advance(1)
    local btn = env:child("BtnRescue2")
    assert.is_not_nil(btn)
    local after_appear = changes
    env:advance(0.05)
    env:advance(0.05)
    assert.equals(after_appear, changes)
    assert.equals(btn, env:child("BtnRescue2"))
    if type(unsub) == "function" then unsub() end
    env.root:Destroy()
  end)

  it("抢救 busy 回执给玩家提示", function()
    local env = Host.mount({ initial_now = 1000, hud = { FishermanView.presentation_spec() } })
    env:ingest("InteractResult", { action = "Rescue", ok = false, reason = "busy" })
    assert.same({ "正在抢救中" }, env.notices)
    env.root:Destroy()
  end)

  it("抢救按钮创建失败立即销毁已创建的场景根节点", function()
    local me, target, scene_root = { UserId = 1 }, make_rescue_target("downed"), nil
    local shared = FishermanView.rescue_state({ get_players = function() return { me, target } end, get_local_player = function() return me end })
    local env = Host.mount({
      initial_now = 1000,
      hud = { FishermanView.rescue_driver_spec(shared) },
      docks = { rescue = FishermanView.rescue_bubble_spec(shared) },
      services = {
        create_scene_node = function()
          scene_root = Eui.node({ Name = "RescueSceneRoot" })
          return scene_root
        end,
      },
      before_create = function(kind)
        if kind == "EUIButton" then return nil, true end
      end,
    })
    env:spatial({ x = 0, y = 0, z = 0 })
    env:advance(0.1)
    assert.is_not_nil(scene_root)
    assert.is_true(scene_root.Destroyed)
    env.root:Destroy()
  end)
end)
