local R,A=require,assert
local C,LH,FL,EW,SS,PD,ZM=R'common.rules.game_cfg',R'tests.support.life_host',R'tests.support.fish_lift',R'tests.support.economy_world',R'server.host.save_store',R'server.rules.player_data',R'common.rules.zone_markers'
local S,V=C.Survival,C.Vitals
local DS,DD,MH,AID,SR,SSV=S.DownedSec,S.DeadSec,V.MaxHealth,S.AdrenalineItemId,'SurvivalResult','SurvivalState'
local ev,lp,hp,hg,wk,sa,dn=function(h,n) local e=h.events[n];return e and #e.clients>0 and e.clients[#e.clients].value or nil end,function(t) return t.states.life_phase:now() end,function(t) return t.states.health:now() end,function(t) return t.states.hunger:now() end,function(t) return t:get_modifier_remaining('weak') end,function(t,a) return t:handle_survival_action(a,true) end,function(t,p,src,dmg) A(t:apply_hit(t:new_hit(src,'fishAttack'),p,dmg or (MH+50)) and t.states.life_phase:now()=='downed') end
local h,env,w,lh,sv3
local function run()
  local shops,seen={},{};sv3=rawget(_G,'Vector3')
  h=LH.start({now=100,save={resolve_request=function(_,p,_,a,seq) local k=p.UserId..':'..a..':'..tostring(seq);if seen[k] then return nil,'replay' end return {key=k,action=a,seq=seq},'new' end,execute=function(_,_,inst,op,fn,done) local r,e=fn(inst);if not r then if done then done(false,e) end return false,e end seen[op.key]=true;if done then done(true,r) end return true end},platform={shop_action=function(a,pl) shops[#shops+1]={p=a,pl=pl};return true end}})
  local adv,LP=function(n) h:advance(n) end,LH.player
  local p,ot=LP(1101,0,0),LP(1102,1,0);local data=h:add(p);h:add(ot);A(DS==15 and DD==30 and S.WeakSec==60)
  local t,ct=h:tree(p),p.Character.Controller;local spd,eh=ct.WalkSpeed,math.floor(MH*S.ReviveHealthPercent/100)
  local sh,isf=function(v) t.states.hunger:set(v) end,function() return t.states.is_fishing:now() end
  local h0,f=hg(t),t.fishing;adv(5);A(hg(t)<h0 and f);f.session={phase='cast',rodId='item100',baitId='item200',startedAt=h.clock.now()};f:set_fishing_state(true);A(isf())
  A(data:add_item(AID,1) and data:item_count(AID)==1);dn(t,p,ot);A(not isf() and (not f.session or f.session.phase=='unhooked'))
  local st=ev(h,SSV);A(st.phase=='downed' and st.endsAt==120)
  local no_act=function() A(ct.WalkSpeed==0 and not t.memos.can_act:now());for _,k in ipairs({'attack','throw','reel','use_item'}) do A(not t:request_action(k)) end end
  no_act();A(sa(t,{action='UseAdrenaline',seq=1}));local r=ev(h,SR);A(lp(t)=='alive' and data:item_count(AID)==0 and hp(t)==eh and ct.Health==eh and wk(t)==0 and r.ok and r.action=='UseAdrenaline')
  sh(0);dn(t,p,ot);local hd=hg(t);adv(5);A(lp(t)=='downed' and hg(t)==hd and sa(t,{action='UseAdrenaline',seq=2}))
  local r2=ev(h,SR);A(not r2.ok and r2.reason=='no-adrenaline' and #shops==1 and shops[1].pl.action=='OpenAdrenaline' and not ev(h,SSV).platformPending)
  adv(9);A(lp(t)=='downed' and hg(t)==hd);adv(1);A(lp(t)=='dead' and not f.session and not isf() and ct.reborns==0)
  local ds=ev(h,SSV);A(ds.phase=='dead' and ds.endsAt==h.clock.now()+DD);no_act();adv(29);A(lp(t)=='dead' and hg(t)==hd);adv(1)
  A(lp(t)=='alive' and ct.reborns==1 and hp(t)==eh and ct.Health==eh and hg(t)==math.floor(V.MaxHunger*10/100) and math.ceil(wk(t))==60 and ct.WalkSpeed==spd*S.WeakSpeedScale)
  sh(V.MaxHunger);adv(60);A(wk(t)==0 and ct.WalkSpeed==spd);sh(70);dn(t,p,ot);adv(DS+DD);A(lp(t)=='alive' and hg(t)==70)
  local p2=LP(1116,0,0);local d2=PD.new(p2);d2:init();A(d2:add_item(AID) and d2:add_item(AID) and d2:add_coin(500,nil,'t'))
  local u2=d2.data.upgrades or {};d2.data.upgrades=u2;u2['51']=true;h:add(p2,d2);local t2=h:tree(p2);t2.states.potion_big_count:set(2)
  local cap=R'server.gameplay.player_tree.life'.max_health(t2);A(cap>MH);dn(t2,p2,ot,cap+50);adv(DS+DD)
  A(lp(t2)=='alive' and d2:item_count(AID)==2 and d2.data.coin==500 and u2['51'] and t2.states.potion_big_count:now()==2 and hp(t2)==math.floor(cap*10/100))
  local rl=function(u,d,x,z) local q=LP(u,x,z);h:add(q,d);return q,h:tree(q) end
  local chk_rl=function(u,x,z,dead)
    local q=LP(u,x,z);local d=h:add(q);dn(h:tree(q),q,nil,MH+20)
    if dead then adv(DS);A(lp(h:tree(q))=='dead') end;h:remove(q);A(d.extra.survival[dead and 'dead' or 'downed'])
    local qr,tr=rl(u,d,x,z);A(lp(tr)=='alive' and qr.Character.Controller.reborns==0 and hp(tr)==eh and (dead and wk(tr)>0 or math.ceil(wk(tr))==60))
    return qr,d
  end
  local p1r,d1=chk_rl(1125,12,34);adv(25);h:remove(p1r);A(d1.extra.survival.weakRemaining==35)
  local _,t1w=rl(1125,d1,12,34);A(lp(t1w)=='alive' and math.ceil(wk(t1w))==35);adv(35);A(wk(t1w)==0);chk_rl(1126,20,40,true)
  env=FL.new();env:set_up();local ep,m,fi=env.player,env.mgr,env:land(env.player,'bass',1.2);A(fi)
  fi.carrier.body.OnLiftedBegin:Fire(ep.Character);A(fi.State==m.State.held and m:get_held(ep)==fi)
  ep.Character.Controller.Died:Fire();A(not m:get_held(ep) and m.Fish[fi.Id]==fi and fi.State==m.State.escaping)
  for _,row in ipairs(C.Shop.Goods) do A(AID~=row.ItemId) end
  local NR,PF='不发放真实付费权益','PlaceholderFlow';w=EW.new();C.Debug={Enabled=true};C.Platform.Placeholder.Enabled=true
  local lr,ic,pa=function() return w:last_result('PlatformResult') end,function() return w.data:item_count(AID) end,function(x) return w:platform_action(x) end
  local cpf=function(b) local op=lr();A(op.action==PF and op.beans==b and (op.notice or ''):find(NR,1,true)) end
  A(pa({action='OpenAdrenaline'}));local rr=lr();A(rr.ok and rr.action=='AdrenalineShop' and #rr.offers==2)
  local o1,o2=rr.offers[1],rr.offers[2];A(o1.key=='adrenaline1' and o1.beans==1 and o1.count==1 and o2.key=='adrenaline5' and o2.beans==4 and o2.count==5)
  local a0,c0,out=ic(),w.data.data.coin,{}
  for _,c in ipairs({{'adrenaline1',1,1,'fail',0},{'adrenaline5',2,4,'success',5}}) do
    A(pa({action='Purchase',goods=c[1],seq=c[2]}));cpf(c[3]);w:resolve_platform(c[4]);A(ic()==a0+c[5] and w.data.data.coin==c0)
    if c[5]>0 then local gr=lr();A(gr.ok and gr.action=='Grant' and gr.granted==c[5]) end
  end
  for i,res in ipairs({'fail','success'}) do A(w.platform:purchase(w.player,'reviveFull','revive',function(x) out[#out+1]=x end));cpf(5);w:resolve_platform(res);A(out[i]==res and ic()==a0+5) end
  local Z,B='forestIsland',99999;_G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end}
  local snap=ZM.resolve_baked();local sp=C.zone_scene(Z,snap).SafeSpot;A(sp)
  local pl=LP(1127,B,B);local dl=PD.new(pl,nil,{zone_snapshot=snap});dl:init();dl.data.Zone=Z;dl.extra.travel.safeSpot={x=B,y=0,z=B}
  local mv;pl.Character.SetPosition=function(ch,pos) ch.Position=pos;mv=pos end
  local ss={token=1};local fh={zone_snapshot=snap,sessions={[1127]=ss},is_current=function() return true end}
  local rl0=function() SS.restore_landing(fh,1127,pl,dl,ss) end
  rl0();A(mv and mv.x==sp.x and mv.y==sp.y and mv.z==sp.z);mv=nil;local _,cor=dl:resolve_safe_spot(snap);A(not cor);rl0();A(not mv)
  local cb,calls=nil,0;lh=LH.start({now=300,platform={purchase=function(_,_,gk,_,fn) calls=calls+1;A(gk=='reviveFull');cb=fn;return true end}})
  local pl3=LP(1133,0,0);lh:add(pl3);local t3=lh:tree(pl3);local pp=function() return t3.states.platform_pending:now() end
  dn(t3,pl3,nil,MH+20);lh:advance(DS);A(lp(t3)=='dead' and sa(t3,{action='FullRevive',mode='goods',seq=1}) and calls==1 and cb and pp())
  lh:advance(C.Platform.FlowTimeoutSec);cb('timeout');local tr=ev(lh,SR);A(not pp() and lp(t3)=='dead' and not tr.ok and tr.reason=='timeout')
  cb('success');local lrr=ev(lh,SR);A(lp(t3)=='alive' and hp(t3)==MH and pl3.Character.Controller.Health==MH and wk(t3)==0 and calls==1 and lrr.ok and lrr.action=='FullRevive')
  local cl=lh.events[SR].clients;local n0=#cl;cb('success');A(#cl==n0)
end
describe('11',function()
  after_each(function() if lh then lh:shutdown() end;if w then w:tear_down() end;if env then env:tear_down() end;if h then h:shutdown() end;_G.Vector3,h,env,w,lh=sv3,nil,nil,nil,nil end)
  it('11-02 11-04 11-05 11-07 11-08 11-09 11-10 11-11 11-12 11-13 11-14 11-15 11-16 11-17 11-18 11-23 11-24 11-25 11-26 11-27 11-33 11-39',run)
end)