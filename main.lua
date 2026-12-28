local bridge=require('bridge')
local overlay_src=require('overlay')

local mod={manages_status=true}
local worldType
local cursorType
local applied=false
local records={}
local tracked={}
local tracked_order={}
local tracked_dirty=false
local elapsed=0
local ui_elapsed=0
local cursor_elapsed=0
local last_cursor_vis=false
local last_status_msg=nil
local overlay_env=nil
local overlay_installed=false
local overlay_visible=true
local daily_loaded=false
local current_day=nil
local last_sync_sig=nil
local last_f9=false
local last_lbtn=false
local last_mkey=false
local bigmap_active=false
local bigmap_grace=0
local has_memory_shiny=false
local last_panel_pos=nil
local last_seen_map_id=0
local map_switch_cooldown=0

local VK_F9=0x78
local VK_LBUTTON=0x01
local VK_MENU=0x12
local VK_M=0x4D
local VK_ESCAPE=0x1B

local function is_cursor_visible(g)
  cursorType=cursorType or g.find('UnityEngine','Cursor')
  if not cursorType then return false end
  local ok,v=pcall(g.invoke,cursorType,'get_visible',{})
  return ok and v==true
end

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

local function short_name(dn)
  if type(dn)~='string' or dn=='' then return '闪光奇波' end
  local head=dn:match('^([^%-]+)')
  return (head and head~='') and head or dn
end

local function get_map_info(g)
  local mapId,probePos=0,nil
  local ok_aoi,aoi=pcall(g.invoke,worldType,'get_AOI',{})
  if ok_aoi and aoi then
    local ok_m,mid=pcall(g.get,aoi,'m_MapId')
    if ok_m and type(mid)=='number' then mapId=mid end
    local ok_p,pp=pcall(g.get,aoi,'m_ProbePos')
    if ok_p and pp then probePos=read_vec3(g,pp) end
  end
  return mapId,probePos,mapId,0,0
end

local function lookup_server_info(g,worldMapId)
  local pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete=nil,nil,nil,nil,false,true,false
  local ok_s,svc=pcall(g.invoke,worldType,'get_service',{})
  if not ok_s or not svc then return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete end
  local ok_m,ms=pcall(g.get,svc,'map')
  if not ok_m or not ms then return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete end
  local ok_srv,srv=pcall(g.get,ms,'m_Server')
  if not ok_srv or not srv then return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete end
  local ok_osd,osd=pcall(g.get,srv,'m_ObjectServerDatas')
  if not ok_osd or not osd then return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete end
  local ok_has,has=pcall(g.invoke,osd,'ContainsKey',{'System.Int32'},worldMapId)
  if not ok_has or has~=true then return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete end
  local ok_item,item=pcall(g.invoke,osd,'get_Item',{'System.Int32'},worldMapId)
  if not ok_item or not item then return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete end
  hasSrv=true
  local ok_act,act=pcall(g.get,item,'active')
  if ok_act and type(act)=='boolean' then isActive=act end
  local ok_cmp,cmp=pcall(g.get,item,'complete')
  if ok_cmp and type(cmp)=='boolean' then isComplete=cmp end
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
  return pos,specialType,colorfulId,srvMapId,hasSrv,isActive,isComplete
end

local function exists_in_other_map(wmId,curMapId)
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.worldMapId==wmId and it.mapId~=curMapId then
      return true
    end
  end
  return false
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

local function count_shiny()
  local total,caught=0,0
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny then
      total=total+1
      if it.caught then caught=caught+1 end
    end
  end
  return total,caught
end

local function write_tracker_file(ctx)
  local shiny_by_map,boss_list,map_keys={},{},{}
  local shiny_total,caught_total=0,0
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it then
      if it.isShiny then
        shiny_total=shiny_total+1
        if it.caught then caught_total=caught_total+1 end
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
  lines[#lines+1]='  蓝色星原：当日闪光奇波自动追踪记录 (v0.3.5)'
  lines[#lines+1]=string.format('  闪光奇波: %d 只 (已抓 %d 只) | 已过滤头目: %d 个',shiny_total,caught_total,#boss_list)
  lines[#lines+1]='============================================================'

  for _,mid in ipairs(map_keys) do
    local mname=MAP_NAMES[mid] or ('地图 Map'..tostring(mid))
    local list=shiny_by_map[mid]
    lines[#lines+1]=''
    lines[#lines+1]='['..mname..'] 闪光奇波 共 '..tostring(#list)..' 只:'
    for idx,it in ipairs(list) do
      local ctag=it.caught and '[✓已抓]' or '[ 闪光 ]'
      local nstr=it.name and ('名称='..it.name..' | ') or '名称=未贴脸加载 | '
      local tstr=(it.specialType~=nil) and ('Type='..tostring(it.specialType)..' | ') or ''
      lines[#lines+1]=string.format(
        '  #%d %s %s%sWorldMapId=%s | BriefId=%s | 坐标=%s',
        idx,ctag,nstr,tstr,tostring(it.worldMapId),tostring(it.briefId or '?'),fmt_pos(it.pos)
      )
    end
  end

  if shiny_total==0 then
    lines[#lines+1]=''
    lines[#lines+1]='（当日暂未扫描到闪光奇波）'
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
        px,py,pz,nm,
        it.caught and '1' or '0'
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
            caught=(f[9]=='1'),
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
    last_sync_sig=nil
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
    ctx.log('[OVERLAY] v0.3.0 悬浮面板 + 3D常驻标 + 大地图范围圈已初始化 (F9 显隐)')
    load_daily_cache(ctx,g)
    return true
  else
    ctx.log('[OVERLAY] 初始化失败: '..tostring(err))
    return false
  end
end

local function poll_caught_changes(ctx,g)
  if not overlay_installed or not overlay_env then return end
  local ok,res=pcall(bridge.execute,g,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); return o and o.popCaughtChanges() or ""','@AZML/kibo.caught.poll')
  if not ok or not res or type(res[1])~='string' or res[1]=='' then return end
  for entry in res[1]:gmatch('[^;]+') do
    local tid,val=entry:match('^([^=]+)=([01])$')
    if tid and tracked[tid] then
      local c=(val=='1')
      if tracked[tid].caught~=c then
        tracked[tid].caught=c
        tracked_dirty=true
        last_sync_sig=nil
        ctx.log('[CAUGHT_TOGGLE] '..tid..' -> '..tostring(c))
      end
    end
  end
end

local function sync_overlay_items(ctx,g,mapId,live_set,meters)
  if not ensure_overlay(ctx,g) then return end
  local rows={}
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny then
      local px=it.pos and string.format('%.1f',it.pos.x) or ''
      local py=it.pos and string.format('%.1f',it.pos.y) or ''
      local pz=it.pos and string.format('%.1f',it.pos.z) or ''
      local nm=short_name(it.name):gsub('[|\r\n]','')
      rows[#rows+1]=table.concat({
        tid,
        tostring(it.mapId),
        live_set[tid] and '1' or '0',
        it.caught and '1' or '0',
        px,py,pz,nm
      },'|')
    end
  end
  local payload=table.concat(rows,'\n')
  local sig=tostring(mapId)..'|'..tostring(meters)..'|'..payload
  if sig~=last_sync_sig then
    last_sync_sig=sig
    local code=string.format('local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); return o and o.syncItems(%d,%d,%q) or false',mapId,meters,payload)
    pcall(bridge.execute,g,overlay_env,code,'@AZML/kibo.overlay.sync')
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
        local srvPos,sType,cId,srvMapId,hasSrv,isActive,isComplete=lookup_server_info(g,wmId)
        local realMapId=(srvMapId and srvMapId>0) and srvMapId or mapId
        -- 四重过滤：1) srvMapId 匹配当前 mapId；2) 当前图服务端对象表存在该 wmId；3) 未跨图重复；4) 必须 active=true 且 complete=false（拦死历史失效/已完成奇波组）
        local crossMap=(srvMapId and srvMapId>0 and mapId>0 and srvMapId~=mapId)
        local ghostFromPrev=(not hasSrv) or exists_in_other_map(wmId,realMapId)
        local inactiveOrDone=(isActive==false) or (isComplete==true)
        if (not crossMap) and (not ghostFromPrev) and (not inactiveOrDone) then
          local tid=tostring(realMapId)..':'..tostring(wmId)
          local isShiny,briefId=classify_target(g,wmId)
          -- 严格判定真闪光：SpecialType>0 或 ColorfulId>0 才算真闪光；SpecialType==0 且 ColorfulId==0 的绿色问号(?)与头目全部过滤
          if sType~=nil then
            isShiny=(sType>0) or (cId~=nil and cId>0)
          end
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
              caught=false,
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
  worldType=nil;cursorType=nil;applied=false;records={}
  tracked={};tracked_order={};tracked_dirty=true
  elapsed=0;ui_elapsed=0;cursor_elapsed=0;last_cursor_vis=false;last_status_msg=nil
  overlay_env=nil;overlay_installed=false;overlay_visible=true;daily_loaded=false;current_day=nil;last_sync_sig=nil
  last_f9=false;last_lbtn=false;last_mkey=false;bigmap_active=false;bigmap_grace=0;has_memory_shiny=false;last_panel_pos=nil
  last_seen_map_id=0;map_switch_cooldown=0
  write_tracker_file(ctx)
end

function mod.on_tick(ctx,dt)
  if overlay_installed and overlay_env then
    local down=ctx.key_down and ctx.key_down(VK_F9)==true or false
    if down and not last_f9 then
      overlay_visible=not overlay_visible
      pcall(bridge.execute,ctx.game,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); if o then o.toggle() end','@AZML/kibo.overlay.tog')
    end
    last_f9=down

    -- 按 M 开关大地图时给予 2.0 秒宽限期，避免大地图异步加载尚未就绪时被误判关闭
    local mdown=ctx.key_down and ctx.key_down(VK_M)==true or false
    if mdown and not last_mkey then
      bigmap_active=true
      bigmap_grace=2.0
      ui_elapsed=0.30
    end
    last_mkey=mdown
    if bigmap_active and ctx.key_down and ctx.key_down(VK_ESCAPE)==true then
      bigmap_active=false
      bigmap_grace=0
    end

    -- 仅在光标可见（按住 Alt 或打开大地图等 UI 界面）时响应左键打钩，平时战斗狂点左键 0 DoString 开销
    local ldown=ctx.key_down and ctx.key_down(VK_LBUTTON)==true or false
    if ldown and not last_lbtn then
      local altDown=ctx.key_down and ctx.key_down(VK_MENU)==true or false
      if altDown or bigmap_active or is_cursor_visible(ctx.game) then
        local ok_c,res_c=pcall(bridge.execute,ctx.game,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); return o and o.handleClick() or false','@AZML/kibo.overlay.clk')
        if ok_c and res_c and res_c[1]==true then
          poll_caught_changes(ctx,ctx.game)
          if tracked_dirty then
            tracked_dirty=false
            write_tracker_file(ctx)
            save_daily_cache(ctx,ctx.game)
          end
        end
      end
    end
    last_lbtn=ldown
  end

  if not ctx.world_ready() then
    bigmap_active=false
    bigmap_grace=0
    last_cursor_vis=false
    return
  end
  local dts=math.min(dt,1)
  if bigmap_grace>0 then bigmap_grace=math.max(0,bigmap_grace-dts) end

  -- 每 0.4s 才查一次原生 Cursor.visible，仅在光标刚出现(false->true)时探测一次是否打开了大地图；
  -- 若打开的是背包/活动/编队等非大地图界面，探测 1 次返回 false 后即彻底静默，0 重复 DoString
  cursor_elapsed=cursor_elapsed+dts
  if cursor_elapsed>=0.40 then
    cursor_elapsed=0
    local curVis=is_cursor_visible(ctx.game)
    if curVis and not last_cursor_vis and not bigmap_active then
      bigmap_active=true
      bigmap_grace=0.6
      ui_elapsed=0.25
    elseif (not curVis) and bigmap_active and bigmap_grace<=0 then
      bigmap_active=false
    end
    last_cursor_vis=curVis
  end

  -- 按需驱动：仅在面板可见且(有未抓[记忆]闪光需要3D指路 或 大地图激活)时才调用 tick；平时与非大地图界面 0 DoString
  if overlay_installed and overlay_env and overlay_visible and (has_memory_shiny or bigmap_active) then
    ui_elapsed=ui_elapsed+dts
    local interval=bigmap_active and 0.35 or 0.25
    if ui_elapsed>=interval then
      ui_elapsed=0
      local ok_t,res_t=pcall(bridge.execute,ctx.game,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); return o and o.tick() or false','@AZML/kibo.overlay.tick')
      if ok_t and res_t and res_t[1]==false and bigmap_active and bigmap_grace<=0 then
        bigmap_active=false
      end
    end
  end

  elapsed=elapsed+dts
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

  -- 切图冷却保护：检测到 mapId 切换后的前 3 秒跳过目标扫描，等待旧图 HUD 残留彻底清空
  if mapId>0 and mapId~=last_seen_map_id then
    if last_seen_map_id>0 then
      map_switch_cooldown=3.0
    end
    last_seen_map_id=mapId
  end
  if map_switch_cooldown>0 then
    map_switch_cooldown=math.max(0,map_switch_cooldown-1.0)
  end

  -- 统计当前地图已记录闪光与未打钩数量：若当前地图已有记录且已全部打钩，则停止目标扫描检测，彻底 0 负担
  local map_total,map_uncaught=0,0
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny and it.mapId==mapId then
      map_total=map_total+1
      if not it.caught then map_uncaught=map_uncaught+1 end
    end
  end

  local shiny_live,live_set=0,{}
  if map_switch_cooldown<=0 and (map_total==0 or map_uncaught>0) then
    shiny_live,live_set=scan_targets(ctx,g,m,mapId,probePos,sceneId,areaId,subAreaId)
  end
  sync_overlay_items(ctx,g,mapId,live_set,meters)

  -- 检查当前地图是否还有未抓闪光（全部打钩抓完后跑图 0 DoString、0 扫描）
  local need3d=false
  local hasUncaughtInMap=false
  for _,tid in ipairs(tracked_order) do
    local it=tracked[tid]
    if it and it.isShiny and it.mapId==mapId and (not it.caught) then
      hasUncaughtInMap=true
      if not live_set[tid] then
        need3d=true
      end
    end
  end
  has_memory_shiny=need3d

  -- 仅当面板可见、当前地图还有未抓闪光且玩家移动超过 10 米时才刷新一次面板距离；全抓完或 F9 隐藏后 0 调用
  if overlay_visible and hasUncaughtInMap and probePos and overlay_installed and overlay_env and (not bigmap_active) then
    local moved=(not last_panel_pos) or (calc_dist(last_panel_pos,probePos) or 0)>=10.0
    if moved then
      last_panel_pos={x=probePos.x,y=probePos.y,z=probePos.z}
      pcall(bridge.execute,g,overlay_env,'local o=rawget(_G,"__AZURLUA_KIBO_OVERLAY"); if o then o.refreshPanel() end','@AZML/kibo.overlay.ref')
    end
  end

  if tracked_dirty then
    tracked_dirty=false
    write_tracker_file(ctx)
    save_daily_cache(ctx,g)
  end

  local total,caught=count_shiny()
  local msg=string.format('视距 %dm｜闪光 %d 只（已抓 %d）｜可见 %d',meters,total,caught,shiny_live)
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
  overlay_installed=false;overlay_env=nil;last_sync_sig=nil
  for _,r in pairs(records) do
    pcall(g.set,r.obj,'m_MainScreenOuterDistanceSqr',r.outer)
    pcall(g.set,r.obj,'m_MainScreenHudDistanceSqr',r.hud)
  end
  records={};applied=false;last_status_msg=nil
  return true
end

return mod
