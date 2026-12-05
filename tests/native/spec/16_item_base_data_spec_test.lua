local R,A,T=require,assert,type
local IC,GC,FC,IS,LH,SF=R'common.cfg.items',R'common.rules.game_cfg',R'common.rules.fish_catch',R'common.rules.inventory_stack',R'tests.support.life_host',R'tests.support.spec_player_fixture'
local D,M=IC.Definitions,IC.SourceIdMap
local function S(x) return T(x)=='string' end
local function N(x) return T(x)=='number' end
local function DM(i) return D[M[i]] end
local TY={['食物']=1,['极品食物']=1,['鱼饵']=1,['鱼竿']=2,['近战武器']=2,['远程武器']=2,['爆炸物']=2,['过关道具']=2,['属性道具']=2,['特殊道具']=2,['自救道具']=2}
it('16-01/16-02/16-03/16-05/16-08/16-09/16-10/16-11/16-12/16-13/16-14/16-15/16-16/16-17',function()
  local n,bb,nb,seen,used,ren=0,0,0,{},{},{[64]=1,[109]=1,[111]=1,[146]=1,[147]=1}
  for id,it in pairs(D) do
    local si,ty=it.SourceId,it.Type;n=n+1
    A(N(si) and seen[si]==nil and S(it.Name) and #it.Name>0 and TY[ty] and N(it.EatPercent or 0) and N(it.BasePrice) and it.BasePrice>=0 and it.source=='物品表!R'..(si+1) and M[si]==id)
    seen[si],used[ty]=id,true
    if TY[ty]==2 then A((it.EatPercent or 0)==0) end
    if it.SourceName~=nil then A(ren[si] and S(it.DecisionSource)) end
    if ty=='鱼饵' then if it.BossBait then bb=bb+1;A(it.Container==nil) else nb=nb+1;A(it.Container=='bait') end end
  end
  A(n==172 and bb==7 and nb==7);for s=1,172 do A(seen[s]) end;for k in pairs(TY) do A(used[k]) end
  for _,k in ipairs{'tilapia','starterRod','shrimpTicket','abeShotgun'} do A(D[k]) end
  A(D.abeShotgun.SourceId==165 and M[165]=='abeShotgun' and M[166]=='item165' and M[172]=='item171' and DM(172).Name=='肾上腺素')
  local tok=0;for _,ch in ipairs(GC.Content.Exchanges or {}) do for _,k in ipairs{ch.EliteToken,ch.BossToken} do if k then A(IS.is_token(k) and D[k].Type=='极品食物');tok=tok+1 end end end
  A(tok==14 and not IS.is_token'item7')
  local sp,bg=M[168],M[169]
  A(sp=='item167' and bg=='item168' and D[sp].Name=='加速药水' and D[bg].Name=='变大药水' and D[sp].Type=='属性道具' and D[bg].Type=='属性道具' and GC.Items.PotionLimits[sp]==20 and GC.Items.PotionLimits[bg]==10)
  local h,p=LH.start{now=0},SF.make_player(1605,0,0);h:add(p);A(not h.runtime.life:can_eat(p,sp) and not h.runtime.life:can_eat(p,bg));h:shutdown()
  local w,t=DM(109),DM(111)
  A(w.Name=='沧龙翅' and w.SourceName=='沧龙肉' and w.BasePrice==2000 and w.EatPercent==50 and t.Name=='沧龙尾' and t.SourceName=='沧龙头' and t.BasePrice==4000 and t.EatPercent==50 and DM(93).Name=='鹰翅膀' and DM(64).Name=='三联鲨鱼头' and DM(64).SourceName=='三连鲨鱼头')
  local gn,GD,GM=0,GC.Items.Definitions,GC.Items.SourceIdMap
  for k,df in pairs(GD) do gn=gn+1;local rw=A(D[k]);A(rw.SourceId==df.SourceId and rw.Name==df.Name and rw.BasePrice==df.BasePrice) end
  A(gn==172);for s=1,172 do local k=GM[s];A(k==M[s] and GD[k].SourceId==s) end
  local bs=GD.bass;A(bs.BasePrice==6 and FC.price(bs,1)==6 and FC.price(bs,1.5)==9 and FC.price(bs,2)==12 and FC.price(bs,1.5)>bs.BasePrice)
  local raw,emp,val=A(loadfile'common/cfg/items.lua')(),0,0
  for _,it in pairs(raw.Definitions) do if it.Icon==nil then emp=emp+1 else A(S(it.Icon) and it.Icon:match'^official://image/%d+$');val=val+1 end end
  A(emp>0 and val>0)
end)
