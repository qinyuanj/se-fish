local R,A,T,fl=require,assert,type,math.floor
local FC,IC,GC,Catch,Snap=R'common.cfg.fish',R'common.cfg.items',R'common.rules.game_cfg',R'common.rules.fish_catch',R'server.runtime.fish_snapshot'
local FD,ID,Z=FC.Definitions,IC.Definitions,{'fishPond','shrimpPond','crabLake','forestIsland','beachIsland','reefIsland','volcanoIsland'}
local function S(x) return T(x)=='string' end
local G={}
for _,z in ipairs(Z) do G[z]={normal={},rare={},elite={},boss={},all={}} end
for _,r in pairs(FD) do local g=A(G[r.ZoneId]);g.all[#g.all+1],g[r.Tier][#g[r.Tier]+1]=r,r end
for _,z in ipairs(Z) do for _,t in ipairs{'normal','rare','elite','boss','all'} do table.sort(G[z][t],function(a,b) return a.SourceId<b.SourceId or (a.SourceId==b.SourceId and a.Id<b.Id) end) end end
it('5-02/5-04/5-05/5-06/5-07/5-08/5-09/5-10/5-11/5-12/5-13/5-14/5-15/5-16/5-17/5-18',function()
  local total,rows,nums=0,{},{'SourceId','Health','Attack','Speed','EscapeSec','BaseWeight','RodLevel','DrawWeight'}
  local esc,ban={normal=1,rare=1,elite=180,boss=300},{['沧龙肉']=1,['沧龙头']=1,['翅膀']=1,['三连鲨鱼头']=1}
  for id,r in pairs(FD) do
    total=total+1;for _,k in ipairs(nums) do A(T(r[k])=='number') end
    A(S(r.Name) and #r.Name>0 and S(r.Tier) and (r.Bait==0 or S(r.Bait)) and r.BaseWeight>0 and r.EscapeSec==esc[r.Tier])
    local nr=r.Tier=='normal' or r.Tier=='rare'
    if nr then local it=A(ID[id]);A(r.Attack==0 and it.BasePrice==r.BasePrice and Catch.price(it,1.5)==fl(it.BasePrice*1.5+1e-9))
    else A(r.Attack>0 and r.BasePrice==0);for _,dr in ipairs(r.Drops) do A(ID[dr.ItemId].BasePrice>0) end end
    A(T(r.Drops)=='table' and #r.Drops>=(nr and 1 or 2))
    for _,dr in ipairs(r.Drops) do local c=dr.Count;A(ban[A(ID[dr.ItemId]).Name]==nil and T(c)=='number' and c==fl(c) and c>=1) end
    local rn=tonumber(tostring(r.source):match'^钓鱼表!R(%d+)$');A(rn and rn>=2 and rn<=99 and rows[rn]==nil);rows[rn]=id
  end
  A(total==98);for n=2,99 do A(rows[n]) end
  A(ID[FD.fish32Boss.Drops[2].ItemId].Name=='三联鲨鱼头' and ID[FD.fish47Elite.Drops[1].ItemId].Name=='鹰翅膀' and ID[FD.fish55Elite.Drops[1].ItemId].Name=='沧龙翅' and ID[FD.fish55Elite.Drops[2].ItemId].Name=='沧龙尾')
  local wn,wr={8,8,8,32,24,16},{2,2,2,8,6,4}
  for idx,zid in ipairs(Z) do
    local z,seen=G[zid],{}
    local n1,r1,e1,b1=z.normal[1],z.rare[1],z.elite[1],z.boss[1]
    A(n1.Bait==0 and r1.Bait==0 and n1.SourceId==r1.SourceId and e1.DrawWeight==10 and b1.DrawWeight==100 and b1.RodLevel==1 and e1.RodLevel==idx and S(e1.Bait) and ID[e1.Bait] and S(b1.Bait) and ID[b1.Bait])
    for i=1,6 do local n,r=z.normal[i],z.rare[i];A(n.DrawWeight==wn[i] and r.DrawWeight==wr[i] and n.SourceId==r.SourceId and n.Health==r.Health and n.Attack==r.Attack and n.Speed==r.Speed and n.EscapeSec==r.EscapeSec);if i>=2 then A(S(n.Bait) and ID[n.Bait] and S(r.Bait) and ID[r.Bait]) end end
    for _,r in ipairs(z.all) do local k,l=r.SourceId..':'..r.Tier,r.RodLevel;A(l==fl(l) and l>=1 and l<=7 and seen[k]==nil and FC.SourceIdMap[k]==r.Id);seen[k]=r.Id end
    for _,c in ipairs{{e1,180},{b1,300}} do local f,s=c[1],c[2];A(GC.Fish[f.Id].EscapeSec==s);local sn=Snap.fish_row{Id='l-'..f.Id,fish_id=f.Id,zone_id=zid,State='combat',flee_at=1000+s,carrier={Health=f.Health,Position={x=0,y=0,z=0}}};A(sn.flee_sec==s and sn.flee_at==1000+s) end
  end
  A(FD.tilapia and FD.item7 and FD.rareShrimp and FD.tilapia.SourceId==FD.item7.SourceId and FD.shrimp.SourceId==FD.rareShrimp.SourceId and FD.item10.Name=='极品鲶鱼' and FD.item10.SourceId==4 and FD.rareMilkLobster.BaseWeight==50 and FD.milkLobster.BaseWeight==10 and FD.item107.BaseWeight==10000 and FD.item101.BaseWeight==15000)
end)
