-- 生存、抢救、小队、新手任务与开场剧情配置（由 common/rules/game_cfg.lua 门面组装）。
local M = {}

function M.build()
  return {
    Survival = {
      DownedSec = 15, DeadSec = 30, ReviveHealthPercent = 10, ReviveHungerPercent = 50,
      WeakSec = 60, WeakSpeedScale = 0.5, AdrenalineItemId = 'item171',
      HelpCries = { '要死啦！', '救救我！' }, HelpRadius = 30, HelpCooldownSec = 1,
      DownedTitle = '你还能再抢救一下！',
      DeadTitle = '你已经死了！倒计时结束后虚弱复活。',
      AdrenalineText = '给自己一针肾上腺素',
      CallHelpText = '向队友呼救',
      AdReviveText = '看广告满血复活',
      PaidReviveText = '5金豆满血复活',
      NoAdrenalineText = '没有肾上腺素，可前往地图商店购买',
      PlatformPendingText = '平台复活即将开放，请等待倒计时虚弱复活',
      PlatformWaitText = '平台处理中，复活倒计时已暂停',
      PlatformResumeText = '未完成满血复活，免费复活倒计时继续',
      WeakText = '虚弱中：移动速度减半',
      UnavailableText = '操作暂时不可用，请稍后再试',
    },

    Rescue = {
      Target = 'downedPlayer', Action = 'Rescue',
      PromptText = '抢救', RescuingTitle = '正在抢救…', BusyText = '正在抢救中',
      Range = 2, BubbleHeight = 1.2, DurationSec = 2, InterruptMoveMeters = 1, InterruptOnDamage = true,
    },

    Squad = {
      MaxMembers = 3, MinMembers = 2, InviteRange = 2, InviteTimeoutSec = 10,
      ActionCooldownSec = 0.2, StateCooldownSec = 0.5, HealthSyncIntervalSec = 0.5,
      HUD = {
        ColorBlockImage = 'official://image/11017',
        RowWidth = 232, RowHeight = 56, RowGap = 8, MarginRight = 360, MarginTop = 60,
        MaxRows = 2, BarWidth = 208, BarHeight = 16,
        InviteWidth = 384, InviteHeight = 124, InviteTop = 12,
        InviteButtonWidth = 140, InviteButtonHeight = 40, InviteButtonGap = 24, InviteButtonY = 32,
        InviteText = '收到了组队邀请', InviteCountdownText = '秒后自动拒绝',
        AcceptText = '接受', DeclineText = '拒绝',
        DisbandText = '小队已解散', LeftText = '你已离开小队',
        RestoredText = '已回到原来的小队', RestoreFullText = '原小队已满 3 人，暂时回不去',
        UnavailableText = '组队操作暂时不可用', TooFarText = '距离太远，走到 2 米内再邀请',
        FullText = '小队已满 3 人', OfflineText = '对方不在线',
        TargetInSquadText = '对方已在小队中', NoInviteText = '邀请已失效',
      },
    },

    Quest = {
      Title = '新手任务', NextNotice = '任务完成，下一步：%s', DoneText = '新手任务完成！',
      Steps = {
        { Kind = 'PickBait', ItemId = 'worm', Need = 5, Text = '拾取 5 只蚯蚓' },
        { Kind = 'Feed', ItemId = 'worm', Need = 5, Text = '喂钓鱼佬吃 5 只蚯蚓' },
        { Kind = 'Buy', ItemId = 'starterRod', Need = 1, Text = '向钓场老板购买 1 把新手鱼竿' },
        { Kind = 'EquipBait', ItemId = 'worm', Need = 1, Text = '拾取蚯蚓，选中鱼饵栏挂饵' },
        { Kind = 'CastWater', Need = 1, Text = '水边第一次抛竿' },
        { Kind = 'Land', Need = 1, Text = '上钩后连续点击收线，将鱼钓上岸' },
        { Kind = 'DropShore', Need = 1, Text = '将活鱼放在岸上' },
        { Kind = 'Kill', Need = 1, Text = '揍它！把鱼打死！' },
        { Kind = 'Feed', Category = 'fish', Need = 1, Text = '拾取鱼获，再喂给钓鱼佬' },
      },
    },

    Story = {
      StoryId = nil, ReadKey = 'opening', Title = '钓鱼怎么这么危险啊喂！', StartTimeoutSec = 3,
      FallbackText = '欢迎来到钓场！钓鱼佬什么都吃，钓场老板卖鱼竿——跟着左上角的新手任务开始吧。',
      Lines = {
        '欢迎来到钓场！这里的鱼可不会乖乖束手就擒。',
        '先拾取蚯蚓、挂饵抛竿。上钩后连续收线，把活鱼钓上岸。',
        '将活鱼放在岸上，打死后拾取鱼获。喂给钓鱼佬就能换金币。',
        '钓场老板售卖鱼竿、鱼饵和武器。信物能换首领饵和下一钓鱼区的船票。',
        '跟着左上角的九步新手任务开始吧！任务本身不额外发奖励。',
      },
    },
  }
end

return M
