local R,A=require,assert
local C,PD,SR,SC,IA,E,F,CS,RV,Pop=R'common.rules.game_cfg',R'server.rules.player_data',R'server.runtime.server_runtime',R'common.rules.spoke_clock',R'server.gameplay.player_tree.inventory.actions',R'tests.support.eui_double',R'tests.support.spec_player_fixture',R'client.store.client_store',R'client.views.root',R'client.views.main_hud_equip_popups'
local CID=C.Items.ContainerId;local BAR,BAG,BAIT=CID.ItemBar,CID.Backpack,CID.Bait
local sn,itm=function(t) return t:get_item_bar_snapshot() end,function(id,c) return {itemId=id,count=1,containerId=c} end
local function host(save)
  local bus,dof,ps=F.make_remote_bus(),{},{}
  local rt=SR.new({clock=SC.new(1000),initial_now=1000,remote=bus.re_util,player_data={get_data_inst=function(_,p) return dof[p.UserId] end},players=function() return ps end,players_service={GetPlayers=function() return ps end},create_unit=function() return {Destroy=function() end} end,bait_spots={RespawnSec=15,Spots={}},save=save})
  rt:start();rt:mark_started()
  return {rt=rt,bus=bus,add=function(_,p,fn) local d=PD.new(p);d:init();d.load_state='ready';d.Player=p;if fn then fn(d) end dof[p.UserId]=d;ps[#ps+1]=p;rt:on_player_added(p);rt:on_save_ready(p,d);return d end,
    ib=function(_,p,a,ex) local t={action=a};for k,v in pairs(ex or {}) do t[k]=v end bus:fire_server('ItemBarAction',p,t) end,
    loot=function() local v=bus:last_broadcast('LootState');return v and v.list or {} end,shutdown=function(s) s.rt:shutdown() end}
end
local env,vw,sv
local function run()
  sv={rawget(_G,'Vector2'),rawget(_G,'Vector3'),rawget(_G,'Color'),C.Debug and C.Debug.Enabled}
  _G.Vector2={New=function(x,y) return {x=x,y=y} end};_G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end}
  _G.Color={New=function(...) return {...} end};if C.Debug then C.Debug.Enabled=false end
  local d=PD.new(F.make_player(1,0,0));d:init();d.data.coin=100000
  local eb,ep={2,3,4,5,6,7,8},{5,10,15,20,25,30,40}
  local cap=function(i) return d:item_bar_capacity()==eb[i] and d:backpack_capacity()==ep[i] end
  A(cap(1) and d:upgrade_storage() and cap(2))
  for _,w in ipairs({'item134','item137'}) do A(d:grant_item(w,1) and d:weapon_count(w)==1 and d:item_count(w)==0 and d:equip_weapon(w) and d.data.selected_weapon==w) end
  local sl,occ={'duck','eelHead','shrimpTicket','item167','item169',C.Survival.AdrenalineItemId},0
  for _,id in ipairs(sl) do A(d:grant_item(id,1)) end
  for _,c in pairs(d.data.containers) do for _,e in pairs(c) do if e and (e.count or 0)>0 then occ=occ+1 end end end
  A(occ==#sl);for lv=2,6 do A(d:upgrade_storage() and cap(lv+1)) end
  A(not d:upgrade_storage() and cap(7));while d:add_item('tilapia') do end;A(not d:add_item('tilapia'))
  local w0=d.data.Bait.worm or 0;A(d:grant_item('worm',5) and d.data.Bait.worm==w0+5)
  env=host();local p,p2=F.make_player(1,0,0),F.make_player(2,1.5,0);env:add(p);env:add(p2)
  local w,t,t2=env.rt:get_world(),env.rt:get_player_tree(1),env.rt:get_player_tree(2)
  local ib,s1,mp=function(a,ex,pl) env:ib(pl or p,a,ex) end,function() return sn(t) end,function(pl,r) pl.Character.Position={x=r.x,y=r.y,z=r.z} end
  local ms=function(f,i,tg,sl0) ib('MoveSlot',{from=f,index=i,target=tg,slot=sl0}) end
  for i=1,3 do A(w:place_ground_item('fishPond',{kind='item',itemId='tilapia',count=1,x=0.2*i,y=0,z=0})) end
  local rows=env.loot();A(#rows==3);for _,r in ipairs(rows) do ib('Pickup',{value=r.id}) end
  local s=s1();local ss,sb=s.slots,s.backpack;A(ss[1].itemId=='tilapia' and ss[1].count==1 and ss[2].itemId=='tilapia' and ss[2].count==1 and sb[1].itemId=='tilapia' and sb[1].count==1)
  t:set_item_bar({[1]=itm('carp',BAR),[2]=itm('bass',BAR)});t:set_backpack({[1]=itm('tilapia',BAG),[2]=itm('goldfish',BAG)})
  ib('Operate',{op='eat',slot=3});A(s1().backpack[1].itemId=='tilapia')
  ms(BAR,1,BAR,2);s=s1();A(s.slots[1].itemId=='bass' and s.slots[2].itemId=='carp')
  ms(BAG,1,BAG,2);s=s1();A(s.backpack[1].itemId=='goldfish' and s.backpack[2].itemId=='tilapia')
  ms(BAR,1,BAG,3);s=s1();A(not s.slots[1] and s.backpack[3].itemId=='bass')
  ib('MoveToItemBar',{value=2,target_slot=1});s=s1();A(s.slots[1].itemId=='tilapia' and not s.backpack[2])
  ib('Operate',{op='eat',slot=1});ib('Operate',{op='eat',slot=1});A(not s1().slots[1])
  t:set_bait({worm=3});t:set_selected_bait('worm');ib('EatBait',{value='worm'});A(s1().bait.worm==2)
  local okb,cons=IA.consume_selected_bait(t);A(okb and cons=='worm' and s1().bait.worm==1)
  t:set_selected_bait(nil);t:set_item_bar({});t:set_backpack({[1]=itm('duck',BAG)})
  ib('SelectBait',{value='duck'});A(not s1().selectedBait);ib('MoveToItemBar',{value=1,target_slot=1});A(s1().slots[1].itemId=='duck')
  ib('SelectBait',{value='duck'});A(s1().selectedBait=='duck')
  local st,wr=CS.new({initial_now=100});local rt,nds=E.node({Name='UIRoot'}),{}
  vw=RV.mount(rt,st,{create_node=function(k,pr) pr=pr or {};pr.Kind,pr.Visible,pr.Text=k,pr.Visible~=false,pr.Text or pr.ButtonText or '';local nd=E.node(pr);if nd.Name then nds[nd.Name]=nd end;return nd end,hud={Pop.spec({get_resolution=function() return {x=1920,y=1080} end})}})
  wr:ingest_event('ItemBarState',{capacity=2,bait={worm=1},slots={},backpack={[1]=itm('duck',BAG)}});A(E.click(nds.BaitBar));local fd=false
  for _,nd in pairs(nds) do if not nd.Destroyed and type(nd.Text)=='string' and (nd.Text:find('道具栏',1,true) or nd.Text:find('背包',1,true)) then fd=true end end;A(fd)
  t:set_item_bar({[1]={itemId='bass',count=1,mult=1.75,cooked=1.5,saved={k=1.5},containerId=BAR}})
  ib('Drop',{container=BAR,index=1});A(not s1().slots[1])
  rows=env.loot();A(#rows==1 and rows[1].itemId=='bass' and rows[1].mult==1.75 and rows[1].cooked==1.5)
  mp(p2,rows[1]);ib('Pickup',{value=rows[1].id},p2);local s2=sn(t2).slots[1];A(s2 and s2.itemId=='bass' and s2.mult==1.75 and s2.cooked==1.5)
  t:set_weapons({item134=2});t:set_bait({worm=3});ib('Drop',{container='weapon',item_id='item134'});ib('Drop',{container=BAIT,item_id='worm'})
  rows=env.loot();A(s1().weapons.item134==1 and s1().bait.worm==2 and #rows==2)
  mp(p,rows[1]);for _,r in ipairs(rows) do ib('Pickup',{value=r.id}) end;A(s1().weapons.item134==2 and s1().bait.worm==3 and #env.loot()==0)
  env:shutdown()
  env=host({is_paused=function() return false end,resolve_request=function(_,pl,_,k,s0) return {id=pl.UserId..':'..tostring(s0),kind=k},'new' end,execute=function(_,_,dd,_,fn,dn) local ok2,r=fn(dd);if dn then dn(ok2 and true or false,ok2 or r) end return true end,next_operation=function(_,pl,k) return {id=pl.UserId..':1',kind=k} end})
  local pa,aid=F.make_player(1,0,0),C.Survival.AdrenalineItemId
  local da=env:add(pa,function(x) x.data.containers[BAR]={};x.data.containers[BAG]={[1]=itm(aid,BAG)} end)
  local ta=env.rt:get_player_tree(1);local lp=function() return ta.states.life_phase:now() end
  A(ta:apply_hit(ta:new_hit(nil,'fishAttack'),pa,C.Vitals.MaxHealth+10) and lp()=='downed')
  env.bus:fire_server('SurvivalAction',pa,{action='UseAdrenaline',seq=1});A(lp()=='alive' and da:item_count(aid)==0)
end
describe('3',function()
  after_each(function() if vw then vw:dispose() end;if env then env:shutdown() end;_G.Vector2,_G.Vector3,_G.Color,vw,env=sv[1],sv[2],sv[3],nil,nil;if C.Debug then C.Debug.Enabled=sv[4] end end)
  it('3-05 3-06 3-07 3-08 3-09 3-10 3-11 3-12 3-13 3-14 3-15 3-16 3-19 3-20 3-21',run)
end)