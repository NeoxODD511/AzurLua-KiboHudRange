return [==[
local prior=rawget(_G,'__AZURLUA_KIBO_OVERLAY')
if prior and prior.dispose then pcall(prior.dispose) end

local U=CS.UnityEngine
local UI=U.UI
local TMPro=CS.TMPro
local IO=CS.System.IO
local DT=CS.System.DateTime

local state={
  root=nil, panel=nil, prt=nil, headerLabel=nil,
  rows={}, markers3d={}, mapMarkers={},
  items={}, curMapId=0, meters=5000,
  visible=true, disposed=false,
  font=nil, circleTex=nil, circleSprite=nil, starSprite=nil, starSearched=false,
  fMapData=nil, fNoMask=nil, fSceneId=nil,
  dirtyCaught={}, lastMapTick=0, lastPanelTick=0,
  lastHdrText=nil, lastPanelH=nil, lastEmptyVis=nil
}

local MAP_NAMES={
  [100]='图1·新芽森林',
  [101]='图2·黯冬湖',
}

local function alive(o)
  if o==nil then return false end
  if L_CommonUtil and L_CommonUtil.isValid then return L_CommonUtil.isValid(o) end
  local ok,v=pcall(function() return not o:Equals(nil) end)
  return ok and v
end

local function todayKey()
  local ok,s=pcall(function() return DT.Now:AddHours(-4):ToString('yyyy-MM-dd') end)
  return (ok and type(s)=='string' and s~='') and s or 'unknown'
end

local function cachePath()
  return U.Application.persistentDataPath..'/kibo_hudrange_daily.txt'
end

function state.loadDaily()
  local day=todayKey()
  local path=cachePath()
  local ok_ex,ex=pcall(IO.File.Exists,path)
  if not ok_ex or ex~=true then return day..'\n' end
  local ok_rd,content=pcall(IO.File.ReadAllText,path)
  if not ok_rd or type(content)~='string' then return day..'\n' end
  local firstLine=content:match('^([^\r\n]+)')
  if firstLine~='DAY='..day then
    pcall(IO.File.Delete,path)
    return day..'\n'
  end
  return day..'\n'..content
end

function state.saveDaily(payload)
  local day=todayKey()
  local path=cachePath()
  local text='DAY='..day..'\n'..tostring(payload or '')
  local ok=pcall(IO.File.WriteAllText,path,text)
  return ok==true
end

function state.popCaughtChanges()
  local out={}
  for tid,val in pairs(state.dirtyCaught) do
    out[#out+1]=tid..'='..(val and '1' or '0')
    state.dirtyCaught[tid]=nil
  end
  return table.concat(out,';')
end

local function findChineseFont()
  if alive(state.font) then return state.font end
  local texts=U.Resources.FindObjectsOfTypeAll(typeof(TMPro.TMP_Text))
  if not texts then return nil end
  for i=0,texts.Length-1 do
    local t=texts[i]
    if alive(t) and t.font~=nil and t.isActiveAndEnabled then
      local s=t.text
      if type(s)=='string' and s:find('[\228-\233]') then
        state.font=t.font
        return state.font
      end
    end
  end
  for i=0,texts.Length-1 do
    local t=texts[i]
    if alive(t) and t.font~=nil then
      state.font=t.font
      return state.font
    end
  end
  return nil
end

-- 查找游戏原生闪光星标 Sprite（一次性扫描缓存，零额外资源依赖）
local function getSpecialStarSprite()
  if alive(state.starSprite) then return state.starSprite end
  if state.starSearched then return nil end
  state.starSearched=true
  local ok,sps=pcall(U.Resources.FindObjectsOfTypeAll,typeof(U.Sprite))
  if ok and sps then
    for i=0,sps.Length-1 do
      local sp=sps[i]
      if alive(sp) and (sp.name=='tex_common_tag_special_star' or sp.name=='tex_hud_playeralert_star') then
        state.starSprite=sp
        return sp
      end
    end
  end
  return nil
end

-- 程序化生成一个高对比明亮荧光范围圈贴图（亮金外描边+高亮洋红主环+亮粉光晕，绿/蓝/黄地形均一眼夺目）
local function getCircleSprite()
  if alive(state.circleSprite) then return state.circleSprite end
  local sz=48
  local ok,tex=pcall(function() return U.Texture2D(sz,sz,U.TextureFormat.RGBA32,false) end)
  if not ok or not tex then return nil end
  local half=sz*0.5
  local outerR=half-1.0
  local midR=half-3.2
  local innerR=half-6.2
  local cRim=U.Color(1.0,0.96,0.22,1.0)
  local cBorder=U.Color(1.0,0.16,0.68,1.0)
  local cFill=U.Color(1.0,0.45,0.88,0.42)
  local cCenter=U.Color(1.0,0.98,0.45,1.0)
  local cClear=U.Color(0,0,0,0)
  for y=0,sz-1 do
    for x=0,sz-1 do
      local dx=(x+0.5)-half
      local dy=(y+0.5)-half
      local d=math.sqrt(dx*dx+dy*dy)
      if d<=3.2 then
        tex:SetPixel(x,y,cCenter)
      elseif d<=innerR then
        tex:SetPixel(x,y,cFill)
      elseif d<=midR then
        tex:SetPixel(x,y,cBorder)
      elseif d<=outerR then
        tex:SetPixel(x,y,cRim)
      else
        tex:SetPixel(x,y,cClear)
      end
    end
  end
  tex:Apply()
  local sp=U.Sprite.Create(tex,U.Rect(0,0,sz,sz),U.Vector2(0.5,0.5))
  state.circleTex=tex
  state.circleSprite=sp
  return sp
end

local function createRow(parent,font,idx)
  local rowGo=U.GameObject('Row_'..idx)
  rowGo.transform:SetParent(parent.transform,false)
  local rrt=rowGo:AddComponent(typeof(U.RectTransform))
  rrt.anchorMin=U.Vector2(0,1)
  rrt.anchorMax=U.Vector2(1,1)
  rrt.pivot=U.Vector2(0,1)
  rrt.anchoredPosition=U.Vector2(0,-(36+(idx-1)*28))
  rrt.sizeDelta=U.Vector2(0,26)

  -- 左侧勾选方框（点击由 handleClick 直接基于屏幕坐标判定，零射线阻挡、不受 EventSystem 拦截）
  local btnGo=U.GameObject('CheckBtn')
  btnGo.transform:SetParent(rowGo.transform,false)
  local brt=btnGo:AddComponent(typeof(U.RectTransform))
  brt.anchorMin=U.Vector2(0,0.5)
  brt.anchorMax=U.Vector2(0,0.5)
  brt.pivot=U.Vector2(0,0.5)
  brt.anchoredPosition=U.Vector2(14,0)
  brt.sizeDelta=U.Vector2(24,22)

  local bImg=btnGo:AddComponent(typeof(UI.Image))
  bImg.color=U.Color(0.18,0.25,0.38,0.90)
  bImg.raycastTarget=false

  local bTxtGo=U.GameObject('CheckTxt')
  bTxtGo.transform:SetParent(btnGo.transform,false)
  local btrt=bTxtGo:AddComponent(typeof(U.RectTransform))
  btrt.anchorMin=U.Vector2(0,0); btrt.anchorMax=U.Vector2(1,1)
  btrt.offsetMin=U.Vector2(0,0); btrt.offsetMax=U.Vector2(0,0)
  local bTxt=bTxtGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
  bTxt.font=font; bTxt.fontSize=16; bTxt.raycastTarget=false
  bTxt.richText=false; bTxt.enableWordWrapping=false
  bTxt.alignment=TMPro.TextAlignmentOptions.Center
  bTxt.color=U.Color(0.85,0.90,0.96,1.0)
  bTxt.text=''

  -- 右侧文字标签（完全穿透鼠标）
  local lblGo=U.GameObject('InfoTxt')
  lblGo.transform:SetParent(rowGo.transform,false)
  local lrt=lblGo:AddComponent(typeof(U.RectTransform))
  lrt.anchorMin=U.Vector2(0,0); lrt.anchorMax=U.Vector2(1,1)
  lrt.offsetMin=U.Vector2(48,0); lrt.offsetMax=U.Vector2(-10,0)
  local lbl=lblGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
  lbl.font=font; lbl.fontSize=18; lbl.raycastTarget=false
  lbl.richText=true; lbl.enableWordWrapping=false
  lbl.alignment=TMPro.TextAlignmentOptions.MidlineLeft

  local row={go=rowGo,brt=brt,bImg=bImg,bTxt=bTxt,lbl=lbl,tid=nil,lastTxt=nil,lastCaught=nil,active=true}
  return row
end

function state.toggleCaughtByTid(tid)
  if not tid then return false end
  for _,it in ipairs(state.items) do
    if it.tid==tid then
      it.caught=not it.caught
      state.dirtyCaught[it.tid]=it.caught
      state.refreshPanel()
      return true
    end
  end
  return false
end

local function getMouseScreenPos()
  local ok1,p1=pcall(function()
    local p=U.Input.mousePosition
    return U.Vector2(p.x,p.y)
  end)
  if ok1 and p1 then return p1 end
  local ok2,p2=pcall(function()
    local m=CS.UnityEngine.InputSystem.Mouse.current
    if m then return m.position:ReadValue() end
    return nil
  end)
  if ok2 and p2 then return p2 end
  return nil
end

-- 直接基于屏幕坐标命中勾选框，彻底绕开 EventSystem / InputSystem 拦截
function state.handleClick()
  if state.disposed or not state.visible or not alive(state.panel) then return false end
  local ok_vis,cvis=pcall(function() return U.Cursor.visible end)
  if ok_vis and cvis==false then return false end
  local mp=getMouseScreenPos()
  if not mp then return false end
  for _,row in ipairs(state.rows) do
    if row and row.active and row.tid and alive(row.brt) then
      local ok_hit,hit=pcall(U.RectTransformUtility.RectangleContainsScreenPoint,row.brt,mp,nil)
      if ok_hit and hit==true then
        return state.toggleCaughtByTid(row.tid)
      end
    end
  end
  return false
end

local function ensureUI()
  if state.disposed then return false end
  if alive(state.root) and alive(state.panel) then return true end
  local font=findChineseFont()
  if not font then return false end

  local root=U.GameObject('AzurLua_KiboOverlay')
  U.Object.DontDestroyOnLoad(root)

  local canvas=root:AddComponent(typeof(U.Canvas))
  canvas.renderMode=U.RenderMode.ScreenSpaceOverlay
  canvas.sortingOrder=29999

  local scaler=root:AddComponent(typeof(UI.CanvasScaler))
  scaler.uiScaleMode=UI.CanvasScaler.ScaleMode.ScaleWithScreenSize
  scaler.referenceResolution=U.Vector2(1920,1080)
  scaler.matchWidthOrHeight=0.5

  -- 不挂载 GraphicRaycaster，整张悬浮窗 100% 穿透不挡游戏操作

  -- 3D 屏幕投影标记容器（在面板下方，不挡点击）
  local m3dRoot=U.GameObject('Markers3D')
  m3dRoot.transform:SetParent(root.transform,false)
  local m3rt=m3dRoot:AddComponent(typeof(U.RectTransform))
  m3rt.anchorMin=U.Vector2(0,0); m3rt.anchorMax=U.Vector2(1,1)
  m3rt.offsetMin=U.Vector2(0,0); m3rt.offsetMax=U.Vector2(0,0)

  -- 左上角小地图右侧面板
  local panel=U.GameObject('Panel')
  panel.transform:SetParent(root.transform,false)
  local prt=panel:AddComponent(typeof(U.RectTransform))
  prt.anchorMin=U.Vector2(0,1); prt.anchorMax=U.Vector2(0,1)
  prt.pivot=U.Vector2(0,1)
  prt.anchoredPosition=U.Vector2(305,-14)
  prt.sizeDelta=U.Vector2(575,68)

  local bg=panel:AddComponent(typeof(UI.Image))
  bg.color=U.Color(0.05,0.07,0.13,0.74)
  bg.raycastTarget=false

  local hdrGo=U.GameObject('Header')
  hdrGo.transform:SetParent(panel.transform,false)
  local hrt=hdrGo:AddComponent(typeof(U.RectTransform))
  hrt.anchorMin=U.Vector2(0,1); hrt.anchorMax=U.Vector2(1,1)
  hrt.pivot=U.Vector2(0,1)
  hrt.anchoredPosition=U.Vector2(14,-8)
  hrt.sizeDelta=U.Vector2(-24,26)
  local hdr=hdrGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
  hdr.font=font; hdr.fontSize=19; hdr.raycastTarget=false
  hdr.richText=true; hdr.enableWordWrapping=false

  local emptyGo=U.GameObject('EmptyHint')
  emptyGo.transform:SetParent(panel.transform,false)
  local ert=emptyGo:AddComponent(typeof(U.RectTransform))
  ert.anchorMin=U.Vector2(0,1); ert.anchorMax=U.Vector2(1,1)
  ert.pivot=U.Vector2(0,1)
  ert.anchoredPosition=U.Vector2(14,-38)
  ert.sizeDelta=U.Vector2(-24,24)
  local emptyLbl=emptyGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
  emptyLbl.font=font; emptyLbl.fontSize=17; emptyLbl.raycastTarget=false
  emptyLbl.richText=true; emptyLbl.enableWordWrapping=false
  emptyLbl.text='<color=#94A3B8>当前地图暂未记录到闪光（踩点自动记忆）</color>'

  state.root=root; state.m3dRoot=m3dRoot; state.panel=panel
  state.prt=prt; state.headerLabel=hdr; state.emptyGo=emptyGo
  state.rows={}
  root:SetActive(state.visible)
  return true
end

local function calcDir8(fx,fz,tx,tz)
  local dx,dz=tx-fx,tz-fz
  if math.abs(dx)<1 and math.abs(dz)<1 then return '脚下' end
  local deg=math.deg(math.atan(dx,dz))
  if deg<0 then deg=deg+360 end
  local dirs={'正北','东北','正东','东南','正南','西南','正西','西北'}
  return dirs[(math.floor((deg+22.5)/45)%8)+1]
end

local function getPlayerPos()
  local ok,p=pcall(function()
    local aoi=CS.Lens.Gameplay.Modules.Azur.AzurWorld.AOI
    if aoi then return aoi.m_ProbePos end
    return nil
  end)
  if ok and p then return p.x,p.y,p.z end
  local cam=U.Camera.main
  if alive(cam) then
    local cp=cam.transform.position
    return cp.x,cp.y,cp.z
  end
  return nil,nil,nil
end

function state.refreshPanel()
  if not ensureUI() then return end
  local mname=MAP_NAMES[state.curMapId] or ('Map'..tostring(state.curMapId))
  local hdrTxt=string.format(
    '<color=#7DD3FC><b>★ 闪光追踪 [%s]</b></color>  <color=#94A3B8>Alt点[ ]打钩 | F9显隐</color>',
    mname
  )
  if state.lastHdrText~=hdrTxt then
    state.lastHdrText=hdrTxt
    state.headerLabel.text=hdrTxt
  end
  local px,py,pz=getPlayerPos()
  local shown=0
  for _,it in ipairs(state.items) do
    if it.mapId==state.curMapId then
      shown=shown+1
      if shown<=10 then
        local row=state.rows[shown]
        if not row or not alive(row.go) then
          row=createRow(state.panel,state.font,shown)
          state.rows[shown]=row
        end
        row.tid=it.tid
        if not row.active then row.active=true; row.go:SetActive(true) end
        local newTxt
        if it.caught then
          if row.lastCaught~=true then
            row.lastCaught=true
            row.bTxt.color=U.Color(0.35,1.0,0.60,1.0)
            row.bTxt.text='√'
            row.bImg.color=U.Color(0.10,0.38,0.22,0.95)
          end
          newTxt=string.format('<color=#64748B><s>%s</s>  (%.0f, %.0f) [已抓]</color>',it.name,it.x,it.z)
        else
          if row.lastCaught~=false then
            row.lastCaught=false
            row.bTxt.color=U.Color(0.75,0.82,0.92,0.85)
            row.bTxt.text=''
            row.bImg.color=U.Color(0.22,0.32,0.48,0.92)
          end
          local dstr='未知'
          if px and it.hasPos then
            local dx,dy,dz=it.x-px,it.y-py,it.z-pz
            local d=math.sqrt(dx*dx+dy*dy+dz*dz)
            local dir=calcDir8(px,pz,it.x,it.z)
            dstr=string.format('%s %dm',dir,math.floor(d/5+0.5)*5)
          end
          local dot=it.live and '<color=#4ADE80>●</color>' or '<color=#FB923C>○</color>'
          local tag=it.live and '<color=#4ADE80>[可见]</color>' or '<color=#FB923C>[记忆]</color>'
          newTxt=string.format('%s <b>%s</b>  <color=#FDE047>%s</color>  <color=#CBD5E1>(%.0f,%.0f)</color> %s',dot,it.name,dstr,it.x,it.z,tag)
        end
        if row.lastTxt~=newTxt then
          row.lastTxt=newTxt
          row.lbl.text=newTxt
        end
      end
    end
  end
  for i=shown+1,#state.rows do
    local r=state.rows[i]
    if r and r.active and alive(r.go) then r.active=false; r.go:SetActive(false) end
  end
  local empVis=(shown==0)
  if state.lastEmptyVis~=empVis then
    state.lastEmptyVis=empVis
    state.emptyGo:SetActive(empVis)
  end
  local rowsCount=math.max(1,math.min(shown,10))
  local h=42+rowsCount*28
  if state.lastPanelH~=h then
    state.lastPanelH=h
    state.prt.sizeDelta=U.Vector2(575,h)
  end
end

-- 创建单个大世界 3D 屏幕投影标
local function ensure3DMarker(idx)
  local m=state.markers3d[idx]
  if m and alive(m.go) then return m end
  local go=U.GameObject('Kibo3D_'..idx)
  go.transform:SetParent(state.m3dRoot.transform,false)
  local rt=go:AddComponent(typeof(U.RectTransform))
  rt.anchorMin=U.Vector2(0,0); rt.anchorMax=U.Vector2(0,0)
  rt.pivot=U.Vector2(0.5,0.5)
  rt.sizeDelta=U.Vector2(180,30)

  local bg=go:AddComponent(typeof(UI.Image))
  bg.color=U.Color(0.08,0.06,0.16,0.72)
  bg.raycastTarget=false

  local tGo=U.GameObject('Txt')
  tGo.transform:SetParent(go.transform,false)
  local trt=tGo:AddComponent(typeof(U.RectTransform))
  trt.anchorMin=U.Vector2(0,0); trt.anchorMax=U.Vector2(1,1)
  trt.offsetMin=U.Vector2(4,2); trt.offsetMax=U.Vector2(-4,-2)
  local lbl=tGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
  lbl.font=state.font; lbl.fontSize=16; lbl.raycastTarget=false
  lbl.richText=true; lbl.enableWordWrapping=false
  lbl.alignment=TMPro.TextAlignmentOptions.Center

  m={go=go,rt=rt,lbl=lbl}
  state.markers3d[idx]=m
  return m
end

local function isBigMapOpen()
  local mgr=rawget(_G,'C_UIMgr')
  if not mgr or not mgr.GetPage then return false,nil end
  local ok,page=pcall(mgr.GetPage,'pageBigMap')
  if not ok or not page then return false,nil end
  local ok_a,act=pcall(function() return page.gameObject and page.gameObject.activeInHierarchy end)
  return (ok_a and act==true), page
end

-- 更新大世界 3D 屏幕常驻投影标（切图回来原版标消失后依然常驻指路）
local function update3DMarkers(bigMapOpen)
  if not state.visible or bigMapOpen or not alive(state.m3dRoot) then
    for _,m in ipairs(state.markers3d) do
      if alive(m.go) then m.go:SetActive(false) end
    end
    return
  end
  local cam=U.Camera.main
  if not alive(cam) then return end
  local sw,sh=U.Screen.width,U.Screen.height
  if sw<=0 or sh<=0 then return end
  local px,py,pz=getPlayerPos()
  local used=0
  for _,it in ipairs(state.items) do
    -- 只对当前地图、未打钩已抓、且处于[记忆]状态(原版蓝紫标已消失)的闪光显示自定义3D标，避免与原版标重叠
    if it.mapId==state.curMapId and (not it.caught) and (not it.live) and it.hasPos then
      used=used+1
      if used<=12 then
        local m=ensure3DMarker(used)
        local wp=U.Vector3(it.x,it.y+2.0,it.z)
        local sp=cam:WorldToScreenPoint(wp)
        local sx,sy,sz=sp.x,sp.y,sp.z
        local behind=sz<0
        if behind then
          sx=sw-sx; sy=sh-sy
        end
        local padX,padY=95,48
        local clamped=false
        if behind or sx<padX or sx>sw-padX or sy<padY or sy>sh-padY then
          clamped=true
          local cx,cy=sw*0.5,sh*0.5
          local dx,dy=sx-cx,sy-cy
          if math.abs(dx)<0.001 and math.abs(dy)<0.001 then dy=-1 end
          local scaleX=(sw*0.5-padX)/math.max(math.abs(dx),0.001)
          local scaleY=(sh*0.5-padY)/math.max(math.abs(dy),0.001)
          local k=math.min(scaleX,scaleY)
          sx=cx+dx*k; sy=cy+dy*k
        end
        -- 换算到 1920x1080 Canvas 空间
        local ux=(sx/sw)*1920
        local uy=(sy/sh)*1080
        m.rt.anchoredPosition=U.Vector2(ux,uy)
        local d=px and math.sqrt((it.x-px)^2+(it.y-py)^2+(it.z-pz)^2) or 0
        local arrow=clamped and '> ' or '★ '
        m.lbl.text=string.format('<color=#FDE047><b>%s%s %.0fm</b></color>',arrow,it.name,d)
        m.go:SetActive(true)
      end
    end
  end
  for i=used+1,#state.markers3d do
    if alive(state.markers3d[i].go) then state.markers3d[i].go:SetActive(false) end
  end
end

-- 更新按 M 大地图上的原生缩放跟随范围圈
local function clearBigMapMarkers()
  for _,m in ipairs(state.mapMarkers) do
    if alive(m.go) then pcall(U.Object.Destroy,m.go) end
  end
  state.mapMarkers={}
end

local function readBigMapContext(page)
  local ok,parent,mapData,mapSceneId=pcall(function()
    local BF=CS.System.Reflection.BindingFlags
    local flags=BF.Public|BF.NonPublic|BF.Instance
    if not state.fMapData or not state.fNoMask then
      local pt=page:GetType()
      state.fMapData=pt:GetField('mapData',flags)
      state.fNoMask=pt:GetField('m_noMaskNode',flags)
    end
    local md=state.fMapData and state.fMapData:GetValue(page) or nil
    local nm=state.fNoMask and state.fNoMask:GetValue(page) or nil
    if not md or not nm then return nil,nil,0 end
    if not state.fSceneId then
      state.fSceneId=md:GetType():GetField('sceneId',flags)
    end
    local sid=state.fSceneId and state.fSceneId:GetValue(md) or 0
    return nm,md,tonumber(sid) or 0
  end)
  if not ok then return nil,nil,0 end
  return parent,mapData,mapSceneId
end

local function updateBigMapMarkers(bigMapOpen,page)
  if not bigMapOpen or not page or not state.visible then
    if #state.mapMarkers>0 then
      for _,m in ipairs(state.mapMarkers) do
        if alive(m.go) and m.go.activeSelf then m.go:SetActive(false) end
      end
    end
    return
  end
  local parent,mapData,mapSceneId=readBigMapContext(page)
  if not parent or not mapData or mapSceneId<=0 then return end
  local sp=getCircleSprite()
  if not sp then return end
  local starSp=getSpecialStarSprite()
  local font=findChineseFont()

  -- 与原版大地图图标完全同步：用 imgMap(parent.parent) 的 localScale 反算缩放，任何缩放倍率下都恒定清晰
  local ok_sc,imgSc=pcall(function()
    local p=parent.parent
    return p and p.localScale.x or parent.localScale.x
  end)
  local invScale=1.0
  if ok_sc and type(imgSc)=='number' and imgSc>0.02 then
    invScale=math.min(math.max(1.0/imgSc,0.5),5.5)
  end

  local used=0
  for _,it in ipairs(state.items) do
    if it.mapId==mapSceneId and (not it.caught) and it.hasPos then
      used=used+1
      local ok_lp,lp=pcall(function() return mapData:WorldToLocal(U.Vector3(it.x,it.y,it.z)) end)
      if ok_lp and lp then
        local mk=state.mapMarkers[used]
        if not mk or not alive(mk.go) or mk.parent~=parent then
          if mk and alive(mk.go) then pcall(U.Object.Destroy,mk.go) end
          local go=U.GameObject('AzurLua_BigMapKibo_'..used)
          go.transform:SetParent(parent,false)
          local rt=go:AddComponent(typeof(U.RectTransform))
          rt.anchorMin=U.Vector2(0.5,0.5); rt.anchorMax=U.Vector2(0.5,0.5)
          rt.pivot=U.Vector2(0.5,0.5)
          rt.sizeDelta=U.Vector2(84,84)

          local img=go:AddComponent(typeof(UI.Image))
          img.sprite=sp
          img.raycastTarget=false

          if starSp then
            local sGo=U.GameObject('StarIcon')
            sGo.transform:SetParent(go.transform,false)
            local srt=sGo:AddComponent(typeof(U.RectTransform))
            srt.anchorMin=U.Vector2(0.5,0.5); srt.anchorMax=U.Vector2(0.5,0.5)
            srt.pivot=U.Vector2(0.5,0.5)
            srt.sizeDelta=U.Vector2(38,38)
            local simg=sGo:AddComponent(typeof(UI.Image))
            simg.sprite=starSp
            simg.color=U.Color(1.0,0.98,0.60,1.0)
            simg.raycastTarget=false
          end

          local tBgGo=U.GameObject('LabelBg')
          tBgGo.transform:SetParent(go.transform,false)
          local tbrt=tBgGo:AddComponent(typeof(U.RectTransform))
          tbrt.anchorMin=U.Vector2(0.5,1); tbrt.anchorMax=U.Vector2(0.5,1)
          tbrt.pivot=U.Vector2(0.5,0)
          tbrt.anchoredPosition=U.Vector2(0,5)
          tbrt.sizeDelta=U.Vector2(150,28)
          local tbg=tBgGo:AddComponent(typeof(UI.Image))
          tbg.color=U.Color(0.06,0.03,0.14,0.82)
          tbg.raycastTarget=false

          local tGo=U.GameObject('Label')
          tGo.transform:SetParent(tBgGo.transform,false)
          local trt=tGo:AddComponent(typeof(U.RectTransform))
          trt.anchorMin=U.Vector2(0,0); trt.anchorMax=U.Vector2(1,1)
          trt.offsetMin=U.Vector2(4,0); trt.offsetMax=U.Vector2(-4,0)
          local lbl=tGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
          if font then lbl.font=font end
          lbl.fontSize=21; lbl.raycastTarget=false
          lbl.richText=true; lbl.enableWordWrapping=false
          lbl.alignment=TMPro.TextAlignmentOptions.Center

          mk={go=go,rt=rt,lbl=lbl,parent=parent,lastTxt=nil}
          state.mapMarkers[used]=mk
        end
        mk.rt.anchoredPosition=U.Vector2(lp.x,lp.y)
        mk.rt.localScale=U.Vector3(invScale,invScale,1)
        mk.go.transform:SetAsLastSibling()
        local ltxt=string.format('<color=#FFF04D><b>★ %s</b></color>',it.name)
        if mk.lastTxt~=ltxt then mk.lastTxt=ltxt; mk.lbl.text=ltxt end
        if not mk.go.activeSelf then mk.go:SetActive(true) end
      end
    end
  end
  for i=used+1,#state.mapMarkers do
    if alive(state.mapMarkers[i].go) and state.mapMarkers[i].go.activeSelf then
      state.mapMarkers[i].go:SetActive(false)
    end
  end
end

-- 供 main.lua 同步当前闪光列表（payload 格式：tid|mapId|live|caught|x|y|z|name）
function state.syncItems(curMapId,meters,payload)
  state.curMapId=tonumber(curMapId) or 0
  state.meters=tonumber(meters) or 5000
  local list={}
  if type(payload)=='string' and payload~='' then
    for line in payload:gmatch('[^\r\n]+') do
      local f={}
      local idx=1
      for part in (line..'|'):gmatch('([^|]*)|') do f[idx]=part; idx=idx+1 end
      local tid=f[1]
      local mid=tonumber(f[2]) or 0
      local live=(f[3]=='1')
      local caught=(f[4]=='1')
      local x,y,z=tonumber(f[5]),tonumber(f[6]),tonumber(f[7])
      local name=(f[8] and f[8]~='') and f[8] or '闪光奇波'
      -- 若本地刚点过勾选还没被 main.lua 拉走，优先保留本地勾选状态
      if state.dirtyCaught[tid]~=nil then caught=state.dirtyCaught[tid] end
      list[#list+1]={
        tid=tid, mapId=mid, live=live, caught=caught,
        hasPos=(x~=nil and y~=nil and z~=nil),
        x=x or 0, y=y or 0, z=z or 0, name=name
      }
    end
  end
  state.items=list
  state.refreshPanel()
  return true
end

function state.setVisible(v)
  state.visible=v==true
  if alive(state.root) then state.root:SetActive(state.visible) end
  return state.visible
end

function state.toggle()
  return state.setVisible(not state.visible)
end

-- 由 main.lua 在需要时按需调用，返回 bigOpen 供 main.lua 自动关闭轮询，平时 0 开销
function state.tick()
  if state.disposed or not state.visible then return false end
  if not ensureUI() then return false end
  local now=U.Time.realtimeSinceStartupAsDouble
  local bigOpen,page=isBigMapOpen()
  update3DMarkers(bigOpen)
  if bigOpen then
    if now-state.lastMapTick>=0.25 then
      state.lastMapTick=now
      updateBigMapMarkers(true,page)
    end
  else
    if #state.mapMarkers>0 then
      for _,m in ipairs(state.mapMarkers) do
        if alive(m.go) and m.go.activeSelf then m.go:SetActive(false) end
      end
    end
  end
  return bigOpen
end

function state.dispose()
  state.disposed=true
  clearBigMapMarkers()
  if alive(state.root) then pcall(U.Object.Destroy,state.root) end
  if alive(state.circleSprite) then pcall(U.Object.Destroy,state.circleSprite) end
  if alive(state.circleTex) then pcall(U.Object.Destroy,state.circleTex) end
  state.root=nil; state.panel=nil; state.prt=nil; state.rows={}; state.markers3d={}
  if rawget(_G,'__AZURLUA_KIBO_OVERLAY')==state then rawset(_G,'__AZURLUA_KIBO_OVERLAY',nil) end
end

rawset(_G,'__AZURLUA_KIBO_OVERLAY',state)
return true
]==]
