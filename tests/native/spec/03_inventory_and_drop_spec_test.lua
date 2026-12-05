local R,A=require,assert
local C,PD,LH,IA=R'common.rules.game_cfg',R'server.rules.player_data',R'tests.support.life_host',R'server.gameplay.player_tree.inventory.actions'
local CID=C.Items.ContainerId;local B,G,BT,TL,BS,WM,DK,W1,OP,PK,DR,MT,SB=CID.ItemBar,CID.Backpack,CID.Bait,'tilapia','bass','worm','duck','item134','Operate','Pickup','Drop','MoveToItemBar','SelectBait'
local I,P=function(i,c) return {itemId=i,count=1,containerId=c} end,LH.player
local h,sv
describe('3',function()
after_each(function() if h then h:shutdown() end;_G.Vector3,h=sv[1],nil;if C.Debug then C.Debug.Enabled=sv[2] end end)
it('3-05 3-06 3-07 3-08 3-09 3-10 3-11 3-12 3-13 3-14 3-15 3-16 3-19 3-20 3-21',function()
sv={rawget(_G,'Vector3'),C.Debug and C.Debug.Enabled};_G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end};if C.Debug then C.Debug.Enabled=false end
local d=PD.new(P(1,0,0));d:init();d.data.coin=1e5
for i=1,7 do
A(d:item_bar_capacity()==i+1 and d:backpack_capacity()==(i<7 and i*5 or 40))
if i==2 then
for _,w in ipairs({W1,'item137'}) do A(d:grant_item(w,1) and d:weapon_count(w)==1 and d:item_count(w)==0 and d:equip_weapon(w)) end
local o=0;for _,x in ipairs({DK,'eelHead','shrimpTicket','item167','item169',C.Survival.AdrenalineItemId}) do A(d:grant_item(x,1)) end
for _,c in pairs(d.data.containers) do for _,e in pairs(c) do if e and (e.count or 0)>0 then o=o+1 end end end;A(o==6)
end
if i<7 then A(d:upgrade_storage()) end
end
A(not d:upgrade_storage());while d:add_item(TL) do end;A(not d:add_item(TL) and d:grant_item(WM,5) and d.data.Bait[WM]>=5)
h=LH.start({now=1000,save={status=function() return 'ready' end,is_paused=function() return false end,resolve_request=function(_,u,_,k,q) return {id=u.UserId..tostring(q),kind=k},'new' end,execute=function(_,_,dd,_,fn,dn) local o,r=fn(dd);if dn then dn(o~=nil and o~=false,o or r) end return true end,next_operation=function(_,u,k) return {id=u.UserId..':1',kind=k} end}})
local p,p2=P(1,0,0),P(2,1.5,0);local d1=h:add(p);h:add(p2)
local w,t,t2=h.runtime:get_world(),h:tree(p),h:tree(p2)
local K=function(a,x,pl) x=x or {};x.action=a;h.events.ItemBarAction.OnServerEvent:Fire(pl or p,x) end
local S=function() return t:get_item_bar_snapshot() end
local L=function() local e=h.events.LootState;local v=e and e.clients[#e.clients];return v and v.value.list or {} end
local M=function(f,i,g,s) K('MoveSlot',{from=f,index=i,target=g,slot=s}) end
for i=1,3 do A(w:place_ground_item('fishPond',{kind='item',itemId=TL,count=1,x=0.2*i,y=0,z=0})) end
local rows=L();A(#rows==3);for _,r in ipairs(rows) do K(PK,{value=r.id}) end
local s0=S();A(s0.slots[1].itemId==TL and s0.slots[2].itemId==TL and s0.backpack[1].itemId==TL)
t:set_item_bar({I('carp',B),I(BS,B)});t:set_backpack({I(TL,G),I('goldfish',G)})
K(OP,{op='eat',slot=3});A(S().backpack[1].itemId==TL)
M(B,1,B,2);A(S().slots[1].itemId==BS);M(G,1,G,2);A(S().backpack[1].itemId=='goldfish')
M(B,1,G,3);A(not S().slots[1] and S().backpack[3].itemId==BS)
K(MT,{value=2,target_slot=1});A(S().slots[1].itemId==TL and not S().backpack[2])
for _=1,2 do K(OP,{op='eat',slot=1}) end;A(not S().slots[1])
t:set_bait({worm=3});t:set_selected_bait(WM);K('EatBait',{value=WM});A(S().bait[WM]==2)
local ob,cn=IA.consume_selected_bait(t);A(ob and cn==WM and S().bait[WM]==1)
t:set_selected_bait(nil);t:set_item_bar({});t:set_backpack({I(DK,G)})
K(SB,{value=DK});A(not S().selectedBait)
local bc=R'client.views.main_hud_equip_candidates'.build_bait_candidates(S(),function() end)
local dk_opt;for _,o in ipairs(bc) do if o.key==DK then dk_opt=o break end end
A(dk_opt and dk_opt.enabled==false and dk_opt.name:find('（背包，先转入道具栏）',1,true))
K(MT,{value=1,target_slot=1});K(SB,{value=DK});A(S().selectedBait==DK)
t:set_item_bar({{itemId=BS,count=1,mult=1.75,cooked=1.5,saved={k=1.5},containerId=B}})
K(DR,{container=B,index=1});rows=L();local r1=rows[1];A(not S().slots[1] and #rows==1 and r1.mult==1.75 and r1.cooked==1.5)
p2.Character.Position={x=r1.x,y=0,z=r1.z};K(PK,{value=r1.id},p2);local s2=t2:get_item_bar_snapshot().slots[1];A(s2 and s2.mult==1.75 and s2.cooked==1.5)
t:set_weapons({[W1]=2});t:set_bait({worm=3});K(DR,{container='weapon',item_id=W1});K(DR,{container=BT,item_id=WM})
rows=L();A(S().weapons[W1]==1 and S().bait[WM]==2 and #rows==2)
p.Character.Position={x=rows[1].x,y=0,z=rows[1].z};for _,r in ipairs(rows) do K(PK,{value=r.id}) end;A(S().weapons[W1]==2 and S().bait[WM]==3 and #L()==0)
local aid=C.Survival.AdrenalineItemId;d1.data.containers[B]={};d1.data.containers[G]={I(aid,G)}
A(t:apply_hit(t:new_hit(nil,'fishAttack'),p,C.Vitals.MaxHealth+10) and t.states.life_phase:now()=='downed')
h.events.SurvivalAction.OnServerEvent:Fire(p,{action='UseAdrenaline',seq=1});A(t.states.life_phase:now()=='alive' and d1:item_count(aid)==0)
end)
end)