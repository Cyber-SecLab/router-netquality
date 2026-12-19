-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local M={}
local rt=require "netquality.runtime"
local core=require "netquality.core"
local manual=require "netquality.manual"
local fs=require "nixio.fs"
local nixio=require "nixio"
local connections=require "netquality.connections"

local function phase(s,name,message)
    s.phase=name;s.message=message;s.deadline=os.time()+75
    s.deadline_mono=rt.monotime()+75;manual.publish(s)
end
local function finish(s)
    s.finished_at=os.time();s.finished_mono=rt.monotime()
    s.duration_seconds=nil
    if s.started_mono and s.clock_boot_id==rt.boot_id() then
        s.duration_seconds=math.max(0,s.finished_mono-s.started_mono)
    end
end
local function worker_info()
    local v=rt.ubus("service","list",{name="netquality"})
    return v.netquality and v.netquality.instances and v.netquality.instances.worker or {}
end
local function guard_ready(id)
    local path=rt.dir.."/guard-"..id
    for _=1,10 do if fs.access(path) then return true end;nixio.nanosleep(1) end
    return false
end
local function measure(config,profile,bssid,s,connection_attempt)
    local row={bssid=bssid,count=0,success=0,median_ms=0,samples={},note=""}
    local conn,why=manual.wait_connected(profile,bssid,20)
    if connection_attempt then
        local saved,msg=connections.trial(profile.ssid,bssid,s.job_id..":"..bssid,conn~=nil)
        if not saved then s.statistics_error=msg end
    end
    if not conn then row.unverified=true;row.note=why;return row end
    row.signal=conn.signal;row.band=conn.band;row.channel=conn.channel
    if conn.portal then row.needs_auth=true;row.note="需要网页认证，尚不能判断网络质量";return row end
    manual.sleep(2)
    local times={}
    local h=rt.history()
    for i=1,config.sample_count do
        if manual.cancelled() then break end
        phase(s,"measuring","正在实测 "..bssid.."，请求 "..i.."/"..config.sample_count)
        local sample=rt.probe(config,conn)
        local after=rt.connection()
        if after.bssid~=bssid or after.client_mac~=profile.mac then
            row.unverified=true;row.note="测试中连接丢失或身份改变，本候选不作为推荐";break
        end
        row.count=row.count+1
        if sample.ok then row.success=row.success+1;times[#times+1]=sample.total_ms end
        row.samples[#row.samples+1]={ok=sample.ok,http=sample.http,total_ms=sample.total_ms,error=sample.error}
        core.record(h.stats,sample,os.time())
        if after.portal or sample.http==511 then row.needs_auth=true;row.note="需要认证，尚不能判断网络质量";break end
        if i<config.sample_count then manual.sleep(1) end
    end
    table.sort(times)
    row.median_ms=#times>0 and times[math.ceil(#times/2)] or 0
    if row.note=="" then row.note=row.success>0 and "本次连接实测" or "网站请求失败，也可能是认证或访问限制" end
    rt.write(rt.dir.."/history.json",h);rt.save(h)
    return row
end

function M.worker()
    local job=assert(rt.read(manual.request),"no requested job")
    fs.unlink(manual.request)
    local s=manual.state()
    assert(s.job_id==job.job_id,"job mismatch")
    local config=assert(rt.config())
    local recovery=rt.read(manual.recovery)
    local profile=recovery and recovery.profile or assert(manual.capture())
    s.worker_pid=nixio.getpid();manual.publish(s)
    local ok,err=xpcall(function()
        if job.kind~="check" then assert(guard_ready(job.job_id),"本机恢复保护未启动，已取消切换") end
        if job.kind=="check" then
            phase(s,"measuring","仅测试当前连接，不切换 BSSID")
            local row=measure(config,profile,profile.bssid,s)
            connections.decorate({row},profile.ssid)
            s.results={row};s.recommended_bssid=core.best(s.results)
            s.connection=rt.connection();finish(s)
            phase(s,"done","当前连接的一次性检测完成，没有后台定时检测")
            rt.write("/etc/netquality/last-result.json",s)
            manual.release();return
        elseif job.kind=="select" then
            phase(s,"connecting","按你的确认连接 "..job.bssid)
            manual.connect(profile,job.bssid)
            local conn,why=manual.wait_connected(profile,job.bssid,25)
            assert(conn,why)
            if manual.cancelled() then error("已取消最终切换") end
            local saved,msg=connections.choice(profile.ssid,job.bssid,s.job_id)
            if not saved then s.statistics_error=msg end
            connections.decorate(s.results,profile.ssid)
            s.connection=conn;finish(s)
            s.message=conn.portal and "已连接所选 BSSID，需要你完成网页认证" or "已连接你确认的 BSSID"
            -- Removing the recovery checkpoint commits only the user's explicit
            -- choice. A crash before this point makes the guard restore.
            fs.unlink(manual.recovery)
            s.phase="selected";manual.publish(s);rt.write("/etc/netquality/last-result.json",s);manual.release();return
        end
        phase(s,"scanning","正在扫描同一 Wi-Fi 的候选 BSSID")
        local candidates=rt.scan(profile.ssid,true)
        s.candidates=candidates;s.scan_at=os.time()
        local plan,detected=core.plan(candidates,profile.bssid)
        s.detected_total=detected;s.total=#plan;s.scope="all";s.results={}
        local budget=#plan*(config.sample_count*(config.timeout+12)+70)+120
        s.hard_deadline=os.time()+budget;s.hard_deadline_mono=rt.monotime()+budget
        manual.publish(s)
        for i,ap in ipairs(plan) do
            if manual.cancelled() then break end
            -- The independent guard must remain alive before every switch.
            local service=rt.ubus("service","list",{name="netquality"})
            local guard=service.netquality and service.netquality.instances and service.netquality.instances.guard
            assert(guard and guard.running,"恢复保护已退出，停止后续切换")
            s.index=i
            phase(s,"connecting","测试候选 "..i.."/"..#plan.."："..ap.bssid)
            local conn=rt.connection()
            local changed=conn.bssid~=ap.bssid or conn.state~="connected"
            if changed then manual.connect(profile,ap.bssid) end
            local row=measure(config,profile,ap.bssid,s,changed)
            row.signal=row.signal or ap.signal;row.band=row.band or ap.band;row.channel=row.channel or ap.channel
            s.results[#s.results+1]=row
            connections.decorate(s.results,profile.ssid)
            s.recommended_bssid=core.best(s.results);manual.publish(s)
        end
        s.cancelled=manual.cancelled() and true or false
        phase(s,"awaiting_restore","测试结束，等待本机保护进程恢复原连接")
    end,function(e) return tostring(e) end)
    if not ok then
        s.error=err;s.cancelled=manual.cancelled() and true or false
        if recovery then phase(s,"awaiting_restore","测试停止，正在交给本机保护进程恢复原连接")
        else phase(s,"failed","检测未完成："..err);manual.release() end
    end
    -- If the protection process itself disappears, the worker must restore
    -- directly instead of waiting forever for a process that is no longer alive.
    if recovery and fs.access(manual.recovery) then
        local info=rt.ubus("service","list",{name="netquality"})
        local guard=info.netquality and info.netquality.instances and info.netquality.instances.guard
        if not guard or not guard.running then
            s.error=s.error or "恢复保护进程已退出，测试进程正在自行恢复"
            M.restore(recovery,s)
        end
    end
end

function M.restore(checkpoint,s)
    phase(s,"restoring","本机保护进程正在恢复原 BSSID "..checkpoint.profile.bssid)
    local conn,why
    for attempt=1,3 do
        s.restore_attempt=attempt;manual.publish(s)
        manual.connect(checkpoint.profile,checkpoint.profile.bssid)
        conn,why=manual.wait_connected(checkpoint.profile,checkpoint.profile.bssid,25,true)
        if conn then break end
        nixio.nanosleep(2)
    end
    s.connection=conn or rt.connection();finish(s)
    connections.sync(s.connection)
    connections.decorate(s.results,checkpoint.profile.ssid)
    if conn then
        fs.unlink(manual.recovery)
        s.restored=true;s.phase=s.cancelled and "cancelled" or (s.error and "failed" or "done")
        s.message=s.cancelled and "已停止测试并恢复原 BSSID" or (s.error and "测试中断，已恢复原 BSSID" or "已恢复原 BSSID；请查看实测排名并确认最终切换")
        if conn.portal then s.message=s.message.."；原连接仍需要网页认证" end
    else
        s.restored=false;s.phase="restore_failed"
        s.message="原 BSSID 恢复未成功："..(why or "未知原因").."。本地管理页面仍可用于重试或手动连接"
    end
    manual.publish(s);rt.write("/etc/netquality/last-result.json",s);manual.release()
end

function M.guard()
    local checkpoint=rt.read(manual.recovery)
    if not checkpoint then return end
    local id=checkpoint.job_id
    rt.write(rt.dir.."/guard-"..id,{ready=true})
    local started=rt.monotime()
    local boot=rt.boot_id()
    while fs.access(manual.recovery) do
        local s=manual.state()
        local worker=worker_info()
        local cancel=manual.cancelled()
        local now=rt.monotime()
        local valid_clock=s.job_id==id and s.clock_boot_id==boot and
            type(s.deadline_mono)=="number" and type(s.hard_deadline_mono)=="number"
        local stage_expired=valid_clock and now>s.deadline_mono
        local total_expired=valid_clock and now>s.hard_deadline_mono
        local invalid_clock=not valid_clock and now-started>=4
        local exited=not worker.running and now-started>=4
        if cancel or stage_expired or total_expired or invalid_clock or exited or s.phase=="awaiting_restore" then
            -- No recovery and test operations can run concurrently: terminate
            -- only our registered worker before touching the repeater again.
            if worker.running and worker.pid then nixio.kill(worker.pid,nixio.const.SIGTERM);nixio.nanosleep(1) end
            if not fs.access(manual.recovery) then break end
            s=manual.state();s.cancelled=cancel and true or s.cancelled
            if stage_expired then s.error="测试阶段超时（按开机运行时长计时），保护进程已接管"
            elseif total_expired then s.error="整轮测试超过总时限，保护进程已接管"
            elseif invalid_clock then s.error=s.error or "启动标识或任务计时信息已失效，保护进程恢复原连接" end
            if s.job_id~=id then
                s.job_id=id;s.results={};s.recommended_bssid=nil
                s.ssid=checkpoint.profile.ssid;s.original_bssid=checkpoint.profile.bssid
            end
            M.restore(checkpoint,s);break
        end
        nixio.nanosleep(1)
    end
    fs.unlink(rt.dir.."/guard-"..id)
end
return M
