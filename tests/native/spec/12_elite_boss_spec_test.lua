local R=require
local C,BM,Islet=R('common.rules.game_cfg'),R('common.cfg.boss_moves'),R('tests.support.isle_combat')
local eq,ok,K=assert.same,assert,'server.host.ability_api'

describe('12',function()
  it('12-01 12-02 12-03 12-12 12-20 12-22 12-23 12-25 12-27 12-47 12-48',function()
    local api,env,hits=package.loaded[K],nil,{}
    package.loaded[K]=nil
    local function drop(z,fid,d)
      if env then env:tear_down() end
      env,hits=Islet.new(z),{}
      local ch=env.player.Character; local c=ch.Controller; c.Health=1e5
      local o=c.TakeDamage; c.TakeDamage=function(s,dmg) hits[#hits+1]={env.now,dmg}; return o(s,dmg) end
      local p=env:drop(fid).carrier.body.Position; ch.Position=env.vec(p.x,p.y,p.z+(d or 1.5))
    end
    local function hof(dmg) local o={}; for _,h in ipairs(hits) do if h[2]==dmg then o[#o+1]=h[1] end end; return o end
    local cl,br=BM.get('shrimp','claw'),BM.get('godzilla','breath')
    eq({15,5,10,'lethal'},{cl.Schedule.ActivitySec,cl.Schedule.StunSec,br.Range,br.Damage.Kind})
    for _,x in ipairs({
      {'fish48Boss','throw',100,35},{'fish48Boss','dive',260,35},{'mosasaur','bite',300,35},
      {'mosasaur','contact',150,35},{'dragon','rain',50,nil,10,30},{'kingCrab','jab',15,nil,2.5,5},
      {'crabBoss','spin',30,nil,3,25},{'swordfish','jump',100,20,5,50},{'shark','jump',200,25,10,20},
      {'walrus','charge',120,25,2.5,40},{'orca','tail',160,30,4,10},{'orca','jump',240,30,10,25},
      {'godzilla','stomp',150,50,10,2},
    }) do
      local r=ok(BM.get(x[1],x[2])); eq(x[3],r.Damage.Value); if x[4] then ok(r.Damage.Value~=x[4]) end; if x[5] then eq({x[5],x[6]},{r.Range,r.Schedule.Sec}) end
    end
    for _,c in ipairs({
      {'dragon','peck',2,'fish16Boss',50,1.5,4.8,1.45,1.65},{'swordfish','swing',4,'fish31Elite',20,nil,4.5},
      {'shark','sweep',4,'fish32Boss',25,3,6.5},{'walrus','swing',5,'fish39Elite',25,nil,4.5},
      {'orca','claw',5,'fish40Boss',30,2,4.5,1.9,2.15},
    }) do
      local r=BM.get(c[1],c[2]); eq({c[5],c[5]},{r.Damage.Value,C.Fish[c[4]].Attack}); if c[6] then eq(c[6],r.Schedule.Sec) end
      drop(c[3],c[4],1.5); env:advance(env.now+c[7]); local l=hof(c[5]); ok(#l>=2); if c[8] then local g=l[2]-l[1]; ok(g>=c[8] and g<=c[9]) end
    end
    local rl=BM.get('shark','roll')
    eq({'contact',25,'contact'},{rl.Damage.Kind,rl.Damage.Value,rl.Schedule.Kind})
    drop(4,'fish32Boss',6); local ctrl=env.player.Character.Controller; local hp=ctrl.Health
    env:advance(env.now+3); ok(ctrl.Health<hp and #hof(25)>=1); env:tear_down(); package.loaded[K]=api
    for _,r in ipairs(BM.Rows) do ok(type(r.Dodge)=='table' and r.Dodge.Kind~='none') end
    local bs=C.FishUnit.BossEscapeSec or 300
    ok(bs>=300 and (C.FishUnit.EliteEscapeSec or 180)>=180)
    local best,rods,weps=0,0,0
    for _,r in ipairs(C.Shop.Catalog) do
      local p=r.page
      if p=='钓具' or p=='武器' then eq(nil,r.beans); ok(type(r.price)=='number' and r.price>0); if p=='钓具' then rods=rods+1 else weps=weps+1 end end
      if p=='武器' and (r.currency==nil or r.currency=='gold') then
        local g,m=C.Ability.Guns[r.itemKey],C.Ability.MeleeWeapons[r.itemKey]
        local gi,mi=g and (g.IntervalSec or g.Cooldown),m and (m.IntervalSec or m.Cooldown or 1)
        if g and g.Damage and gi and gi>0 then best=math.max(best,g.Damage*(g.Pellets or 1)/gi) end
        if m and m.Damage and mi>0 then best=math.max(best,m.Damage/mi) end
      end
    end
    ok(best>0 and best*bs>C.Fish.fish56Boss.Health and rods>=7 and weps>=1); eq(6,#C.Ferry.Routes)
    for _,rt in ipairs(C.Ferry.Routes) do ok(type(rt.Outbound.Ticket)=='string' and rt.Return.Beans==nil and rt.Return.Price>=0) end
  end)
end)
