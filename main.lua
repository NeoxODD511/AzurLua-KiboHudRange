local bridge=require('bridge')
local overlay_src=require('overlay')

local mod={manages_status=true}
local worldType
local applied=false
local records={}
local aoi_records={}
local tracked={}
local tracked_order={}
local tracked_dirty=false
local elapsed=0
local last_status_msg=nil
local overlay_env=nil
local overlay_installed=false
local daily_loaded=false
local current_day=nil
local last_overlay_text=nil
local last_f9=false

local VK_F9=0x78

local MAP_NAMES={
  [100]='图1·新芽森林',
  [101]='图2·黯冬湖',
}

local function key_of(g,obj)
  local ok,h=pcall(g.invoke,obj,'GetHashCode',{})
  if ok and type(h)=='number' then return h end
  return tostring(obj)
end

local function range_sq(ctx)
  local meters=ctx.setting('range_m',5000)
  if type(meters)~='number' or meters<50 then meters=5000 end
  return meters*meters,meters
end

local function read_vec3(g,v)
  if not v then return nil end
  local ok_x,x=pcall(g.get,v,'x')
  local ok_y,y=pcall(g.get,v,'y')
  local ok_z,z=pcall(g.get,v,'z')
  if ok_x and ok_y and ok_z and type(x)=='number' and type(y)=='number' and type(z)=='number' then
    return {x=x,y=y,z=z}
  end
  return nil
end

local function fmt_pos(p)
  if not p then return '未知' end
  return string.format('(%.1f, %.1f, %.1f)',p.x,p.y,p.z)
end

local function calc_dist(a,b)
  if not a or not b then return nil end
  local dx,dy,dz=a.x-b.x,a.y-b.y,a.z-b.z
  return math.sqrt(dx*dx+dy*dy+dz*dz)
end

local function calc_dir8(from,to)
  if not from or not to then return '' end
  local dx,dz=to.x-from.x,to.z-from.z
  if math.abs(dx)<1 and math.abs(dz)<1 then return '脚下' end
  -- atan(dx, dz): 0=正北(+z), 90=正东(+x), 180=正南(-z), -90=正西(-x)
  local deg=math.deg(math.atan(dx,dz))
  if deg<0 then deg=deg+360 end
  local dirs={'正北','东北','正东','东南','正南','西南','正西','西北'}
  local idx=(math.floor((deg+22.5)/45)%8)+1
  return dirs[idx]
end

local function short_name(dn)
  if type(dn)~='string' or dn=='' then return '闪光奇波' end
  local head=dn:match('^([^%-]+)')
  return (head and head~='') and head or dn
end

local function get_map_info(g)
  local mapId,probePos,sceneId,areaId,subAreaId=0,nil,0,0,0
  local ok_aoi,aoi=pcall(g.invoke,worldType,'get_AOI',{})
  if ok_aoi and aoi then
    local ok_m,mid=pcall(g.get,aoi,'m_MapId')
    if ok_m and type(mid)=='number' then mapId=mid end
    local ok_p,pp=pcall(g.get,aoi,'m_ProbePos')
    if ok_p and pp then probePos=read_vec3(g,pp) end
  end
  local ok_am,am=pcall(g.invoke,worldType,'get_areaManager',{})
  if ok_am and am then
    local ok_as,as=pcall(g.get,am,'curAreaState')
    if ok_as and as then
      local ok1,v1=pcall(g.get,as,'_sceneId'); if ok1 and type(v1)=='number' then sceneId=v1 end
      local ok2,v2=pcall(g.get,as,'_curAreaId'); if ok2 and type(v2)=='number' then areaId=v2 end
      local ok3,v3=pcall(g.get,as,'_curSubAreaId'); if ok3 and type(v3)=='number' then subAreaId=v3 end
    end
  end
  return mapId,probePos,sceneId,areaId,subAreaId,aoi
end

local function lookup_server_info(g,worldMapId)
  local pos,specialType,colorfulId,srvMapId=nil,nil,nil,nil
  local ok_s,svc=pcall(g.invoke,worldType,'get_service',{})
  if not ok_s or not svc then return pos,specialType,colorfulId,srvMapId end
  local ok_m,ms=pcall(g.get,svc,'map')
  if not ok_m or not ms then return pos,specialType,colorfulId,srvMapId end
  local ok_srv,srv=pcall(g.get,ms,'m_Server')
  if not ok_srv or not srv then return pos,specialType,colorfulId,srvMapId end
  local ok_osd,osd=pcall(g.get,srv,'m_ObjectServerDatas')
  if not ok_osd or not osd then return pos,specialType,colorfulId,srvMapId end
  local ok_has,has=pcall(g.invoke,osd,'ContainsKey',{'System.Int32'},worldMapId)
  if not ok_has or has~=true then return pos,specialType,colorfulId,srvMapId end
  local ok_item,item=pcall(g.invoke,osd,'get_Item',{'System.Int32'},worldMapId)
  if not ok_item or not item then return pos,specialType,colorfulId,srvMapId end
  local ok_mid,mid=pcall(g.get,item,'mapId')
  if ok_mid and type(mid)=='number' and mid>0 then srvMapId=mid end
  local ok_hb,hb=pcall(g.get,item,'hasBornPositionSet')
  if ok_hb and hb==true then
    local ok_bp,bp=pcall(g.get,item,'bornPosition')
    if ok_bp and bp then pos=read_vec3(g,bp) end
  end
  local ok_sd,sd=pcall(g.get,item,'_syncData')
  if ok_sd and sd then
    local ok_st,st=pcall(g.get,sd,'<SpecialType>k__BackingField')
    if ok_st and type(st)=='number' then specialType=st end
    local ok_ci,ci=pcall(g.get,sd,'<ColorfulId>k__BackingField')
    if ok_ci and type(ci)=='number' then colorfulId=ci end
    if not srvMapId then
      local ok_sm,sm=pcall(g.get,sd,'mapId')
      if ok_sm and type(sm)=='number' and sm>0 then srvMapId=sm end
    end
  end
  return pos,specialType,colorfulId,srvMapId
end

local function lookup_entity_name(g,tgt)
  local ok_eh,eh=pcall(g.get,tgt,'EntityHandle')
  if not ok_eh or not eh then return nil end
  local ok_e,ent=pcall(g.get,eh,'<entity>k__BackingField')
  if not ok_e or not ent then return nil end
  local ok_dn,dn=pcall(g.invoke,ent,'get_DebugName',{})
  if ok_dn and type(dn)=='string' and dn~='' then
    return dn
  end
  return nil
end

local function classify_target(g,worldMapId)
  local ok_wmm,wmm=pcall(g.invoke,worldType,'get_WorldMapMgr',{})
  if not ok_wmm or not wmm then return true,nil end
  local ok_bd,bd=pcall(g.get,wmm,'m_WorldMapId2BriefIdDict')
  if ok_bd and bd then
    local ok_has,has=pcall(g.invoke,bd,'ContainsKey',{'System.Int32'},worldMapId)
    if ok_has and has==true then
      local ok_v,briefId=pcall(g.invoke,bd,'get_Item',{'System.Int32'},worldMapId)
      return true, ok_v and briefId or nil
    end
    return false,nil
  end
  return true,nil
end

local function apply_aoi_tweaks(ctx,g,aoi,meters)
  if not aoi then return end
  local ok_qt,qt=pcall(g.get,aoi,'m_AOIQuadTree')
  if not ok_qt or not qt then return end
  local k=key_of(g,qt)
  local rec=aoi_records[k]
  if not rec then
    local ok_h,ih=pcall(g.get,qt,'m_InvisibleHeight')
    local ok_r,ar=pcall(g.get,qt,'m_AlwaysShowCheckRange')
    rec={
      obj=qt,
      inv_h=(ok_h and type(ih)=='number') and ih or 100,
      always_r=(ok_r and type(ar)=='number') and ar or 1024,
    }
    aoi_records[k]=rec
  end
  local target_h=2000
  local target_r=math.floor(meters)
  local ok_ch,cur_h=pcall(g.get,qt,'m_InvisibleHeight')
  if ok_ch and type(cur_h)=='number' and cur_h<target_h then
    pcall(g.set,qt,'m_InvisibleHeight',target_h)
  end
  local ok_cr,cur_r=pcall(g.get,qt,'m_AlwaysShowCheckRange')
  if ok_cr and type(cur_r)=='number' and cur_r<target_r then
    pcall(g.set,qt,'m_AlwaysShowCheckRange',target_r)
  end
end

local function count_shiny()
  local n=0
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny then n=n+1 end
  end
  return n
end

local function write_tracker_file(ctx)
  local shiny_by_map,boss_list,map_keys={},{},{}
  local shiny_total=0
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it then
      if it.isShiny then
        shiny_total=shiny_total+1
        if not shiny_by_map[it.mapId] then
          shiny_by_map[it.mapId]={}
          map_keys[#map_keys+1]=it.mapId
        end
        shiny_by_map[it.mapId][#shiny_by_map[it.mapId]+1]=it
      else
        boss_list[#boss_list+1]=it
      end
    end
  end
  table.sort(map_keys)

  local lines={}
  lines[#lines+1]='============================================================'
  lines[#lines+1]='  蓝色星原：本次上线闪光奇波自动追踪记录 (已自动过滤头目)'
  lines[#lines+1]='  闪光奇波: '..tostring(shiny_total)..' 只 | 已过滤头目/气息: '..tostring(#boss_list)..' 个'
  lines[#lines+1]='============================================================'

  for _,mid in ipairs(map_keys) do
    local mname=MAP_NAMES[mid] or ('地图 Map'..tostring(mid))
    local list=shiny_by_map[mid]
    lines[#lines+1]=''
    lines[#lines+1]='['..mname..'] 闪光奇波 共 '..tostring(#list)..' 只:'
    for idx,it in ipairs(list) do
      local dstr=it.dist and string.format('%.0fm',it.dist) or '未知'
      local nstr=it.name and ('名称='..it.name..' | ') or '名称=未贴脸加载 | '
      local tstr=(it.specialType~=nil) and ('Type='..tostring(it.specialType)..' | ') or ''
      lines[#lines+1]=string.format(
        '  #%d [闪光] %s%sWorldMapId=%s | BriefId=%s | 坐标=%s | 区域(Area=%s/Sub=%s) | 发现距离=%s | 玩家坐标=%s',
        idx,nstr,tstr,tostring(it.worldMapId),tostring(it.briefId or '?'),
        fmt_pos(it.pos),tostring(it.areaId),tostring(it.subAreaId),dstr,fmt_pos(it.playerPos)
      )
    end
  end

  if shiny_total==0 then
    lines[#lines+1]=''
    lines[#lines+1]='（本次上线暂未扫描到闪光奇波）'
  end

  if #boss_list>0 then
    lines[#lines+1]=''
    lines[#lines+1]='--- [已过滤：未知气息·头目/霸主，共 '..tostring(#boss_list)..' 个] ---'
    for idx,it in ipairs(boss_list) do
      lines[#lines+1]=string.format(
        '  [头目#%d] Map=%s | WorldMapId=%s | 坐标=%s',
        idx,tostring(it.mapId),tostring(it.worldMapId),fmt_pos(it.pos)
      )
    end
  end

  pcall(ctx.write_state,'kibo_records.txt',table.concat(lines,'\n'))
end

local function serialize_daily()
  local out={}
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny then
      local px=it.pos and string.format('%.1f',it.pos.x) or ''
      local py=it.pos and string.format('%.1f',it.pos.y) or ''
      local pz=it.pos and string.format('%.1f',it.pos.z) or ''
      local nm=(type(it.name)=='string' and it.name:gsub('[|\r\n]','')) or ''
      out[#out+1]=table.concat({
        tostring(it.mapId or 0),
        tostring(it.worldMapId or 0),
        tostring(it.briefId or ''),
        tostring(it.specialType or ''),
        px,py,pz,nm
      },'|')
    end
  end
  return table.concat(out,'\n')
end

local function save_daily_cache(ctx,g)
  if not overlay_installed or not overlay_env then return end
  local payload=serialize_daily()
  local code=string.format('local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); return o and o.saveDaily(%q) or false',payload)
  pcall(bridge.execute,g,overlay_env,code,'@AZML/kibo.daily.save')
end

local function load_daily_cache(ctx,g)
  if daily_loaded or not overlay_installed or not overlay_env then return end
  daily_loaded=true
  local ok,res=pcall(bridge.execute,g,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); return o and o.loadDaily() or ""','@AZML/kibo.daily.load')
  if not ok or not res or type(res[1])~='string' or res[1]=='' then return end
  local raw=res[1]
  local restored=0
  local first=true
  for line in raw:gmatch('[^\r\n]+') do
    if first then
      current_day=line
      first=false
    elseif line:sub(1,4)~='DAY=' then
      local f={}
      local idx=1
      for part in (line..'|'):gmatch('([^|]*)|') do f[idx]=part; idx=idx+1 end
      local mid=tonumber(f[1])
      local wmid=tonumber(f[2])
      if mid and wmid and wmid>0 then
        local tid=tostring(mid)..':'..tostring(wmid)
        if not tracked[tid] then
          local x,y,z=tonumber(f[5]),tonumber(f[6]),tonumber(f[7])
          local pos=(x and y and z) and {x=x,y=y,z=z} or nil
          tracked[tid]={
            mapId=mid,
            worldMapId=wmid,
            briefId=tonumber(f[3]),
            specialType=tonumber(f[4]),
            isShiny=true,
            name=(f[8] and f[8]~='') and f[8] or nil,
            entityId=0,
            pos=pos,
            playerPos=nil,
            sceneId=mid,
            areaId=0,
            subAreaId=0,
            dist=nil
          }
          tracked_order[#tracked_order+1]=tid
          restored=restored+1
        end
      end
    end
  end
  if restored>0 then
    tracked_dirty=true
    ctx.log(string.format('[DAILY_CACHE] 已从当日存档(%s)恢复 %d 只闪光记录',tostring(current_day),restored))
  end
end

local function ensure_overlay(ctx,g)
  if overlay_installed and overlay_env then
    load_daily_cache(ctx,g)
    return true
  end
  local ok_env,env=pcall(bridge.environment,g)
  if not ok_env or not env then return false end
  overlay_env=env
  local ok_run,err=pcall(bridge.execute,g,overlay_env,overlay_src,'@AZML/kibo.overlay.init')
  if ok_run then
    overlay_installed=true
    ctx.log('[OVERLAY] 游戏内悬浮面板初始化成功 (F9 显隐)')
    load_daily_cache(ctx,g)
    return true
  else
    ctx.log('[OVERLAY] 初始化失败: '..tostring(err))
    return false
  end
end

local function update_overlay(ctx,g,mapId,probePos,live_set,meters)
  if not ensure_overlay(ctx,g) then return end
  local mname=MAP_NAMES[mapId] or ('Map'..tostring(mapId))
  local lines={}
  lines[#lines+1]=string.format('<color=#7DD3FC><b>★ 闪光追踪 [%s]</b></color>  <color=#94A3B8>F9显隐 | %dm</color>',mname,meters)
  local shown=0
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny and it.mapId==mapId then
      shown=shown+1
      if shown<=8 then
        local isLive=live_set[tid]==true
        local dot=isLive and '<color=#4ADE80>●</color>' or '<color=#FB923C>○</color>'
        local tag=isLive and '<color=#4ADE80>[可见]</color>' or '<color=#FB923C>[记忆]</color>'
        local d=calc_dist(probePos,it.pos)
        local dir=calc_dir8(probePos,it.pos)
        local dstr=d and string.format('%s %dm',dir,math.floor(d/5+0.5)*5) or '距离未知'
        local pstr=it.pos and string.format('(%.0f, %.0f)',it.pos.x,it.pos.z) or '(?)'
        lines[#lines+1]=string.format('%s <b>%s</b>  <color=#FDE047>%s</color>  <color=#CBD5E1>%s</color> %s',dot,short_name(it.name),dstr,pstr,tag)
      end
    end
  end
  if shown==0 then
    lines[#lines+1]='<color=#94A3B8>当前地图暂未记录到闪光（踩点自动记忆）</color>'
  elseif shown>8 then
    lines[#lines+1]=string.format('<color=#94A3B8>...其余 %d 只见 kibo_records.txt</color>',shown-8)
  end
  local text=table.concat(lines,'\n')
  if text~=last_overlay_text then
    last_overlay_text=text
    local code=string.format('local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); if not o then return "no_o" end local ok,r=pcall(o.update,%q,%d); return tostring(ok)..":"..tostring(r)',text,#lines)
    local ok_u,res_u=pcall(bridge.execute,g,overlay_env,code,'@AZML/kibo.overlay.upd')
    if not ok_u or (res_u and tostring(res_u[1]):sub(1,4)~='true') then
      ctx.log('[OVERLAY_UPD] ok='..tostring(ok_u)..' res='..tostring(ok_u and res_u and res_u[1] or res_u))
    end
  end
end

local function scan_targets(ctx,g,m,mapId,probePos,sceneId,areaId,subAreaId)
  local live_set={}
  local ok_d,dict=pcall(g.get,m,'m_MainScreenTipsTargets')
  if not ok_d or not dict then return 0,live_set end
  local ok_cnt,cnt=pcall(g.invoke,dict,'get_Count',{})
  if not ok_cnt or type(cnt)~='number' or cnt<=0 then return 0,live_set end

  local ok_en,enum=pcall(g.invoke,dict,'GetEnumerator',{})
  if not ok_en or not enum then return cnt,live_set end

  local shiny_live=0
  local guard=0
  while guard<64 do
    guard=guard+1
    local ok_mv,moved=pcall(g.invoke,enum,'MoveNext',{})
    if not ok_mv or moved~=true then break end
    local ok_cur,kv=pcall(g.invoke,enum,'get_Current',{})
    if ok_cur and kv then
      local ok_k,wmId=pcall(g.invoke,kv,'get_Key',{})
      local ok_v,tgt=pcall(g.invoke,kv,'get_Value',{})
      if ok_k and wmId and ok_v and tgt then
        local srvPos,sType,cId,srvMapId=lookup_server_info(g,wmId)
        -- 切图瞬间 AOI.m_MapId 可能慢半拍：优先使用服务端对象自带的真实 mapId，若两者冲突则跳过本次过渡帧
        local realMapId=(srvMapId and srvMapId>0) and srvMapId or mapId
        if not (srvMapId and srvMapId>0 and mapId>0 and srvMapId~=mapId) then
        local tid=tostring(realMapId)..':'..tostring(wmId)
        local isShiny,briefId=classify_target(g,wmId)
        if sType~=nil and sType>0 then isShiny=true end
        if isShiny then
          shiny_live=shiny_live+1
          live_set[tid]=true
        end
        local ok_eid,eid=pcall(g.get,tgt,'EntityId')
        local ok_hrp,hrp=pcall(g.get,tgt,'HasRefreshPosition')
        local pos=nil
        if ok_hrp and hrp==true then
          local ok_rp,rp=pcall(g.get,tgt,'RefreshPosition')
          if ok_rp and rp then pos=read_vec3(g,rp) end
        end
        if not pos then pos=srvPos end
        local kiboName=lookup_entity_name(g,tgt)
        local dist=calc_dist(probePos,pos)

        local existing=tracked[tid]
        if not existing then
          existing={
            mapId=realMapId,
            worldMapId=wmId,
            briefId=briefId,
            isShiny=isShiny,
            name=kiboName,
            specialType=sType,
            colorfulId=cId,
            entityId=(ok_eid and type(eid)=='number') and eid or 0,
            pos=pos,
            playerPos=probePos,
            sceneId=sceneId,
            areaId=areaId,
            subAreaId=subAreaId,
            dist=dist
          }
          tracked[tid]=existing
          tracked_order[#tracked_order+1]=tid
          tracked_dirty=true
          ctx.log(string.format(
            '[%s] map=%s wmId=%s brief=%s name=%s type=%s pos=%s dist=%s',
            isShiny and 'SHINY_FOUND' or 'BOSS_FILTERED',
            tostring(realMapId),tostring(wmId),tostring(briefId or 'nil'),
            tostring(kiboName or '?'),tostring(sType or '?'),
            fmt_pos(pos),dist and string.format('%.0fm',dist) or '?'
          ))
        else
          local changed=false
          if (not existing.pos) and pos then existing.pos=pos; existing.dist=dist; changed=true end
          if (not existing.name) and kiboName then
            existing.name=kiboName; changed=true
            ctx.log('[SHINY_NAME] '..tid..' -> '..kiboName)
          end
          if (existing.specialType==nil) and sType~=nil then existing.specialType=sType; changed=true end
          if (existing.entityId==0) and ok_eid and type(eid)=='number' and eid>0 then existing.entityId=eid; changed=true end
          if changed then tracked_dirty=true end
        end
        end
      end
    end
  end
  pcall(g.invoke,enum,'Dispose',{})
  return shiny_live,live_set
end

function mod.on_start(ctx)
  worldType=nil;applied=false;records={};aoi_records={}
  tracked={};tracked_order={};tracked_dirty=true
  elapsed=0;last_status_msg=nil
  overlay_env=nil;overlay_installed=false;daily_loaded=false;current_day=nil;last_overlay_text=nil;last_f9=false
  write_tracker_file(ctx)
end

function mod.on_tick(ctx,dt)
  -- F9 快捷键切换游戏内浮窗显隐（实时响应，不等 0.5s）
  if overlay_installed and overlay_env then
    local down=ctx.key_down and ctx.key_down(VK_F9)==true or false
    if down and not last_f9 then
      pcall(bridge.execute,ctx.game,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); if o then o.toggle() end','@AZML/kibo.overlay.tog')
    end
    last_f9=down
  end

  if not ctx.world_ready() then return end
  elapsed=elapsed+math.min(dt,1)
  if elapsed<1.0 then return end
  elapsed=0

  local g=ctx.game
  worldType=worldType or g.find('Lens.Gameplay.Modules.Azur','AzurWorld')
  if not worldType then return end
  local ok,m=pcall(g.invoke,worldType,'get_SpecialMonsterHudManager',{})
  if not ok or not m then return end

  local sq,meters=range_sq(ctx)
  local k=key_of(g,m)
  local rec=records[k]
  if not rec then
    local o=select(2,pcall(g.get,m,'m_MainScreenOuterDistanceSqr'))
    local h=select(2,pcall(g.get,m,'m_MainScreenHudDistanceSqr'))
    if type(o)~='number' or o>1e10 then o=1225 end
    if type(h)~='number' or h>1e10 then h=100 end
    rec={obj=m,outer=o,hud=h}
    records[k]=rec
  end
  local cur_o=select(2,pcall(g.get,m,'m_MainScreenOuterDistanceSqr'))
  local cur_h=select(2,pcall(g.get,m,'m_MainScreenHudDistanceSqr'))
  if cur_o~=sq then pcall(g.set,m,'m_MainScreenOuterDistanceSqr',sq) end
  if type(cur_h)=='number' and cur_h>1e10 then pcall(g.set,m,'m_MainScreenHudDistanceSqr',rec.hud) end

  local mapId,probePos,sceneId,areaId,subAreaId=get_map_info(g)
  ensure_overlay(ctx,g)
  local shiny_live,live_set=scan_targets(ctx,g,m,mapId,probePos,sceneId,areaId,subAreaId)
  update_overlay(ctx,g,mapId,probePos,live_set,meters)

  if tracked_dirty then
    tracked_dirty=false
    write_tracker_file(ctx)
    save_daily_cache(ctx,g)
  end

  local msg=string.format('视距 %dm｜闪光 %d 只｜当前可见 %d',meters,count_shiny(),shiny_live)
  if not applied or msg~=last_status_msg then
    applied=true
    last_status_msg=msg
    ctx.report('active',msg)
  end
end

function mod.on_stop(ctx)
  local g=ctx.game
  if overlay_installed and overlay_env then
    pcall(bridge.execute,g,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); if o then o.dispose() end','@AZML/kibo.overlay.stop')
  end
  overlay_installed=false;overlay_env=nil;last_overlay_text=nil
  for _,r in pairs(records) do
    pcall(g.set,r.obj,'m_MainScreenOuterDistanceSqr',r.outer)
    pcall(g.set,r.obj,'m_MainScreenHudDistanceSqr',r.hud)
  end
  for _,r in pairs(aoi_records) do
    pcall(g.set,r.obj,'m_InvisibleHeight',r.inv_h)
    pcall(g.set,r.obj,'m_AlwaysShowCheckRange',r.always_r)
  end
  records={};aoi_records={};applied=false;last_status_msg=nil
  return true
end

return mod
