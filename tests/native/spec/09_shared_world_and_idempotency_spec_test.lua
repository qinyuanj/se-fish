local G,K=require"common.rules.game_cfg",assert(loadfile"tests/support/local_link.lua")()
local ok=assert
describe("§09",function()
local k
after_each(function() if k then k:close() end end)
it("9-04 9-05",function()
k=K.open();local m=k.managers;local rt,vt,sq,mh,D,L,NI=k.lifeHost.runtime,m.Vitals,m.Squad,G.Vitals.MaxHealth,"Decline","Leave","no-invite"
local w=rt:get_world()
local j=function(i,d) return k:join(i,{position={x=241+(d or 0),y=6,z=0}}) end
local sr=function(p) local f;for _,r in ipairs(k.sent.SquadResult or {}) do if r.userId==p.UserId then f=r.payload end end;return f end
local I,A,Q,C,ss=function(x,y) k:Squad(x,{action="Invite",targetUserId=y.UserId}) end,function(x,y) k:Squad(x,{action="Accept",fromUserId=y.UserId}) end,function(x,a) k:Squad(x,{action=a}) end,function(p) return sq:count(p) end,function(x,y) return sq:same_squad(x,y) end
local hp,ah,ls=function(p) return p.Character.Controller.Health end,function(h,t,n) return vt:apply_hit(h,t,n) end,function() return #k:loot_snapshot() end
local a,b,c=j(1,0),j(2,1),j(3,2);local lt=ok(k:Loot("bass",{x=241,y=6,z=0}));local li=lt.id or lt.Id
ok(rt:fish_snapshot() and ls()==1 and k:leave(a) and ls()==1 and k:pickup(b,li) and not k:pickup(c,li) and ls()==0 and not rt:get_player_tree(b.UserId).ferry_routes and not rt:get_player_tree(c.UserId).ground_loot and w.ferry)
for _,z in ipairs(G.Zones) do local x=w:get_zone(z.Id);ok(x and x.ground_loot and x.bait_spots and x.ferry_routes) end
local a1,a2,tg=j(4,0),j(5,0.5),j(6,1);local ht=vt:new_hit(a1,"melee");local o1,d1=ah(ht,tg,40);ok(o1 and not ah(ht,tg,40) and d1==40 and hp(tg)==mh-40 and k:leave(tg))
local re=j(6,1);local h0=hp(re);ok(not ah(ht,re,40) and hp(re)==h0 and ah(vt:new_hit(a1,"gun"),re,mh+50) and not ah(vt:new_hit(a2,"gun"),re,mh+50) and k:phase(re)=="downed" and hp(re)==1)
local p1,p2,p3,p4=j(7,0),j(8,0.5),j(9,1),j(10,1.5);I(p1,p2);A(p2,p1);ok(sr(p2).ok and C(p1)==2);A(p2,p1);ok(sr(p2).reason==NI)
I(p1,p3);Q(p3,D);ok(sr(p3).ok);Q(p3,D);ok(sr(p3).reason==NI);I(p1,p3);I(p1,p4);A(p3,p1);A(p4,p1);ok(ss(p1,p3) and not ss(p1,p4) and C(p1)==3 and sr(p4).reason=="full" and k:leave(p3) and C(p1)==2)
local p3b=j(9,1);A(p3b,p1);ok(ss(p1,p3b) and not sr(p3b).ok and C(p1)==3);Q(p3b,L)
local ln=function() local n=0;for _,r in ipairs(k.sent.SquadState or {}) do if r.payload and r.payload.notice=="left" then n=n+1 end end;return n end
local s0=ln();Q(p1,L);Q(p2,L);Q(p1,L);ok(not ss(p1,p2) and C(p1)==0 and C(p2)==0 and ln()==s0+2)
end)
end)
