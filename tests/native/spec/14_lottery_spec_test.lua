local R=require
local C,BM,IP,World=R('common.rules.game_cfg'),R('common.cfg.boss_moves'),R('server.host.interaction_points'),R('tests.support.economy_world')
local L,BAR,eq,ok=C.Lottery,C.Items.ContainerId.ItemBar,assert.same,assert

describe('14',function()
  it('14-01 14-02 14-07 14-08 14-11 14-12 14-14 14-16 14-17 14-18 14-19 14-20 14-21 14-22 14-23',function()
    local w=World.new()
    local function dd() return w.data.data end
    local function bar() return dd().containers[BAR] end
    local function put(s,id) bar()[s]={itemId=id,count=1,mult=1} end
    local function ic(id) return w.data:item_count(id) end
    local function pr() w:persist_ready() end
    local function dr(s,q) return w:lottery_draw(s,q) end
    local function lr() return w:last_result('LotteryResult') end
    local function ax(a,b,c) w:script_axes(a,b,c) end
    local function cd() w:advance(L.ActionCooldownSec+0.1) end
    local anc=L.machine_anchors(IP.zone_snapshot); eq({7,7},{#C.Zones,#anc}); ok(L.Radius>0)
    local p=ok(IP.zone_snapshot.AnchorPositions[anc[1]]); local sp={AnchorNames=anc,Radius=L.Radius,Slack=L.Slack}
    w.player.Character.Position={x=p.x,y=p.y,z=p.z}; ok(IP:in_range(w.player,sp)~=nil)
    w.player.Character.Position={x=99999,y=0,z=99999}; eq(nil,IP:in_range(w.player,sp))
    w:give_premium('item7',1); pr(); w.inRange=false; eq({false,1},{dr(1,1),ic('item7')})
    w.inRange=true; bar()[1]=nil; ok(w.data:add_item('carp')); pr(); eq({false,1},{dr(1,2),ic('carp')})
    bar()[1]=nil; w:give_premium('item7',1,{grilled=true}); pr(); eq({false,1},{dr(1,3),ic('item7')})
    for i,id in ipairs({'item7','item31'}) do bar()[1]=nil; w:give_premium(id,1); pr(); ax(1,43,96); ok(dr(1,i+3)); eq(0,ic(id)) end
    local exp={{'鳄雀鳝',22,2},{'小白龙',20,3},{'蟹老板',18,5},{'三头鲨',16,7},{'虎鲸',14,10},{'风神翼龙',5,15},{'哥斯拉',5,20}}
    eq(7,#L.Patterns); local sum,ev=0,0
    for i,e in ipairs(exp) do local pat=L.Patterns[i]; eq(e,{pat.name,pat.weight,pat.pairMultiplier}); sum=sum+pat.weight end
    eq(100,sum)
    for _,pat in ipairs(L.Patterns) do local q=pat.weight/sum; ev=ev+3*q*q*(1-q)*pat.pairMultiplier end
    ok(math.abs(ev-2.119671)<1e-9 and L.AxisStopIntervalSec>0); eq({3,{'left','right','middle'}},{L.SpinSec,L.AxisOrder})
    local wg=C.Ability.SpecialItem.Wings; ok(wg.ClimbSpeed>0 and wg.DescendSpeed>0)
    eq({'Spine',20,'item169'},{wg.Socket,C.Ability.Flight.MaxHeight,L.Patterns[6].tripleReward.itemKey})
    bar()[1]={itemId='item169',count=1}; dd().selected_slot=1; pr(); ok(w.runtime:get_player_tree(w.player.UserId)~=nil)
    local ib,bb=C.Ability.SpecialItem.Godzilla.Breath,BM.get('godzilla','breath')
    eq({3,30,1000,20,10,'lethal',30},{ib.DurationSec,ib.Range,ib.TotalDamage,ib.CooldownSec,bb.Range,bb.Damage.Kind,bb.Schedule.Sec})
    ok(ib~=bb and ib~=bb.Damage and ib.Range~=bb.Range and ib.CooldownSec~=bb.Schedule.Sec)
    w:tear_down(); w=World.new(); put(1,'item7'); put(2,'item7'); pr(); ax(22,22,43); ok(dr(1,1))
    local a=lr(); ok(a.outcome=='pair' and a.coins>0); eq(a.coinAfter,w:saved(w.player.UserId).coin)
    local seq=w.data:serialize().meta.sequence
    dr(1,1); eq({a.coinAfter,1,seq},{dd().coin,ic('item7'),w.data:serialize().meta.sequence})
    cd(); ax(42,42,1); ok(dr(2,2)); local b=lr(); eq({'pair',a.coinAfter+b.coins},{b.outcome,b.coinAfter})
    ok(w.data:add_item('carp')); put(2,'item7'); pr(); cd(); ax(65,65,65); ok(dr(2,3))
    local t=lr(); eq({'triple','item167','item167'},{t.outcome,t.prize.itemId,bar()[2].itemId})
    local coin=dd().coin; w:reconnect(); eq(coin,dd().coin)
    w:lottery_action({action='State',seq=4}); ok(w:lottery_state()~=nil); eq(coin,dd().coin); w:tear_down()
  end)
end)
