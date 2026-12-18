-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
-- Connection events, not HTTP requests. Trial/recovery traffic is deliberately
-- kept separate from the user's normal connection frequency.
local M={}
local rt=require "netquality.runtime"
local fs=require "nixio.fs"
local nixio=require "nixio"
M.path="/etc/netquality/connections.json"
local lock=rt.dir.."/connections.lock"
local function valid(s) return type(s)=="string" and s:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") end
function M.key(ssid,bssid) return tostring(#ssid)..":"..ssid..":"..bssid:lower() end
function M.load()
    local d=rt.read(M.path)
    if not d then
        if fs.access(M.path) then return nil,"连接统计文件无法读取，未覆盖旧数据" end
        return {version=1,since=os.time(),entries={}}
    end
    if d.version~=1 or type(d.entries)~="table" then return nil,"连接统计格式异常，未覆盖旧数据" end
    return d
end
local function update(fn)
    rt.prepare();fs.mkdir("/etc/netquality","700")
    local acquired=false
    for _=1,20 do
        if fs.mkdir(lock,"700") then acquired=true;break end
        local st=fs.stat(lock)
        if st and os.time()-(st.mtime or os.time())>15 then fs.rmdir(lock) end
        nixio.nanosleep(0,100000000)
    end
    if not acquired then return false,"连接统计正忙，请稍后重试" end
    local ok,result,why=pcall(function()
        local d,err=M.load();if not d then return false,err end
        local changed=fn(d)
        if changed and not rt.write(M.path,d) then return false,"连接统计保存失败" end
        return true
    end)
    fs.rmdir(lock)
    if not ok then return false,"连接统计更新失败" end
    return result,why
end
local function entry(d,ssid,bssid)
    local key=M.key(ssid,bssid)
    local e=d.entries[key]
    if not e then
        e={ssid=ssid,bssid=bssid:lower(),daily_connections=0,manual_selections=0,
            test_connections=0,test_attempts=0,connection_failures=0,first_seen_at=os.time()}
        d.entries[key]=e
    end
    return e
end
local function connected(conn)
    return conn and conn.state=="connected" and valid(conn.bssid) and
        type(conn.ssid)=="string" and conn.ssid~="" and conn.ip and conn.ip~=""
end
local function observed(d,conn)
    local boot=fs.readfile and fs.readfile("/proc/sys/kernel/random/boot_id") or ""
    if connected(conn) then return {ssid=conn.ssid,bssid=conn.bssid:lower(),connected=true,boot_id=boot}
    else return {connected=false} end
end
function M.observe(conn)
    -- A timed-out local status query is not evidence of a disconnection.
    -- Otherwise the next successful refresh would fabricate a new session.
    if not conn or not conn.state or conn.state=="unknown" then return true end
    return update(function(d)
        local nextstate=observed(d,conn)
        local prev=d.observed or {}
        if nextstate.connected==prev.connected and nextstate.ssid==prev.ssid and nextstate.bssid==prev.bssid and nextstate.boot_id==prev.boot_id then return false end
        if nextstate.connected then
            local e=entry(d,nextstate.ssid,nextstate.bssid)
            e.daily_connections=e.daily_connections+1;e.last_connected_at=os.time()
        end
        d.observed=nextstate;return true
    end)
end
function M.choice(ssid,bssid,id)
    if not valid(bssid) or type(ssid)~="string" or ssid=="" then return false,"连接身份无效" end
    return update(function(d)
        local e=entry(d,ssid,bssid)
        if e.last_choice_id==id then return false end
        e.last_choice_id=id;e.daily_connections=e.daily_connections+1
        e.manual_selections=e.manual_selections+1;e.last_connected_at=os.time();e.last_selected_at=os.time()
        d.observed=observed(d,{ssid=ssid,bssid=bssid,state="connected",ip="verified"});return true
    end)
end
function M.trial(ssid,bssid,id,success)
    return update(function(d)
        local e=entry(d,ssid,bssid)
        if e.last_test_id==id then return false end
        e.last_test_id=id;e.test_attempts=e.test_attempts+1
        if success then e.test_connections=e.test_connections+1 else e.connection_failures=e.connection_failures+1 end
        e.last_test_at=os.time();return true
    end)
end
function M.sync(conn)
    -- Restoring an original AP is not a new normal/user-selected connection.
    return update(function(d)
        local nextstate=observed(d,conn);local prev=d.observed or {}
        if prev.connected==nextstate.connected and prev.ssid==nextstate.ssid and prev.bssid==nextstate.bssid and prev.boot_id==nextstate.boot_id then return false end
        d.observed=nextstate;return true
    end)
end
function M.public(e)
    e=e or {}
    return {bssid=e.bssid,daily_connections=e.daily_connections or 0,
        manual_selections=e.manual_selections or 0,test_connections=e.test_connections or 0,
        test_attempts=e.test_attempts or 0,connection_failures=e.connection_failures or 0,
        last_connected_at=e.last_connected_at,last_selected_at=e.last_selected_at}
end
function M.decorate(results,ssid,d)
    d=d or M.load() or {entries={}}
    for _,r in ipairs(results or {}) do
        local e=d.entries[M.key(ssid or "",r.bssid)] or {}
        local public=M.public(e)
        for _,k in ipairs({"daily_connections","manual_selections","test_connections","test_attempts","connection_failures"}) do r[k]=public[k] end
    end
    return results
end
function M.list(ssid,d)
    d=d or M.load() or {entries={}}
    local rows={}
    for _,e in pairs(d.entries) do if e.ssid==ssid then rows[#rows+1]=M.public(e) end end
    table.sort(rows,function(a,b) if a.daily_connections~=b.daily_connections then return a.daily_connections>b.daily_connections end;return a.bssid<b.bssid end)
    return rows
end
return M
