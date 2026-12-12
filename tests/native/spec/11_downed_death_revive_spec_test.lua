local R,A=require,assert
local C,LH,FL,SS,PD,ZM=R'common.rules.game_cfg',R'tests.support.life_host',R'tests.support.fish_lift',R'server.host.save_store',R'server.rules.player_data',R'common.rules.zone_markers'
local S,V=C.Survival,C.Vitals
local DS,DD,MH,AID,SR,AL,DN,DE,UA,OK=S.DownedSec,S.DeadSec,V.MaxHealth,S.AdrenalineItemId,'SurvivalResult','alive','downed','dead','UseAdrenaline','success'
local h,env,sv3
describe('11',function()
after_each(function() if env then env:tear_down() end;if h then h:shutdown() end;_G.Vector3,h,env=sv3,nil,nil end)
it('11-02 11-04 11-05 11-07 11-08 11-09 11-10 11-11 11-12 11-13 11-14 11-15 11-16 11-17 11-18 11-23 11-24 11-25 11-26 11-27 11-33 11-39',function()
local sh,cb,calls={},nil,0;sv3=rawget(_G,'Vector3')
h=LH.start({now=100,save={resolve_request=function(_,p,_,a,q) return {k=p.UserId..a..q},'new' end,execute=function(_,_,i,_,f,d) local r,e=f(i);if d then d(r~=nil,r or e) end return r~=nil,e end},platform={shop_action=function(_,x) sh[#sh+1]=x.action;return true end,purchase=function(_,_,g,_,f) calls=calls+1;A(g=='reviveFull');cb=f;return true end}})
local P,F,E=function(u) return LH.player(u,0,0) end,function(n) h:advance(n) end,function(n) local c=h.events[n].clients;return c[#c].value end
local L,H,G,W,K=function(t) return t.states.life_phase:now() end,function(t) return t.states.health:now() end,function(t) return t.states.hunger:now() end,function(t) return t:get_modifier_remaining'weak' end,function(t,a) return t:handle_survival_action(a,true) end
local D=function(t,p,s,d) A(t:apply_hit(t:new_hit(s,'fishAttack'),p,d or MH+50) and L(t)==DN) end
local p,ot=P(1101),P(1102);local dt=h:add(p);h:add(ot);A(DS==15 and DD==30 and S.WeakSec==60)
local t,ct=h:tree(p),p.Character.Controller;local spd,eh,U=ct.WalkSpeed,math.floor(MH*S.ReviveHealthPercent/100),function(v) t.states.hunger:set(v) end
local h0,f=G(t),t.fishing;F(5);A(G(t)<h0);f.session={phase='cast',rodId='item100',baitId='item200',startedAt=105};f:set_fishing_state(true)
A(dt:add_item(AID,1));D(t,p,ot);A(not t.states.is_fishing:now() and E'SurvivalState'.endsAt==120 and ct.WalkSpeed==0 and not t:request_action'attack')
A(K(t,{action=UA,seq=1}) and L(t)==AL and dt:item_count(AID)==0 and H(t)==eh and W(t)==0)
U(0);D(t,p,ot);F(5);A(L(t)==DN and G(t)==0 and K(t,{action=UA,seq=2}) and E(SR).reason=='no-adrenaline' and sh[1]=='OpenAdrenaline')
F(10);A(L(t)==DE and ct.reborns==0);F(DD)
A(L(t)==AL and ct.reborns==1 and H(t)==eh and G(t)==math.floor(V.MaxHunger*S.ReviveHungerPercent/100) and math.ceil(W(t))==60 and ct.WalkSpeed==spd*S.WeakSpeedScale)
U(V.MaxHunger);F(60);A(W(t)==0 and ct.WalkSpeed==spd);U(200);D(t,p,ot);F(DS+DD);A(L(t)==AL and G(t)==200)
t.states.potion_big_count:set(2);A(R'server.gameplay.player.life'.max_health(t)>MH)
local C0=function(u,dead) local q=P(u);local d=h:add(q);D(h:tree(q),q,nil,MH+20);if dead then F(DS) end h:remove(q);A(d.extra.survival[dead and DE or DN]);local r=P(u);h:add(r,d);A(L(h:tree(r))==AL and W(h:tree(r))>0);return r,d end
local p1,d1=C0(1125);F(25);h:remove(p1);A(d1.extra.survival.weakRemaining==35)
local q2=P(1125);h:add(q2,d1);A(math.ceil(W(h:tree(q2)))==35);F(35);A(W(h:tree(q2))==0);C0(1126,true)
local p3=P(1133);h:add(p3);local t3=h:tree(p3);D(t3,p3,nil,MH+20);F(DS)
A(L(t3)==DE and K(t3,{action='FullRevive',mode='goods',seq=1}) and calls==1)
F(C.Platform.FlowTimeoutSec);cb'timeout';A(L(t3)==DE and E(SR).reason=='timeout')
cb(OK);A(L(t3)==AL and H(t3)==MH and W(t3)==0 and E(SR).ok);local n0=#h.events[SR].clients;cb(OK);A(#h.events[SR].clients==n0)
local p4=P(1134);h:add(p4);local t4=h:tree(p4);D(t4,p4,nil,MH+20)
A(K(t4,{action='FullRevive',mode='goods',seq=1}) and calls==2);F(C.Platform.FlowTimeoutSec);cb'timeout';A(L(t4)==DN)
F(DS);A(L(t4)==DE);cb(OK);A(L(t4)==AL and H(t4)==MH and W(t4)==0 and E(SR).ok)
env=FL.new();env:set_up();local ep,m,fi=env.player,env.mgr,env:land(env.player,'bass',1.2)
fi.carrier.body.OnLiftedBegin:Fire(ep.Character);ep.Character.Controller.Died:Fire();A(not m:get_held(ep) and fi.State==m.State.escaping)
for _,r in ipairs(C.Shop.Goods) do A(AID~=r.ItemId) end
local pg=C.Platform.Goods;A(pg.adrenaline1.beans==1 and pg.adrenaline5.beans==4 and pg.reviveFull.beans==5)
_G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end}
local sn=ZM.resolve_baked();local sp=C.zone_scene('forestIsland',sn).SafeSpot
local pl=LH.player(1127,9e4,9e4);local dl=PD.new(pl,nil,{zone_snapshot=sn});dl:init();dl.data.Zone='forestIsland';dl.extra.travel.safeSpot={x=9e4,y=0,z=9e4}
local mv;pl.Character.SetPosition=function(c,q) c.Position=q;mv=q end
local ss={};local fh={zone_snapshot=sn,sessions={[1127]=ss},is_current=function() return true end}
SS.restore_landing(fh,1127,pl,dl,ss);A(mv and mv.x==sp.x);mv=nil;SS.restore_landing(fh,1127,pl,dl,ss);A(not mv)
end)
end)