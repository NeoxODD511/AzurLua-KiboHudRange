return [==[
local prior=rawget(_G,'__AZURLUA_KIBO_OVERLAY')
if prior and prior.dispose then pcall(prior.dispose) end

local U=CS.UnityEngine
local UI=U.UI
local TMPro=CS.TMPro
local IO=CS.System.IO
local DT=CS.System.DateTime
local state={root=nil,panel=nil,label=nil,visible=true,disposed=false}

local function alive(o)
  if o==nil then return false end
  if L_CommonUtil and L_CommonUtil.isValid then return L_CommonUtil.isValid(o) end
  local ok,v=pcall(function() return not o:Equals(nil) end)
  return ok and v
end

local function todayKey()
  -- 按凌晨 04:00 换日（贴合日常刷新时间）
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
    -- 已跨天，自动删除昨日存档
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

local function findChineseFont()
  local texts=U.Resources.FindObjectsOfTypeAll(typeof(TMPro.TMP_Text))
  if not texts then return nil end
  for i=0,texts.Length-1 do
    local t=texts[i]
    if alive(t) and t.font~=nil and t.isActiveAndEnabled then
      local s=t.text
      if type(s)=='string' and s:find('[\228-\233]') then
        return t.font
      end
    end
  end
  for i=0,texts.Length-1 do
    local t=texts[i]
    if alive(t) and t.font~=nil then return t.font end
  end
  return nil
end

local function ensureUI()
  if state.disposed then return false end
  if alive(state.root) and alive(state.label) then return true end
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

  local panel=U.GameObject('Panel')
  panel.transform:SetParent(root.transform,false)
  local prt=panel:AddComponent(typeof(U.RectTransform))
  prt.anchorMin=U.Vector2(0,1)
  prt.anchorMax=U.Vector2(0,1)
  prt.pivot=U.Vector2(0,1)
  prt.anchoredPosition=U.Vector2(305,-14)
  prt.sizeDelta=U.Vector2(520,80)

  local bg=panel:AddComponent(typeof(UI.Image))
  bg.color=U.Color(0.05,0.07,0.13,0.72)
  bg.raycastTarget=false

  local txtGo=U.GameObject('Label')
  txtGo.transform:SetParent(panel.transform,false)
  local trt=txtGo:AddComponent(typeof(U.RectTransform))
  trt.anchorMin=U.Vector2(0,0)
  trt.anchorMax=U.Vector2(1,1)
  trt.offsetMin=U.Vector2(14,10)
  trt.offsetMax=U.Vector2(-14,-10)

  local label=txtGo:AddComponent(typeof(TMPro.TextMeshProUGUI))
  label.font=font
  label.fontSize=19
  label.color=U.Color(0.95,0.97,1.0,1.0)
  label.raycastTarget=false
  label.richText=true
  label.enableWordWrapping=false
  label.text='闪光追踪器已就绪'

  state.root=root
  state.panel=panel
  state.prt=prt
  state.label=label
  root:SetActive(state.visible)
  return true
end

function state.update(text,lineCount)
  if state.disposed then return false end
  if not ensureUI() then return false end
  state.label.text=text or ''
  local rows=math.max(1,tonumber(lineCount) or 2)
  local h=22+rows*26
  state.prt.sizeDelta=U.Vector2(560,h)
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

function state.dispose()
  state.disposed=true
  if alive(state.root) then pcall(U.Object.Destroy,state.root) end
  state.root=nil;state.panel=nil;state.prt=nil;state.label=nil
  if rawget(_G,'__AZURLUA_KIBO_OVERLAY')==state then rawset(_G,'__AZURLUA_KIBO_OVERLAY',nil) end
end

rawset(_G,'__AZURLUA_KIBO_OVERLAY',state)
return true
]==]
