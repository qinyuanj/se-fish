local R=require
local G,FC,LD,Ho,Es,Sn=R"common.rules.game_cfg",R"common.rules.fish_catch",R"common.rules.lottery_draw",R"tests.support.fishing_host",R"tests.support.fish_escape",R"server.runtime.fish_snapshot"
local ok,F,Z,B,O,TL,AG,U=assert,G.Fish,G.Casting.Zones,G.Items.ContainerId.ItemBar,function() return 1 end,"tilapia","alligatorGar",G.FishUnit
local v3=function(z) return _G.Vector3.New(-11.75,2,z) end
describe("§04",function()
local es,ca,lk
after_each(function() if es then es:tear_down() end;if ca then ca:dispose() end;if lk then lk:close() end end)
it("4-13 4-14 4-15 4-16 4-17 4-18 4-19 4-20 4-21 4-22 4-23 4-24 4-25 4-26 4-28",function()
local SL,M,W,P=FC.select,FC.multiplier,FC.weight,FC.price
local sp,fp,lo,hi=Z["shrimpPond.water"],Z["fishPond.water"],{},{}
for r=1,200 do local k=function(t) return r%t+1 end;lo[SL(sp,1,"sausage",k)]=1;hi[SL(sp,2,"sausage",k)]=1 end
ok(F[SL(sp,1,"sausage",O)].RodLevel<=1 and not lo.fish15Elite and hi.fish15Elite and F[SL(fp,7,"worm",O)].ZoneId=="fishPond" and F[SL(fp,1,nil,O)].Bait==0 and F[SL(fp,1,"sausage",O)].Bait==0)
for _,z in ipairs(G.Zones) do local i=SL(Z[z.Id..".water"],1,"x",O);ok(i and F[i].Bait==0 and F[i].RodLevel==1) end
ca=Ho.new{bait="duck",bait_count=1};local dc=function() return ca.data:item_bar_item_count"duck" end
ok(dc()==1);ca:cast();ok(dc()==0);ca:hook();local ls=ca:last_state();ca:advance(10.2);ok(ls.phase=="hooked" and ls.fishId==AG and ca:last_state().phase=="idle" and dc()==0)
local s2,ev,bv={BasePrice=3,BaseWeight=0.33},LD.evaluate{1,1,2},P(F.item7,1.5)
ok(M(function(a,b) ok(a==100 and b==200);return a end)==1 and M(function() return 150 end)==1.5 and M(function(_,b) return b end)==2 and W(s2,1.33)==0.44 and P(s2,1.33)==3 and FC.cooked_price(s2,1.33,1.5)==5 and ev.outcome=="pair" and bv==4 and bv*G.Lottery.Patterns[ev.pattern].pairMultiplier==8)
es=Es.new();es:set_up();es:prepare();local m=es.mgr;m.physics=es.physics;local st=m.State
local S,D=function(dt) es.now=es.now+dt;m:update(dt) end,function(i,mu,z) local f=es:held_fish(nil,i,mu);if z then f.carrier.body.Position=v3(z) end;m:drop(es.player);return f end
local wp=function(x) x.carrier.body.Position=v3(-10);S(0.1);ok(not m.Fish[x.Id]) end
local f=D(TL,1.2,-25);S(0.4);local t0=f.turn_at;S(3);ok(D("item7",1.5).State==st.escaping and f.State==st.escaping and U.TurnSec==3 and f.turn_at>t0);wp(f)
local tn,g,e=es.now,D(AG,1.2),D("eel",1.1,-25);local fl=function(x,s) ok(x.State==st.Combat and F[x.fish_id].EscapeSec==s and x.flee_at==tn+s and x.flee_at==Sn.fish_row(x).flee_at) end;fl(g,300);fl(e,180)
e.Move={Name="discharge",strike_at=es.now+5};S(0.4);S(181);ok(e.State==st.escaping and e.straight_escape and not e.Move)
local hx,hz=e.heading.x,e.heading.z;es.hits={{Instance={Name="Wall",CanCollide=true},Distance=0.5}};S(1/U.RayHz+0.05);ok(e.heading.x~=hx or e.heading.z~=hz);es.hits={};wp(e)
lk=ok(loadfile"tests/support/local_link.lua")().open();local p1,p2,mu,rt,t=lk:join(1),lk:join(2),1.67,lk.lifeHost.runtime,F[TL]
rt:get_player_tree(1):set_item_bar{{itemId=TL,count=1,containerId=B,mult=mu}};lk:request("ItemBarAction",p1,{action="Drop",container=B,index=1});local gi=lk:loot_snapshot()[1];ok(gi and lk:pickup(p2,gi.id or gi.Id))
local pk=rt:get_player_tree(2):get_item_bar_snapshot().slots[2];ok(pk and pk.mult==mu and W(t,pk.mult)==W(t,mu) and P(t,pk.mult)==P(t,mu))
end)
end)
