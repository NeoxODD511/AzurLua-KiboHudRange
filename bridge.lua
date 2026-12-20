local api={}
function api.environment(game)
    local manager=assert(game.find('Lens.Gameplay.Managers','LuaShitManager'),'Lua manager class unavailable')
    local table=assert(game.invoke(manager,'get_PlayerManager',{}),'Game Lua player table is not initialized')
    return assert(game.get(table,'luaEnv'),'Game Lua environment unavailable')
end
local function raw(game,environment,source,chunk)
    local result=game.invoke(environment,'DoString',{'System.String','System.String','XLua.LuaTable'},source,chunk or '@AZML/kibo.hudrange',nil)
    local rows={n=0}
    if result then
        local iterator=game.invoke(result,'GetEnumerator',{})
        while game.invoke(iterator,'MoveNext',{}) do rows.n=rows.n+1;rows[rows.n]=game.invoke(iterator,'get_Current',{}) end
    end
    return rows
end
function api.execute(game,environment,source,chunk,bindings)
    if not bindings then return raw(game,environment,source,chunk) end
    assert(#bindings<=32,'Too many managed bindings')
    local frame=raw(game,environment,'local a=CS.System.Array.CreateInstance(typeof(CS.System.Object),'..#bindings..'); __AZML_BOUND_ARGS=a;return a','@AZML/bind-args')[1]
    local ok,result=pcall(function()
        for i,value in ipairs(bindings) do game.invoke(frame,'SetValue',{'System.Object','System.Int32'},value,i-1) end
        return raw(game,environment,'local __args=__AZML_BOUND_ARGS;\n'..source,chunk)
    end)
    raw(game,environment,'__AZML_BOUND_ARGS=nil','@AZML/clear-args')
    if not ok then error(result) end
    return result
end
return api
