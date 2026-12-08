local R,A=require,assert
local function ts(s) return R('tests.support.'..s) end
local C,LD,ATP,W,SH,LH,EE,SR=R'common.rules.game_cfg',R'common.rules.lottery_draw',R'common.rules.ai_target_policy',ts'weapon_world',ts'shop_feed_host',ts'life_host',R'server.gameplay.shared.entity_effects',R'server.rules.swing_registry'
local AB,WP=C.Ability,'weapon'
local MW,GN=AB.MeleeWeapons,AB.Guns
local nr,ur=function(a,b) A(math.abs(a-b)<1e-6) end,function(k) local r={} for _,g in ipairs(C.Shop.Goods) do if g.Upgrade and g.Upgrade.kind==k then r[g.Upgrade.level]=g end end return r end
local wx,sh,lh
describe('6',function()
after_each(function() if wx then wx:tear_down() end;if sh then sh:shutdown() end;if lh then lh:shutdown() end;wx,sh,lh=nil,nil,nil end)
it('6-14 6-15 6-16 6-17 6-18 6-19 6-20 6-21 6-22 6-23 6-24 6-25 6-27 6-32 6-33 6-34 6-38',function()
sh=SH.start()
local p,d=sh:join(6141,C.Shop.Stands[7].AnchorName,function(x) x:add_coin(2e5,nil,'t') end)
local B=function(n) return sh:act(p,'ShopAction',{action='Buy',number=n}) end
for _,c in ipairs({{'melee',7,0.1},{'ranged',5,0.1},{'explosive',3,0.2}}) do
local r=ur(c[1]);A(#r==c[2] and not B(r[2].Number).ok)
for i=1,c[2] do A(B(r[i].Number).ok) end;nr(1+c[3]*c[2],d:weapon_damage_scale(c[1]));A(not B(r[c[2]].Number).ok)
end
A(#ur('magazine')==3);wx=W.new();wx:set_up()
local pl,aim,ug=wx.player,{aim={x=0,y=0,z=1}},wx.data.extra.growth.upgrades
local at,ad,eq=function(a) return wx:attack(pl,a) end,function(t) wx:advance(t) end,function(i) wx:equip(pl,i) end
for l,c in pairs({[0]=5,[1]=8,[2]=10,[3]=13}) do ug.magazine=l;A(wx.data:magazine_size(5)==c) end
ug.magazine=0;eq'item142';local oc,P0=wx.other.Character,{x=0,y=2,z=10};oc.Position,wx.rayHit=P0,{Instance=oc,Position=P0}
wx.applied={};ug.explosive,ug.ranged=3,0;A(at(aim).ok and wx.applied[1].amount==500)
wx.applied={};ad(GN.item142.IntervalSec);at(aim);ad(AB.GunShared.ReloadSec+0.05);ug.explosive,ug.ranged=0,5;A(at(aim).ok and wx.applied[1].amount==750)
wx.applied={};ad(1.5);ug.melee=4;eq'item152';A(at().ok);nr(21,SR.peek_swing(pl.UserId).damage)
ad(1.5);ug.ranged=2;eq'item162';A(at(aim).ok);nr(18,wx.applied[1].amount)
local SI=R'common.rules.special_item';A(not MW.item169 and not GN.item170 and SI.desired'item169'=='wings' and SI.desired'item170'=='godzilla')
local br,sum=AB.SpecialItem.Godzilla.Breath,0;for _,v in ipairs(SI.tick_damages(br.TotalDamage,br.DurationSec,br.TickSec)) do sum=sum+v end;A(sum==br.TotalDamage)
local mc,rc,wg=0,0,0
for n=152,166 do if MW['item'..n] then mc=mc+1 elseif GN['item'..n] then rc=rc+1 end end;A(mc==10 and rc==5)
for _,pt in ipairs(C.Lottery.Patterns) do if pt.tripleReward and pt.tripleReward.kind=='weaponChoice' then wg=wg+1;local ks=pt.tripleReward.itemKeys;A(#ks==5 and LD.choose_weapon(pt,function() return 1 end)==ks[1]) end end;A(wg==3)
local fx={item152='poison',item159='burn',item163='frost',item164='paralyze'}
for _,tb in ipairs({MW,GN}) do for id,cfg in pairs(tb) do A((fx[id] and cfg.Effect and cfg.Effect.Kind==fx[id]) or (not fx[id] and not cfg.Effect)) end end
local mk=function(t0) local now=t0;local hs={};local m=EE.create({now=function() return now end,on_dot_tick=function(_,_,v) hs[#hs+1]=v end});return function(dt) now=now+dt;m:step() end,m,hs,{UserId=1},{Id=2,carrier={receiver={id='t'},dead=false}} end
for i,c in ipairs({{'poison',7,5},{'burn',6,20}}) do
local step,m,hs,a,g=mk(100*i)
for _=1,c[2] do m:apply(a,g,c[1]) end;for s=1,3 do step(1);A(#hs==s and hs[s]==c[3]) end
end
local step,m,_,a0,g0=mk(300);A(m:apply(a0,g0,'paralyze') and m:get_move_multiplier(g0)==0);step(0.85);A(m:get_move_multiplier(g0)==1)
local rec,LP={},LH.player;lh=LH.start({damage_filter=function(h) rec[#rec+1]=h.category;return true end})
local a,v=LP(6321,0,0),LP(6322,2,0);lh:add(a);lh:add(v);local lf=lh.runtime.life
local H=function(g,k,n) return lf:apply_hit(lf:new_hit(a,k),g,n) end
for i,k in ipairs({'hunger','food','grill','poison','burn',WP}) do A(H(v,k,5) and rec[i]==k) end
A(H(v,WP,1e3) and lf:life_status(v)=='downed' and not H(v,WP,50))
lh:advance(C.Survival.DownedSec+1);A(lf:life_status(v)=='dead' and not H(v,WP,50))
local o=LP(6343,2,0);lh:add(o);lh.runtime:on_player_removing(o);A(not H(o,WP,50))
local rk=ATP.order({{player={UserId=100},damage=0,distance=4},{player={UserId=91},damage=0,distance=4},{player={UserId=200},damage=50,distance=100}})
A(rk[1].player.UserId==200 and rk[2].player.UserId==91 and rk[3].player.UserId==100)
local f=A(io.open('server/gameplay/fish/phases/combat.lua','rb'));A(f:read'a':find('AiTargetPolicy.order',1,true));f:close()
end)
end)