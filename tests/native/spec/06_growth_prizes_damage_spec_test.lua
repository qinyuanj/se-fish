local R,A=require,assert
local C,LD,ATP,W,SH,LH,MR,SR,E,CS,RV,AV=R'common.rules.game_cfg',R'common.rules.lottery_draw',R'common.rules.ai_target_policy',R'tests.support.weapon_world',R'tests.support.shop_feed_host',R'tests.support.life_host',R'tests.support.modifier_runtime',R'server.rules.swing_registry',R'tests.support.eui_double',R'client.store.client_store',R'client.views.root',R'client.views.attack'
local AB=C.Ability;local MW,GN=AB.MeleeWeapons,AB.Guns
local nr,urows=function(a,b) A(math.abs(a-b)<1e-6) end,function(k) local r={} for _,g in ipairs(C.Shop.Goods) do if g.Upgrade and g.Upgrade.kind==k then r[g.Upgrade.level]=g end end return r end
local wx,sh,lh,vw,sv2,scol
local function run()
  sv2,scol=rawget(_G,'Vector2'),rawget(_G,'Color');sh=SH.start();local UK=C.Shop.UpgradeKinds
  local p,d=sh:join(6141,C.Shop.Stands[7].AnchorName,function(x) A(x:add_coin(200000,nil,'t')) end)
  local buy=function(n) return sh:act(p,'ShopAction',{action='Buy',number=n}) end
  for _,c in ipairs({{'melee',7,0.1},{'ranged',5,0.1},{'explosive',3,0.2}}) do
    local k,mx,st=c[1],c[2],c[3];local rows=urows(k);A(#rows==mx and UK[k].MaxLevel==mx and not buy(rows[2].Number).ok)
    for lv=1,mx do A(buy(rows[lv].Number).ok);nr(1+st*lv,d:weapon_damage_scale(k));A(not buy(rows[lv].Number).ok) end
    nr(1+st*mx,d:weapon_damage_scale(k))
  end
  A(#urows('magazine')==3 and UK.magazine.MaxLevel==3);wx=W.new();wx:set_up()
  local pl,RL,aim,ug=wx.player,AB.GunShared.ReloadSec+0.05,{aim={x=0,y=0,z=1}},wx.data.extra.growth.upgrades
  local atk,adv,eq=function(a) return wx:attack(pl,a) end,function(dt) wx:advance(dt) end,function(id) wx:equip(pl,id) end
  eq('item141')
  for lv,cap in pairs({[0]=5,[1]=8,[2]=10,[3]=13}) do
    ug.magazine=lv;A(wx.data:magazine_size(5)==cap);wx:reload(pl);adv(RL)
    local r=atk(aim);A(r and r.ok and r.ammo==cap-1);adv(GN.item141.IntervalSec+0.05)
  end
  ug.magazine=0;local near,P0=W.player(48),{x=0,y=2,z=10};wx:_add(near);eq('item142')
  wx.other.Character.Position,near.Character.Position,wx.rayHit=P0,{x=3,y=2,z=10},{Instance=wx.other.Character,Position=P0}
  local dmg=function() local d1,s1=0,0;for _,e in ipairs(wx.applied) do if e.target==wx.other then d1=e.amount elseif e.target==near then s1=e.amount end end return d1,s1 end
  wx.applied={};ug.explosive,ug.ranged=3,0;A(atk(aim).ok);local d1,s1=dmg();A(d1==500 and s1==100)
  wx.applied={};adv(GN.item142.IntervalSec);atk(aim);adv(RL);ug.explosive,ug.ranged=0,5;A(atk(aim).ok);local d2,s2=dmg();A(d2==750 and s2==150)
  wx.applied={};adv(1.5);ug.melee=4;eq('item152');A(atk().ok);nr(21,SR.peek_swing(pl.UserId).damage)
  adv(1.5);ug.ranged=2;eq('item162');A(atk(aim).ok and #wx.applied==1);nr(18,wx.applied[1].amount)
  for _,id in ipairs({'item169','item170'}) do A(not MW[id] and not GN[id] and not AB.Explosives[id]) end
  local SI=R'common.rules.special_item';A(SI.desired('item169')=='wings' and SI.desired('item170')=='godzilla')
  local br,sum=AB.SpecialItem.Godzilla.Breath,0;for _,v in ipairs(SI.tick_damages(br.TotalDamage,br.DurationSec,br.TickSec)) do sum=sum+v end;A(sum==br.TotalDamage)
  local mc,rc,wg=0,0,0
  for num=152,166 do
    local id='item'..num;local m,g=MW[id],GN[id];A(type(C.Items.Definitions[id])=='table' and (m~=nil)~=(g~=nil))
    if m then mc=mc+1;A(m.Damage>0 and m.Range>0 and m.IntervalSec>0) else rc=rc+1;A(g.Damage>0 and g.Magazine>0 and g.IntervalSec>0) end
  end
  A(mc==10 and rc==5)
  for _,pt in ipairs(C.Lottery.Patterns) do
    if pt.tripleReward and pt.tripleReward.kind=='weaponChoice' then
      wg=wg+1;local ks,seen,cnt=pt.tripleReward.itemKeys,{},0;A(#ks==5)
      for pk=1,5 do local got=LD.choose_weapon(pt,function(n) A(n==5);return pk end);A(got==ks[pk]);seen[got]=true end
      for _ in pairs(seen) do cnt=cnt+1 end;A(cnt==5)
    end
  end
  A(wg==3)
  local fx={item152='poison',item159='burn',item163='frost',item164='paralyze'}
  for _,tb in ipairs({MW,GN}) do for id,cfg in pairs(tb) do A((fx[id] and cfg.Effect and cfg.Effect.Kind==fx[id]) or (not fx[id] and not cfg.Effect)) end end
  local mkm=function(t0) local rt=MR.new(t0);return rt,rt.load_modifier(),{UserId=1},{UserId=2,Character=rt.unit('t')} end
  for i,c in ipairs({{'item152',15,'poison',7,5},{'item159',40,'burn',6,20}}) do
    A(MW[c[1]].Damage==c[2] and MW[c[1]].Effect.Kind==c[3])
    local rt,mod,a,tg=mkm(100*i);local hits={}
    mod.Vitals={new_hit=function(_,s,cat) return {source=s,category=cat} end,apply_hit=function(_,_,_,am) hits[#hits+1]=am;return true end}
    for _=1,c[4] do A(mod:apply(a,tg,c[3])) end
    for sec=1,3 do rt.wait(1);mod:update();A(#hits==sec and hits[sec]==c[5]) end;rt.wait(1.5);mod:update();A(#hits==3)
  end
  A(GN.item164.Effect.Kind=='paralyze')
  local rt,mod,a0,tg0=mkm(300);local mm=function() return mod:get_move_multiplier(tg0) end
  A(mod:apply(a0,tg0,'paralyze') and mm()==0);rt.wait(0.3);mod:update();A(mm()==0 and mod:apply(a0,tg0,'paralyze'));rt.wait(0.55);mod:update();A(mm()==1)
  local rec={};lh=LH.start({damage_filter=function(h,tg,am) rec[#rec+1]={h.source,h.category,tg,am};return true end})
  local a,v=LH.player(6321,0,0),LH.player(6322,2,0);lh:add(a);lh:add(v);local life=lh.runtime.life
  local hit,cats=function(tg,cat,am) return life:apply_hit(life:new_hit(a,cat),tg,am) end,{'hunger','food','grill','poison','burn','weapon'}
  local hw=function(tg,am) return hit(tg,'weapon',am or 50) end
  for _,cat in ipairs(cats) do A(hit(v,cat,5)) end;A(#rec==#cats)
  for i,cat in ipairs(cats) do A(rec[i][2]==cat and rec[i][3]==v and rec[i][1]==a) end
  A(hw(v,1000) and life:life_status(v)=='downed')
  local vc=v.Character.Controller;local hpd=vc.Health;A(not hw(v) and vc.Health==hpd)
  lh:advance(C.Survival.DownedSec+1);A(life:life_status(v)=='dead' and not hw(v))
  local off=LH.player(6343,2,0);lh:add(off);lh.runtime:on_player_removing(off);A(not hw(off))
  _G.Vector2={New=function(x,y) return {x=x,y=y} end};_G.Color={New=function(...) return {...} end}
  local st,wr=CS.new({initial_now=100});local root,np=E.node({Name='UIRoot'}),function() end
  vw=RV.mount(root,st,{hud={AV.spec()},services={send_weapon=np,notify=np,aim_direction=function() return {x=0,y=0,z=1} end,get_device_resolution=function() return {x=1920,y=1080} end},create_node=function(k,pr) pr=pr or {};pr.Kind,pr.TouchEnabled,pr.Text=k,k=='EUIButton',pr.Text or pr.ButtonText or '';return E.node(pr) end})
  for _,s in ipairs({{12,'weapon'},{5,'hunger'},{20,'burn'},{30,'grill'}}) do
    wr:ingest_event('DamageNotice',{amount=s[1],category=s[2],targetUserId=1,position={x=1,y=2,z=3}})
    local fl=root:FindFirstChild('DamageFloat',true);A(fl and fl.Text==tostring(s[1]))
  end
  local p1,p2,p3={UserId=100},{UserId=91},{UserId=200};local rk=ATP.order({{player=p1,damage=0,distance=4},{player=p2,damage=0,distance=4},{player=p3,damage=50,distance=100}})
  A(rk[1].player==p3 and rk[2].player==p2 and rk[3].player==p1);local f=io.open('server/gameplay/fish/phases/combat.lua','rb');A(f);local src=f:read('a');f:close();A(src:find('AiTargetPolicy.order',1,true))
end
describe('6',function()
  after_each(function() if vw then vw:dispose() end;if wx then wx:tear_down() end;if sh then sh:shutdown() end;if lh then lh:shutdown() end;_G.Vector2,_G.Color,vw,wx,sh,lh=sv2,scol,nil,nil,nil,nil end)
  it('6-14 6-15 6-16 6-17 6-18 6-19 6-20 6-21 6-22 6-23 6-24 6-25 6-27 6-32 6-33 6-34 6-38',run)
end)