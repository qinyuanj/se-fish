local R,A,ab,fl=require,assert,math.abs,math.floor
local GC,AM,LH,SF,SR=R'common.rules.game_cfg',R'common.rules.attr_model',R'tests.support.life_host',R'tests.support.spec_player_fixture',R'server.runtime.server_runtime'
local MP,SPD,BIG,BRL,BAIT=SF.make_player,'item167','item168','item126','item119'
local function N(a,b,d) A(ab(a-b)<=(d or 1e-5)) end
it('2-01/2-02/2-03/2-04/2-05/2-06/2-07/2-08/2-09/2-12/2-13/2-14/2-15/2-16/2-17',function()
  local M1,M2='server.host.player_data_host','server.host.save_host'
  local sv3,sg,sr,sd,ss,s1,s2=rawget(_G,'Vector3'),rawget(_G,'game'),rawget(_G,'REUtil'),GC.Debug,GC.Save.QaSlot,package.loaded[M1],package.loaded[M2]
  _G.Vector3={New=function(x,y,z) return {x=x,y=y,z=z} end}
  local h=LH.start{now=100}
  local ok,err=pcall(function()
  local rt,lf=h.runtime,h.runtime.life
  local function tr(p) return rt:get_player_tree(p.UserId) end
  local function sc(p) return p.Character:GetScale().x end
  local function tk(n) for _=1,n do h:advance(1) end end
  local function st(x) return lf:get_state(x).tree.states end
  local function join(u) local p=MP(u,0,0);local c=p.Character.Controller;function c:TakeDamage(a) self.Health=math.max(0,self.Health-a);self.HealthChanged:Fire(self.Health);if self.Health<=0 then self.Died:Fire() end end;function c:Reborn() self.Health=self.MaxHealth;self.OnReborn:Fire() end;return p,h:add(p),c end
  local function pot(p,id,n) local t=tr(p);t:set_potion_count(id,n);rt:apply_player_growth(p);t:sync_controller_max_health() end
  local p,_,c=join(2001);A(c.MaxHealth==300 and p:GetAttribute'MaxHealth'==300);N(1,sc(p),1e-6)
  for n=1,10 do pot(p,BIG,n);local hp=300+60*n;A(c.MaxHealth==hp and tr(p).memos.max_health:now()==hp);N(1+0.2*n,sc(p),1e-6);if n>=2 then A(fl(300*(1.2^n)+0.5)~=c.MaxHealth) end end
  local cap=AM.plan{bodyPotions=15}.body;A(cap.Health==900);N(3,cap.Scale,1e-6);pot(p,BIG,15);A(c.MaxHealth==900);N(3,sc(p),1e-6)
  local p2,_,c2=join(2002);local b=c2.WalkSpeed;A(b>0)
  for _,n in ipairs{1,2,5,10,20} do pot(p2,SPD,n);N(b*(1+0.1*n),c2.WalkSpeed);if n==2 then A(ab(c2.WalkSpeed-b*1.21)>1e-3) end end
  pot(p2,SPD,25);N(b*3,c2.WalkSpeed);pot(p2,SPD,10);N(b*2,c2.WalkSpeed)
  for _,x in ipairs{{10,1},{20,1.5}} do local w=AM.plan{speedPotions=x[1],baseSpeed=b,moveMultiplier=0.5}.attributes.PlayerWalkSpeed;N(b*x[2],w.Base*(1+w.Ratio)) end
  local t2=tr(p2);t2.states.is_weak:set(true);t2:apply_walk();N(b,c2.WalkSpeed)
  local p3,_,c3=join(2003);A(st(p3).hunger:now()==300);tk(10);A(st(p3).hunger:now()==290 and c3.Health==300);lf:set_hunger(p3,0);local h0=c3.Health;tk(3);A(c3.Health==h0-15);c3.Health=5;h:advance(1);A(c3.Health==0 and st(p3).life_phase:now()=='dead')
  local p5,_,c5=join(2005);pot(p5,BIG,5);A(c5.MaxHealth==600)
  for _,e in ipairs{{200,100,'carp',320,160},{550,280,'eelMeat',600,300}} do c5.Health=e[1];lf:set_hunger(p5,e[2]);A(lf:eat(p5,e[3]) and c5.Health==e[4] and st(p5).hunger:now()==e[5]) end
  c5.Health=10;lf:set_hunger(p5,200);A(lf:eat(p5,BAIT) and st(p5).life_phase:now()=='downed' and c5.Health>=1)
  local cid,lp,lc=GC.Items.ContainerId,nil,nil
  for _,g in ipairs{{2006,cid.ItemBar,3},{2007,cid.Backpack,4}} do local px,d,cx=join(g[1]);d.data.containers[g[2]][1]={itemId=BRL,count=1};tr(px):apply_save_snapshot(d);local hp0=cx.Health;tk(g[3]);A(cx.Health==hp0-g[3]);lp,lc=px,cx end
  lc.Health=2;tk(5);A(st(lp).life_phase:now()=='downed' and lc.Health>=1);h:shutdown();h=nil
  local bus,db,ps=SF.make_remote_bus(),{},{}
  package.loaded[M1],package.loaded[M2],GC.Debug,GC.Save.QaSlot=nil,nil,{Enabled=false,InitialGrants=sd.InitialGrants},''
  local fs={GetAsync=function(_,k) return db[k] end,SetAsync=function(_,k,v) db[k]=v end,UpdateAsync=function(_,k,f) db[k]=f(db[k]);return db[k] end}
  local sv={Task={Spawn=function(_,f) f() end,Wait=function() end},World={GetServerTime=function() return 200 end},Players={GetPlayers=function() return ps end},DataStoreService={GetDataStore=function() return fs end}}
  _G.game,_G.REUtil={GetService=function(_,n) return sv[n] end,BindToClose=function() end},bus.re_util
  local r2=SR.new{initial_now=200,remote=_G.REUtil,player_data=R(M1),save=R(M2),bait_spots={Enabled=false},create_unit=function() return {Destroy=function() end} end}
  r2:start();r2:mark_started();local pa,w,q=MP(2009,0,0),r2:get_world(),0;ps[1]=pa;r2:on_player_added(pa)
  local function ia(m) bus:fire_server('ItemBarAction',pa,m) end
  for _,id in ipairs{BIG,BIG,SPD,SPD,SPD} do A(w:place_ground_item('fishPond',{kind='item',itemId=id,count=1,x=0,y=0,z=0}));local ls=bus:last_broadcast'LootState'.list;ia{action='Pickup',value=ls[#ls].id};for _=1,2 do q=q+1;ia{action='Operate',op='eat',slot=1,seq=q} end end
  local function chk(x) local cc=x.Character.Controller;A(cc.MaxHealth==420);N(1.4,sc(x),1e-6);N(20.8,cc.WalkSpeed) end
  chk(pa);r2:on_player_removing(pa);local pb=MP(2009,0,0);ps[1]=pb;r2:on_player_added(pb);chk(pb);A(pb:GetAttribute'MaxHealth'==420);r2:on_player_removing(pb);r2:shutdown()
  end)
  if h then h:shutdown() end
  GC.Debug,GC.Save.QaSlot,_G.game,_G.REUtil,_G.Vector3,package.loaded[M1],package.loaded[M2]=sd,ss,sg,sr,sv3,s1,s2
  if not ok then error(err,0) end
end)
