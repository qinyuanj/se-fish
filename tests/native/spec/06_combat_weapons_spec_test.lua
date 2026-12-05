local R=require
local G,W,Sw=R"common.rules.game_cfg",R"tests.support.weapon_world",R"server.rules.swing_registry"
local A,ok,P=G.Ability,assert,function(x,y,z) return {x=x,y=y,z=z} end
local N,M,I,E=A.Guns,A.MeleeWeapons,{aim=P(0,0,1)},"item143"
local gd=function(i) for _,r in ipairs(G.Shop.Goods) do if r.ItemId==i then return r end end end
describe("§06",function()
local c
after_each(function() if c then c:tear_down() end end)
it("6-01 6-02 6-03 6-04 6-05 6-06 6-07 6-09 6-10 6-11 6-12 6-28",function()
c=W.new();c:set_up();local p,RL=c.player,"reloading"
local K,V,Q,T,S=function(a) return c:attack(p,a~=false and I or nil) end,function(t) c:advance(t) end,function(i) c:equip(p,i) end,function(s,q) return c:throw(p,s,q) end,function(u,x,y,z) u.Character.Position=P(x,y,z) end
local sw,ic,H=function() return Sw.peek_swing(p.UserId) end,function() return c.data:item_bar_item_count(E) end,function(t,d) local n=0;for _,e in ipairs(c.applied) do if e.target==t and (not d or e.amount==d) then n=n+1 end end;return n end
local U=A.Unarmed;ok(U.Damage==5 and U.IntervalSec==0.5 and U.Range==2 and K(false).ok and sw().damage==5 and sw().range==2)
V(0.4);ok(K(false).reason=="cooldown");V(0.11);ok(K(false).ok);V(1.5)
for i=134,136 do local d="item"..i;Q(d);ok(K(false).ok and sw().range==i-132 and gd(d) and M[d].Damage>0);V(1.5) end
Q"item138";local iv=N.item138.IntervalSec;ok(N.item138.Magazine==2 and A.GunShared.ReloadSec==2)
for a=1,0,-1 do ok(K().ammo==a);V(iv) end
ok(K().reason=="empty");V(1.9);ok(K().reason==RL);V(0.15);ok(K().ammo==1 and c:reload(p).ok);V(1.9);ok(K().reason==RL);V(0.15);ok(K().ammo==1)
local au={item139=1,item140=1,item165=1,item166=1};for i,g in pairs(N) do ok((au[i]==1)==(g.Auto==true)) end
for _,x in ipairs{{137,10,1,10},{138,20,1.5,2},{139,13,0.15,30},{140,20,0.2,30},{141,200,1.5,5},{142,500,2,1}} do local i="item"..x[1];local g=N[i];ok(gd(i) and g.Damage==x[2] and g.IntervalSec==x[3] and g.Magazine==x[4]) end
for n=152,166 do local i="item"..n;local g=M[i] or N[i];ok(G.Items.Definitions[i] and g and g.Damage>0) end
V(2.5);c.applied={};local o,nr=c.other,W.player(44);c:_add(nr);S(o,0,2,10);S(nr,3,2,10);c.rayHit={Instance=o.Character,Position=P(0,2,10)}
Q"item142";ok(M.item152.Damage==15 and M.item159.Damage==40 and M.item161.Damage==68 and N.item166.Damage==500 and K().ok and H(o,500)==1 and H(o,100)==0 and H(nr,100)==1)
local g=N.item166;V(2.5);c.applied={};Q"item166";S(nr,8,2,10);local r1=K();V(0.9);local r0=K();V(0.15);local r2=K()
ok(g.Splash.Damage==100 and g.Splash.Radius==5 and g.IntervalSec==1 and g.Magazine==10 and r1.ammo==9 and H(o,500)==2 and H(nr)==0 and not r0.ok and r2.ammo==8 and A.Throw.Range==20 and A.Throw.ExplosionRadius==5)
local s,fl=c:give_explosive(p,E,2),A.Throw.FlightSec+0.05;S(p,0,2,0);c.applied={};S(o,0,2,20);ok(T(s).ok and ic()==1);V(fl);ok(c.applied[1].target==o);c.applied={};S(o,4.5,2,10);S(nr,6,2,10);ok(T(s,P(0,2,10)).ok and ic()==0);V(fl);ok(H(o,A.Explosives[E].Damage)==1 and H(nr)==0 and not T(s,P(0,2,10)).ok)
end)
end)
