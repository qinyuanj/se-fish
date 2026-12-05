-- 9-04 9-05
local G,sig,Link=require("common.rules.game_cfg"),require("tests.support.eui_double").Signal,assert(loadfile("tests/support/local_link.lua"))()
local ok,same,VMT=assert,assert.same,nil
VMT={
  __add=function(a,b) return setmetatable({x=a.x+b.x,y=a.y+b.y,z=a.z+b.z},VMT) end,
  __sub=function(a,b) return setmetatable({x=a.x-b.x,y=a.y-b.y,z=a.z-b.z},VMT) end,
  __mul=function(a,b) if type(a)=="number" then a,b=b,a end; return setmetatable({x=a.x*b,y=a.y*b,z=a.z*b},VMT) end,
}
local function vec(x,y,z) return setmetatable({x=x or 0,y=y or 0,z=z or 0},VMT) end
local function at(dx) return vec(241+(dx or 0),6,0) end
describe("§09",function()
  local lk,oq
  local function j(id,dx) return lk:join(id,{position=at(dx)}) end
  local function sr(p) local f; for _,r in ipairs(lk.sent.SquadResult or {}) do if r.userId==p.UserId then f=r.payload end end; return f end
  local function inv(a,b) lk:Squad(a,{action="Invite",targetUserId=b.UserId}) end
  local function acc(a,b) lk:Squad(a,{action="Accept",fromUserId=b.UserId}) end
  local function sqa(a,act) lk:Squad(a,{action=act}) end
  local function hp(p) return p.Character.Controller.Health end
  before_each(function()
    oq=rawget(_G,"Quaternion"); local fwd=function() return vec(0,0,1) end
    local q0=function(x,y,z,w) return {x=x or 0,y=y or 0,z=z or 0,w=w or 1,GetForward=fwd} end
    _G.Quaternion={FromEuler=q0,FromEulerAngles=q0,New=q0}; lk=Link.open(); _G.Vector3={New=vec}
    local og,seq=_G.game.GetService,0
    _G.game.GetService=function(self,name)
      local svc=og(self,name)
      if name=="World" and type(svc)=="table" and type(svc.CreateUnit)=="function" then
        local oc=svc.CreateUnit
        return setmetatable({CreateUnit=function(ws,k,pr)
          local u=oc(ws,k,pr); seq=seq+1; u.UnitId=u.UnitId or seq
          u.OnLiftedBegin,u.OnLiftedEnd=u.OnLiftedBegin or sig(),u.OnLiftedEnd or sig()
          u.AddNoCollisionPairWithUnit=u.AddNoCollisionPairWithUnit or function() end
          u.Rotation=u.Rotation or {GetForward=fwd}
          if pr and pr.EnableController and not u.Controller then
            u.Controller={Health=300,MaxHealth=300,HealthChanged=sig(),Died=sig(),TakeDamage=function(c,a) c.Health=math.max(0,c.Health-a); c.HealthChanged:Fire(c.Health) end}
          end
          return u
        end},{__index=svc})
      end
      return svc
    end
  end)
  after_each(function() lk:close(); _G.Quaternion=oq end)
  it("9-04 9-05",function()
    local a,b,c=j(9401,0),j(9402,1),j(9403,2); local rt=lk.lifeHost.runtime; local w=rt:get_world()
    a.Character.Controller.Lift=function(_,bd) if bd and bd.OnLiftedBegin then bd.OnLiftedBegin:Fire(a.Character) end end
    ok(rt:receive_landed(a,{fishId="bass",mult=1,reelSerial=9401}) and rt:drop_fish(a))
    local sn=rt:fish_snapshot(); local fish=sn[#sn]; ok(rt:damage_fish(fish.id,10))
    local af; for _,r in ipairs(rt:fish_snapshot()) do if r.id==fish.id then af=r; break end end
    ok(af and af.health<fish.health)
    local loot=ok(lk:Loot("bass",at(0)))
    same(1,#lk:loot_snapshot()); ok(lk:leave(a)); same(1,#lk:loot_snapshot())
    ok(lk:pickup(b,loot.id or loot.Id) and not lk:pickup(c,loot.id or loot.Id)); same(0,#lk:loot_snapshot())
    ok(not rt:get_player_tree(b.UserId).ferry_routes and not rt:get_player_tree(c.UserId).ground_loot and w.ferry)
    for _,zc in ipairs(G.Zones) do local z=w:get_zone(zc.Id); ok(z and z.ground_loot and z.bait_spots and z.ferry_routes) end

    local a1,a2,tgt=j(9501,0),j(9502,0.5),j(9503,1); local vt,mhp=lk.managers.Vitals,G.Vitals.MaxHealth; local hit=vt:new_hit(a1,"melee")
    local o1,d1=vt:apply_hit(hit,tgt,40); local o2,d2=vt:apply_hit(hit,tgt,40)
    ok(o1 and not o2 and not d2); same({40,mhp-40},{d1,hp(tgt)})
    ok(lk:leave(tgt)); local re=j(9503,1); local hp0=hp(re)
    ok(not vt:apply_hit(hit,re,40)); same(hp0,hp(re))
    ok(vt:apply_hit(vt:new_hit(a1,"gun"),re,mhp+50) and not vt:apply_hit(vt:new_hit(a2,"gun"),re,mhp+50))
    same({"downed",1},{lk:phase(re),hp(re)})

    local p1,p2,p3,p4=j(9511,0),j(9512,0.5),j(9513,1),j(9514,1.5); local sq=lk.managers.Squad
    inv(p1,p2); acc(p2,p1); ok(sr(p2).ok); same(2,sq:count(p1))
    acc(p2,p1); local da=sr(p2); ok(not da.ok); same({"no-invite",2},{da.reason,sq:count(p1)})
    inv(p1,p3); sqa(p3,"Decline"); ok(sr(p3).ok); sqa(p3,"Decline"); same("no-invite",sr(p3).reason)
    inv(p1,p3); inv(p1,p4); acc(p3,p1); acc(p4,p1)
    ok(sq:same_squad(p1,p3) and not sq:same_squad(p1,p4)); same({3,"full"},{sq:count(p1),sr(p4).reason})
    ok(lk:leave(p3)); same(2,sq:count(p1))
    local p3b=j(9513,1); ok(sq:same_squad(p1,p3b)); same(3,sq:count(p1))
    acc(p3b,p1); ok(not sr(p3b).ok); same(3,sq:count(p1))
    sqa(p3b,"Leave"); same(2,sq:count(p1))
    local function ln() local n=0; for _,r in ipairs(lk.sent.SquadState or {}) do if r.payload and r.payload.notice=="left" then n=n+1 end end; return n end
    local s0=ln(); sqa(p1,"Leave"); ok(not sq:same_squad(p1,p2)); same({0,0},{sq:count(p1),sq:count(p2)})
    sqa(p2,"Leave"); sqa(p1,"Leave"); same({0,0,s0+2},{sq:count(p1),sq:count(p2),ln()})
  end)
end)
