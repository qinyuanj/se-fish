local R=require
local C,FC,IP=R('common.rules.game_cfg'),R('common.rules.fish_catch'),R('server.host.interaction_points')
local World,RG=R('tests.support.economy_world'),R('tests.support.random_guard')
local BAR,eq,ok=C.Items.ContainerId.ItemBar,assert.same,assert

describe('13',function()
  it('13-01 13-02 13-04 13-05 13-06 13-09 13-10 13-11',function()
    local ph,dbg,w=C.Platform.Placeholder.Enabled,C.Debug and C.Debug.Enabled,World.new()
    local function cp() return w.data.extra.compendium end
    local function ld(f,m,s) return w:landing(f,m,s) end
    local c,z,n={normal=0,rare=0,elite=0,boss=0},{},0; eq(7,#C.Zones)
    for _,zone in ipairs(C.Zones) do z[zone.Id]=0 end
    for id,sp in pairs(C.Fish) do ok(type(id)=='string' and c[sp.Tier] and z[sp.ZoneId]); c[sp.Tier],z[sp.ZoneId],n=c[sp.Tier]+1,z[sp.ZoneId]+1,n+1 end
    eq({98,42,42,7,7},{n,c.normal,c.rare,c.elite,c.boss}); for _,zone in ipairs(C.Zones) do eq(14,z[zone.Id]) end
    C.Debug,C.Platform.Placeholder.Enabled,w.rolls={Enabled=true},true,{1000}
    ok(w:blindbox_action({action='Draw',count=1,seq=1}))
    ok(w.platform:handle_action(w.player,{action='PlaceholderOutcome',outcome='success'})); w:drain()
    ok(w.data:item_count('item7')>=1 and cp().weights.item7==nil and (cp().total or 0)==0)
    w.data:grant_item('item120',1); ok(cp().weights.item120==nil and (cp().total or 0)==0)
    local npc; for _,x in ipairs(C.Interact.Fishermen) do if x.ZoneId=='volcanoIsland' then npc=x; break end end
    eq('achievement.final',ok(npc).Exchange.item112); w.data:grant_item('item112',1)
    for i,e in pairs(w.data.data.containers[BAR]) do if e and e.itemId=='item112' then w.data.data.selected_slot=i; break end end
    local pos=IP.zone_snapshot and IP.zone_snapshot.AnchorPositions or {}
    for _,name in ipairs(npc.AnchorNames) do if pos[name] then w.player.Character.Position={x=pos[name].x,y=pos[name].y,z=pos[name].z}; break end end
    w:persist_ready(); ok(w.runtime:dispatch_interact(w.player,{target='fisherman',action='Feed',seq=1})); w:drain()
    eq({true,0},{w.data.extra.achievements.final,w.data:item_count('item112')})
    eq(nil,cp().unlocked.bass); ok(ld('bass',1.0,101) and cp().unlocked.bass); w:request('CompendiumRequest',{seq=1})
    local snap=w:last_result('CompendiumState'); eq({'ready',true},{snap.state,snap.unlocked.bass})
    local sp=ok(C.Fish.bass); local w1,w2,w3=FC.weight(sp,1.0),FC.weight(sp,1.4),FC.weight(sp,0.9)
    ok(w3<w1 and w1<w2); eq(w1,cp().weights.bass); ok(ld('bass',1.4,302)); eq(w2,cp().weights.bass); ok(ld('bass',0.9,303)); eq(w2,cp().weights.bass)
    ok(ld('eel',1.2,202)); ld('eel',1.2,202); ld('eel',1.2,202); w.data:grant_item('item9',2); eq({4,1},{cp().total,cp().catches.eel})
    w:tear_down(); RG.restore(); C.Platform.Placeholder.Enabled=ph; if C.Debug then C.Debug.Enabled=dbg end
  end)
end)
