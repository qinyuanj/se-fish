local R,A=require,assert
local GC,SR,CK=R'common.rules.game_cfg',R'server.runtime.server_runtime',R'common.rules.spoke_clock'
local PD,ZF,SF=R'server.rules.player_data',R'tests.support.zone_fixtures',R'tests.support.spec_player_fixture'
local Eui,CS,RV,GLV=R'tests.support.eui_double',R'client.store.client_store',R'client.views.root',R'client.views.ground_loot'
local MP,FP,TL,PK=SF.make_player,'fishPond','tilapia','Pickup'
local function W(rs) local n=0;for _,r in ipairs(rs) do if r.warn then n=n+1 end end return n end
local function H(o)
  o=o or {};local sl=GC.Loot
  if o.cap then local l={};for k,v in pairs(sl) do l[k]=v end l.PerZoneCap=o.cap;GC.Loot=l end
  local bus,us,dm,ps,ck=SF.make_remote_bus(),{},{},{},CK.new(o.now or 1000)
  local rt=SR.new{clock=ck,initial_now=o.now or 1000,remote=bus.re_util,player_data={get_data_inst=function(_,p) return dm[p.UserId] end},players=function() return ps end,create_unit=function() local u={Destroyed=false};function u:Destroy() self.Destroyed=true end us[#us+1]=u;return u end,bait_spots=o.bait_spots or {RespawnSec=15,Spots={}}}
  rt:start();rt:mark_started()
  return {rt=rt,ck=ck,a=function(_,p) local d=PD.new(p);d:init();d.load_state,d.Player,dm[p.UserId],ps[#ps+1]='ready',p,d,p;rt:on_player_added(p);rt:on_save_ready(p,d);return d end,p=function(_,id,x,z) A(rt:get_world():place_ground_item(FP,{kind='item',itemId=id,count=1,x=x or 0,y=0,z=z or 0})) end,c=function(_,p,m) bus:fire_server('ItemBarAction',p,m) end,r=function() local b=bus:last_broadcast'LootState';return b and b.list or {} end,v=function() local n=0;for _,u in ipairs(us) do if not u.Destroyed then n=n+1 end end return n end,d=function() rt:shutdown();GC.Loot=sl end}
end
it('8-18/8-19/8-20/8-21/8-22/8-23/8-24/8-25/8-34',function()
  GC.Debug={Enabled=false,InitialGrants=GC.Debug and GC.Debug.InitialGrants}
  local e;local function rs() return e.r() end;local function av() return e.v() end;local function adv(t) e.ck:advance(t) end
  local function fill(n,cid) local t={};for i=1,n do t[i]={itemId=TL,count=1,containerId=cid} end return t end
  local ok,err=pcall(function()
  e=H();local p1,p2=MP(1,0,0),MP(2,0.5,0);local d1=e:a(p1);e:a(p2)
  local function s2() return e.rt:get_player_tree(2):get_item_bar_snapshot().slots end
  e:p('carp',0.5,0);e:c(p2,{action=PK,value=rs()[1].id});A(s2()[1].itemId=='carp' and #rs()==0)
  local t1=e.rt:get_player_tree(1);t1:set_item_bar{[1]={itemId='bass',count=1,containerId='itemBar'}};t1:set_selected_slot(1)
  e:c(p1,{action='Drop',container=GC.Items.ContainerId.ItemBar,index=1});A(#rs()==1)
  local d=rs()[1];p2.Character.Position={x=d.x,y=d.y,z=d.z};e:c(p2,{action=PK,value=d.id});A(s2()[2].itemId=='bass' and #rs()==0)
  t1:set_item_bar(fill(d1:item_bar_capacity(),'itemBar'));t1:set_backpack(fill(d1:backpack_capacity(),'backpack'))
  e:p('carp',0,0);local lid=rs()[1].id;e:c(p1,{action=PK,value=lid});A(#rs()==1 and rs()[1].id==lid and av()==1);e:d();e=nil
  local GL=GC.Loot
  A(GL.PickupRadius==2);local st,wr=CS.new{clock=CK.new(10)};local nd={}
  local vw=RV.mount(Eui.node{Name='UIRoot'},st,{create_node=function(k,p) local n=Eui.node(p or {});n.UnitType,nd[#nd+1]=k,n;return n end,docks={ground_loot=GLV.bubble_spec{send=function() end,radius=2}}})
  local function has() for _,n in ipairs(nd) do if not n.Destroyed and n.Name=='BtnPickupCluster' then return true end end return false end
  A(wr:ingest_event('LootState',{list={{id='l1',kind='item',itemId=TL,x=10,y=0,z=10}}}))
  for _,c in ipairs{{12.5,false},{11.8,true},{13.0,false}} do wr:update_spatial({x=c[1],y=0,z=10},{});A(has()==c[2]) end;vw:dispose()
  A(GL.PerZoneCap==200 and GL.FlashBeforeRecycleSec==30);e=H()
  for i=1,200 do e:p(i==1 and 'goldfish' or (i<=100 and TL or 'carp'),i<=100 and i or 1000+i,i<=100 and 0 or 500) end
  A(W(rs())==0 and av()==200);e:p('bass',2000,800)
  local wr2={};for _,r in ipairs(rs()) do if r.warn then wr2[#wr2+1]=r end end
  A(#wr2==1 and wr2[1].itemId=='goldfish' and av()==201);adv(29);A(av()==201);adv(1);A(av()==200)
  local gf,bs=false,false;for _,r in ipairs(rs()) do if r.itemId=='goldfish' then gf=true elseif r.itemId=='bass' then bs=true end end;A(not gf and bs);e:d()
  local sn=ZF.snapshot(GC);A(GC.BaitSpots.RespawnSec==15 and #sn.BaitSpots>=7)
  local zb,cov,BS={},{},sn.BaitSpots;for _,z in ipairs(GC.Zones) do zb[z.Id]=z.BaitItemId end
  for _,s in ipairs(BS) do A(GC.Casting.BossBaitCatalog[s.ItemId]==nil and zb[s.ZoneId]==s.ItemId);cov[s.ZoneId]=true end
  for _,z in ipairs(GC.Zones) do A(cov[z.Id]) end
  local sp=BS[1];e=H{bait_spots={RespawnSec=15,Mesh='mesh',Scale=0.3,Spots={sp}}}
  local p=MP(1,sp.Position.x,sp.Position.z);p.Character.Position.y=sp.Position.y
  e:a(p);A(#rs()==1);e:c(p,{action=PK,value=rs()[1].id});A(#rs()==0);adv(14);A(#rs()==0);adv(1);A(#rs()==1 and rs()[1].itemId==sp.ItemId);e:d()
  e=H{cap=5};for r=1,20 do for j=1,3 do e:p('carp',r*10+j,0) end adv(30) end;A(#rs()<=5 and av()<=5 and W(rs())==0)
  end)
  if e then e:d() end;if not ok then error(err,0) end
end)
