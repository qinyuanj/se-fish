local R=require
local C,IP,World=R('common.rules.game_cfg'),R('server.host.interaction_points'),R('tests.support.economy_world')
local BAR,eq,ok=C.Items.ContainerId.ItemBar,assert.same,assert

describe('18',function()
  it('18-03 18-14 18-15 18-25 18-26 18-28 18-29 18-30 18-32',function()
    local w=World.new()
    local function tree() return ok(w.runtime:get_player_tree(w.player.UserId)) end
    local function ic(k) return w.data:item_count(k) end
    local function pr() w:persist_ready() end
    local function dd() return w.data.data end
    local function ex() return w.data.extra end
    w.data:grant_item('item137',1); w.data:select_weapon('item137')
    dd().Bait.worm,dd().selected_bait=5,'worm'; ex().inventory.magazines={item137={ammo=3}}; pr()
    local inv=w:saved(w.player.UserId).extra.inventory
    eq({'item137','worm',3},{inv.selection.weapon,inv.selection.bait,inv.magazines.item137.ammo}); eq(nil,inv.magazines.item137.reload_until)
    w:reconnect(); local m=ex().inventory.magazines.item137
    eq({'item137','worm',3},{dd().selected_weapon,dd().selected_bait,m.ammo}); eq(nil,m.reload_until)
    ex().inventory.magazines={item137={ammo=1}}; tree():set_cooldown('godzillaBreath',w.runtime.clock.now()+15)
    pr(); w:reconnect(); eq(1,ex().inventory.magazines.item137.ammo)
    ok(((tree().states.cooldowns:now() or {}).godzillaBreath or 0)>w.runtime.clock.now())
    w:tear_down(); w=World.new(); eq(false,C.Platform.Placeholder.AllowInPublish)
    local h=ok(io.open('docs/acceptance/production-switches.md','rb')); local doc=h:read('a'); h:close(); ok(doc:find('支付',1,true))
    local npc; local pos=IP.zone_snapshot and IP.zone_snapshot.AnchorPositions or {}
    for _,n in ipairs(C.Interact.Fishermen) do
      if n.ZoneId=='fishPond' then for _,a in ipairs(n.AnchorNames) do if pos[a] then w.player.Character.Position={x=pos[a].x,y=pos[a].y,z=pos[a].z}; npc=n; break end end end
    end
    local tok,prod=next(ok(npc).Exchange); local b=dd().containers[BAR]
    b[1],b[2],dd().selected_slot={itemId=tok,count=1},{itemId=tok,count=1},1; pr()
    local function cnt() return dd().Bait[prod] or ic(prod) end
    local req={target='fisherman',action='Feed',seq=7}
    ok(w.runtime:dispatch_interact(w.player,req)); w:drain(); eq({1,1},{cnt(),ic(tok)})
    local seq=w.data:serialize().meta.sequence
    dd().selected_slot=2; w.runtime:dispatch_interact(w.player,req); w:drain()
    eq({1,1,seq},{cnt(),ic(tok),w.data:serialize().meta.sequence}); w:reconnect(); eq({1,1},{cnt(),ic(tok)})
    b=dd().containers[BAR]; b[1],b[2]={itemId='item7',count=1,mult=1},{itemId='item7',count=1,mult=1}
    ex().recovery.grill={itemId='carp',mult=1.2,cooked=1.25}; pr(); ok(w:saved(w.player.UserId).extra.recovery.grill~=nil)
    w:script_axes(22,22,43); ok(w:lottery_draw(1,21)); local coin=dd().coin; ok(coin>0); eq(1,ic('item7'))
    w:reconnect(); eq({coin,1,1},{dd().coin,ic('item7'),ic('carp')}); eq(nil,ex().recovery.grill)
    local old=w.player.Character; old.Controller.Health,old.stale_flag=0,true
    local nc={Position={x=3,y=0,z=5},Controller={Health=C.Vitals.MaxHealth,MaxHealth=C.Vitals.MaxHealth}}
    w.runtime:on_player_removing(w.player); w.platform:on_player_removing(w.player); w:drain()
    w.player.Character=nc; w.runtime:on_player_added(w.player); w:drain()
    ok(old~=w.player.Character and tree().player.Character==nc and tree().player.Character.stale_flag==nil); w:tear_down()
  end)
end)
