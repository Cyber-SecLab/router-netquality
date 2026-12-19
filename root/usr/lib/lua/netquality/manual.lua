-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local M={}
local rt=require "netquality.runtime"
local fs=require "nixio.fs"
local nixio=require "nixio"
local connections=require "netquality.connections"
local core=require "netquality.core"
M.recovery="/etc/netquality/recovery.json"
M.profile_file="/etc/netquality/last-profile.json"
M.request=rt.dir.."/request.json"
M.status_file=rt.dir.."/manual-status.json"
M.cancel_file=rt.dir.."/cancel"
function M.valid_mac(s)
    return type(s)=="string" and s:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$")~=nil
end
function M.publish(s)
    s.updated_at=os.time();s.updated_mono=rt.monotime();s.version="2.2.1"
    -- Recovery must still run if the temporary filesystem cannot accept a
    -- progress update. The private recovery checkpoint was written first.
    return rt.write(M.status_file,s)
end
function M.state() return rt.read(M.status_file) or rt.read("/etc/netquality/last-result.json") or {phase="idle",message="按需扫描并实测，没有定时检测",results={}} end
function M.cancelled() return fs.access(M.cancel_file) end
function M.sleep(n)
    for _=1,n do
        if M.cancelled() then return false end
        nixio.nanosleep(1)
    end
    return true
end
function M.capture(ssid)
    local raw=rt.ubus("repeater","status")
    local c=raw.config or {}
    local conn=rt.connection()
    if not c.ssid or c.ssid=="" or (ssid and ssid~=c.ssid) then
        local saved=rt.read(M.profile_file)
        if saved and (not ssid or saved.ssid==ssid) then return saved end
        return nil,"无法取得上次网络的认证配置，请先在路由器后台连接一次该 Wi-Fi"
    end
    local params={}
    local fields={manual="boolean",network="string",gateway="string",netmask="string",
        key="string",identity="string",ssid="string",auto_portal="boolean",protocol="string",
        ip="string",ttl="number",hl="number",dns="table",mtu="number",bssid="string",
        disguise="boolean",remember="boolean",hostname="string",wds="boolean"}
    for k,t in pairs(fields) do if type(c[k])==t then params[k]=c[k] end end
    local original=raw.bssid or c.bssid
    if not M.valid_mac(original) then original=c.bssid end
    local mac=raw.macaddr or conn.client_mac
    if not M.valid_mac(original) or not M.valid_mac(mac) then
        return nil,"无法确认原 BSSID 或客户端 MAC，已拒绝启动切换测试"
    end
    params.bssid=original;params.macaddr=mac;params.remember=false
    return {ssid=c.ssid,bssid=original,mac=mac,params=params}
end
function M.connect(profile,bssid)
    assert(M.valid_mac(bssid),"invalid BSSID")
    local params={}
    for k,v in pairs(profile.params) do params[k]=v end
    params.bssid=bssid;params.ssid=profile.ssid;params.manual=true
    params.remember=false;params.auto_portal=false;params.macaddr=profile.mac
    -- Never log or expose params: they contain the saved Wi-Fi password.
    return rt.ubus("repeater","connect",params,10)
end
function M.wait_connected(profile,bssid,seconds,ignore_cancel)
    local last={}
    local deadline=rt.monotime()+seconds
    for _=1,seconds do
        if rt.monotime()>deadline then break end
        if not ignore_cancel and M.cancelled() then return nil,"已请求停止测试" end
        last=rt.connection()
        if last.bssid and last.bssid:lower()==bssid:lower() and last.state=="connected" and
            last.ip~="" and last.interface~="" then
            if not M.valid_mac(last.client_mac) or last.client_mac:lower()~=profile.mac:lower() then
                return nil,"客户端 MAC 与原连接不一致，认证身份无法确认"
            end
            return last
        end
        nixio.nanosleep(1)
    end
    return nil,last.portal and "需要网页认证" or "连接或取得 IP 超时，可能需要认证或 AP 不可用"
end
function M.release()
    fs.unlink(M.request);fs.unlink(M.cancel_file);fs.rmdir(rt.dir.."/request.lock")
end
function M.busy()
    if rt.running() then return true end
    local s=M.state()
    return fs.access(rt.dir.."/request.lock") and s.clock_boot_id==rt.boot_id() and
        s.updated_mono and rt.monotime()-s.updated_mono<15 or false
end
function M.start(kind,config,input)
    rt.prepare()
    if M.busy() then return nil,"已有测试或恢复任务正在执行" end
    local recovery=rt.read(M.recovery)
    if recovery and kind~="recover" and kind~="select" then return nil,"上次连接尚未确认恢复，请先点击恢复原连接或确认连接已测试的候选" end
    if kind=="recover" then
        if not recovery then return nil,"没有待恢复的连接" end
        local s=M.state();s.phase="queued";s.message="已请求本机恢复原连接";s.deadline=os.time()+120
        s.job_id=recovery.job_id;s.clock_boot_id=rt.boot_id()
        s.started_mono=rt.monotime();s.deadline_mono=s.started_mono+120;s.hard_deadline_mono=s.started_mono+180
        M.publish(s);rt.command("/etc/init.d/netquality start")
        return {ok=true,job_id=recovery.job_id}
    end
    if kind~="sweep" and kind~="check" and kind~="select" then return nil,"未知任务" end
    local profile,err
    if recovery and kind=="select" then profile=recovery.profile
    else profile,err=M.capture(input and input.ssid) end
    if not profile then return nil,err end
    connections.observe(rt.connection())
    local old=M.state()
    if kind=="select" then
        local age=os.time()-(old.finished_at or 0)
        if old.clock_boot_id==rt.boot_id() and old.finished_mono then age=rt.monotime()-old.finished_mono end
        if not input or input.job_id~=old.job_id or age>1800 then return nil,"测试结果已过期，请重新扫描实测" end
        local valid=false
        for _,r in ipairs(old.results or {}) do if r.bssid==input.bssid then valid=true end end
        if not valid or not M.valid_mac(input.bssid) or profile.ssid~=old.ssid then return nil,"候选不属于本次测试网络" end
    end
    fs.rmdir(rt.dir.."/request.lock")
    if not fs.mkdir(rt.dir.."/request.lock","700") then return nil,"任务正在启动，请稍后重试" end
    fs.unlink(M.cancel_file)
    local id=tostring(os.time()).."-"..tostring(nixio.getpid())
    local s={job_id=id,kind=kind,scope="all",phase="queued",message="任务已提交到路由器本机",ssid=profile.ssid,
        original_bssid=profile.bssid,started_at=os.time(),deadline=os.time()+75,
        results=kind=="select" and old.results or {},url=config.url,connection=rt.connection()}
    -- Scanning determines the actual size of an all-BSSID plan. Until then,
    -- only allow enough time to scan/start; the worker extends this deadline.
    s.hard_deadline=os.time()+180
    s.clock_boot_id=rt.boot_id();s.started_mono=rt.monotime()
    s.deadline_mono=s.started_mono+75;s.hard_deadline_mono=s.started_mono+180
    if kind=="select" then s.selected_bssid=input.bssid end
    if kind=="select" then
        s.recommended_bssid=old.recommended_bssid or require("netquality.core").best(old.results)
        s.url=old.url or config.url
        s.scope=old.scope;s.total=old.total;s.detected_total=old.detected_total
    end
    if not M.publish(s) then M.release();return nil,"无法保存任务状态，未开始切换" end
    fs.mkdir("/etc/netquality","700")
    if kind~="check" then
        if not rt.write(M.recovery,{job_id=id,profile=profile,created_at=os.time(),kind=kind}) then M.release();return nil,"无法保存恢复配置，未开始切换" end
        rt.write(M.profile_file,profile)
    end
    if not rt.write(M.request,{job_id=id,kind=kind,bssid=input and input.bssid or nil}) then
        fs.unlink(M.recovery);M.release();return nil,"无法提交任务"
    end
    rt.command("/etc/init.d/netquality start")
    return {ok=true,job_id=id}
end
function M.terminal(phase)
    return phase=="done" or phase=="cancelled" or phase=="failed" or phase=="selected" or phase=="restore_failed"
end
function M.public_status(config)
    local recording_error
    local s=M.state();s.config={url=config.url,timeout=config.timeout,sample_count=config.sample_count}
    s.legacy_timeout=s.job_id and not s.started_mono and s.phase=="failed" and
        type(s.error)=="string" and s.error:find("超时",1,true)~=nil or false
    -- "error" is reserved for an RPC failure. A completed failed task is
    -- normal status data and must not prevent the page from rendering.
    s.task_error=s.error;s.error=nil
    s.scope=s.scope or (s.job_id and "legacy_limited" or "all")
    s.version="2.2.1"
    s.busy=M.busy();s.recovery_pending=fs.access(M.recovery) and true or false
    if s.busy and s.started_mono and s.clock_boot_id==rt.boot_id() then
        s.duration_seconds=math.max(0,rt.monotime()-s.started_mono)
    end
    if not s.busy and not M.terminal(s.phase) and s.phase~="idle" then s.phase="failed";s.message="上次任务已停止，可查看结果或重试" end
    if not s.busy then
        s.connection=rt.connection()
        if not s.ssid or s.ssid=="" then s.ssid=s.connection.ssid end
        if not s.recovery_pending then
            local saved,why=connections.observe(s.connection)
            if not saved then recording_error=why end
        end
    end
    local data,err=connections.load()
    s.statistics_error=err or recording_error or s.statistics_error;s.statistics_since=data and data.since
    connections.decorate(s.results,s.ssid,data)
    s.results=core.ordered(s.results)
    s.recommended_bssid=core.best(s.results)
    s.connection_history=connections.list(s.ssid,data)
    s.connection_totals={daily_connections=0,manual_selections=0,test_connections=0}
    for _,e in ipairs(s.connection_history) do
        for k,v in pairs(s.connection_totals) do s.connection_totals[k]=v+(e[k] or 0) end
    end
    return s
end
return M
