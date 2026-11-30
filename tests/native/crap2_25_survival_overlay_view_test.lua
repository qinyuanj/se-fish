-- 生存蒙版（client/views/survival_overlay_view.lua）：濒死 / 抢救 / 死亡 / 平台挂起四个相位的
-- 标题文案、按钮显隐矩阵、三个入口的上行与「呼叫队友」提示，外加倒计时归零与读不到时钟两个边界。
-- 这些分支原来都挤在 mount_banner 里（cx 23），拆成 phase_title_text / phase_title_color /
-- refresh_title / button_slots / refresh_buttons / refresh_dead_notice / refresh_banner /
-- action_callback / create_banner_buttons 后由本文件逐条驱动。
-- 失败方式：抢救相位沿用倒地标题或配色；倒计时不向上取整 / 归零后变负数；
-- 死亡相位仍然露出肾上腺素；平台挂起期间复活入口没收起；「呼叫队友」重复弹出或根本没弹；
-- 三个入口的上行动作或序号串台；读不到时钟时把标题写成 "（nil 秒）"。
local GameCfg = require("common.game_cfg")
local ClientStore = require("client.store.client_store")
local RootView = require("client.views.root_view")
local SurvivalOverlayView = require("client.views.survival_overlay_view")
local Eui = require("tests.support.eui_double")

-- 挂载替身：只补生存蒙版用到的服务，notify 单独记账，便于断言提示次数与文案。
local function mount(store, sent, notices, now_fn)
  local root = Eui.node({ Name = "UIRoot" })
  local view = RootView.mount(root, store, {
    overlays = { survival = SurvivalOverlayView.spec() },
    services = {
      send_survival = function(payload)
        sent[#sent + 1] = payload
      end,
      now = now_fn or function()
        return store.clock.now()
      end,
      notify = function(text)
        notices[#notices + 1] = text
      end,
      get_device_resolution = function()
        return { x = 1920, y = 1080 }
      end,
    },
    create_node = function(kind, props)
      local node = Eui.node({
        Kind = kind,
        Name = props and props.Name,
        Parent = props and props.Parent,
        Visible = props and props.Visible,
        Text = props and (props.Text or props.ButtonText) or "",
        Position = props and props.Position,
        Size = props and props.Size,
        TouchEnabled = kind == "EUIButton",
      })
      for key, value in pairs(props or {}) do
        if key ~= "Parent" then
          node[key] = value
        end
      end
      return node
    end,
  })
  return root, view
end

local function child(root, name)
  return root:FindFirstChild(name, true)
end

-- 先灌状态再挂载：一个用例只看一个相位的渲染结果，避免依赖挂载后的状态推送时机。
local function render(event, now_fn)
  local store, writer = ClientStore.new({ initial_now = 100 })
  local sent, notices = {}, {}
  writer:ingest_event("SurvivalState", event)
  local root = mount(store, sent, notices, now_fn)
  return {
    root = root,
    sent = sent,
    notices = notices,
    title = child(root, "SurvivalTitle"),
    adrenaline = child(root, "SurvivalAdrenaline"),
    ad = child(root, "SurvivalAdRevive"),
    paid = child(root, "SurvivalPaidRevive"),
  }
end

describe("生存蒙版相位渲染（slice-25 拆分后的 refresh_banner 各分支）", function()
  local saved_vector, saved_color

  before_each(function()
    saved_vector = rawget(_G, "Vector2")
    saved_color = rawget(_G, "Color")
    _G.Vector2 = { New = function(x, y) return { x = x, y = y } end }
    _G.Color = { New = function(...) return { ... } end }
  end)

  after_each(function()
    _G.Vector2 = saved_vector
    _G.Color = saved_color
  end)

  it("濒死：标题按倒地文案带倒计时，三个入口左中右排开并各按序号上行", function()
    local case = render({ phase = "downed", endsAt = 115 })
    assert.is_not_nil(case.title)
    assert.equals(GameCfg.Survival.DownedTitle .. "（15 秒）", case.title.Text)
    assert.is_true(case.adrenaline.Visible)
    assert.is_true(case.ad.Visible)
    assert.is_true(case.paid.Visible)
    assert.is_true(case.adrenaline.Position.x < case.ad.Position.x)
    assert.is_true(case.ad.Position.x < case.paid.Position.x)
    assert.same({}, case.notices)

    assert.is_true(Eui.click(case.adrenaline))
    assert.same({ action = "UseAdrenaline", seq = 1 }, case.sent[#case.sent])
    assert.is_true(Eui.click(case.ad))
    assert.same({ action = "FullRevive", mode = "ad", seq = 2 }, case.sent[#case.sent])
    assert.is_true(Eui.click(case.paid))
    assert.same({ action = "FullRevive", mode = "goods", seq = 3 }, case.sent[#case.sent])
  end)

  it("抢救：标题换救援文案，复活入口一个都不留", function()
    local case = render({ phase = "rescuing", endsAt = 108 })
    assert.is_not_nil(case.title)
    assert.equals(GameCfg.Rescue.RescuingTitle .. "（8 秒）", case.title.Text)
    assert.is_false(case.adrenaline.Visible)
    assert.is_false(case.ad.Visible)
    assert.is_false(case.paid.Visible)
    assert.same({}, case.notices)
  end)

  it("死亡：标题按死亡文案带倒计时，只剩广告与付费两个入口并通知一次呼叫队友", function()
    local case = render({ phase = "dead", endsAt = 130 })
    assert.is_not_nil(case.title)
    assert.equals(GameCfg.Survival.DeadTitle .. "（30 秒）", case.title.Text)
    assert.is_false(case.adrenaline.Visible)
    assert.is_true(case.ad.Visible)
    assert.is_true(case.paid.Visible)
    assert.is_true(case.ad.Position.x < case.paid.Position.x)
    assert.same({ GameCfg.Survival.CallHelpText }, case.notices)
  end)

  it("倒计时归零：endsAt 已经过去时显示 0 秒而不是负数", function()
    local case = render({ phase = "dead", endsAt = 90 })
    assert.equals(GameCfg.Survival.DeadTitle .. "（0 秒）", case.title.Text)
  end)

  it("平台挂起：标题换成等待文案，三个入口全部收起", function()
    local case = render({ phase = "downed", endsAt = 115, platformPending = true })
    assert.is_not_nil(case.title)
    assert.equals(GameCfg.Survival.PlatformWaitText, case.title.Text)
    assert.is_false(case.adrenaline.Visible)
    assert.is_false(case.ad.Visible)
    assert.is_false(case.paid.Visible)
  end)

  it("读不到时钟：标题保留建点时的文案，不写进倒计时", function()
    local case = render({ phase = "downed", endsAt = 115 }, function()
      return nil
    end)
    assert.is_not_nil(case.title)
    assert.is_nil(case.title.Text:find("秒", 1, true))
  end)
end)
