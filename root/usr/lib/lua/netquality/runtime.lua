-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local M={}
local json=require "luci.jsonc"
local fs=require "nixio.fs"
local uci=require "uci"
local core=require "netquality.core"
M.dir="/tmp/netquality"
M.saved="/etc/netquality/history.json"

-- Civil time may jump when NTP becomes available after Wi-Fi reconnects.
-- Never use it for active-task durations or watchdog decisions.
function M.monotime()
    local raw=fs.readfile("/proc/uptime")
    local elapsed=raw and tonumber(raw:match("^(%d+%.?%d*)%s"))
    if not elapsed then
        local ok,info=pcall(function() return require("nixio").sysinfo() end)
        elapsed=ok and type(info)=="table" and tonumber(info.uptime) or nil
    end
    assert(elapsed and elapsed>=0,"无法读取开机运行时长，未使用系统日期代替安全计时")
    return elapsed
end
function M.boot_id()
    local raw=fs.readfile("/proc/sys/kernel/random/boot_id")
    return assert(raw and raw:match("^%s*([%x%-]+)%s*$"),"无法读取启动标识")
end

function M.quote(s) return "'"..tostring(s):gsub("'","'\\''").."'" end
function M.command(cmd)
    local p=io.popen(cmd.." 2>/dev/null")
    if not p then return "" end
    local s=p:read("*a") or ""; p:close(); return s
end
function M.read(path)
    local s=fs.readfile(path)
    if not s then return nil end
    local ok,v=pcall(json.parse,s)
    return ok and type(v)=="table" and v or nil
end
function M.write(path,value)
    local f=io.open(path..".new","w")
    if not f then return false end
    local ok=f:write(json.stringify(value)); f:close()
    if not ok then return false end
    fs.chmod(path..".new","600")
    return fs.rename(path..".new",path)
end
function M.prepare()
    fs.mkdir(M.dir,"700")
    fs.chmod(M.dir,"700")
end
function M.config()
    local c=uci.cursor(); local out={}
    for k,v in pairs(core.defaults) do
        local s=c:get("netquality","main",k)
        if type(v)=="boolean" then out[k]=s==nil and v or s=="1"
        elseif type(v)=="number" then out[k]=tonumber(s) or v
        else out[k]=s or v end
    end
    c:unload("netquality")
    return core.validate(out)
end
function M.ubus(object,method,args,limit)
    local payload=json.stringify(args or {}):gsub("^%[%]$","{}")
    local raw=M.command("/usr/bin/timeout "..tostring(limit or 5).." /bin/ubus call "..
        M.quote(object).." "..M.quote(method).." "..M.quote(payload))
    local ok,res=pcall(json.parse,raw)
    return ok and type(res)=="table" and res or {}
end
function M.connection()
    local r=M.ubus("repeater","status")
    local n=M.ubus("network.interface.wwan","status")
    -- Deliberately return only public connection metrics, never credentials.
    local ssid=r.ssid
    if not ssid or ssid=="" then ssid=r.config and r.config.ssid or "" end
    return {bssid=r.bssid or "",ssid=ssid,signal=tonumber(r.signal),
        band=r.band or "",channel=r.channel or 0,state=r.state_s or "unknown",
        ip=r.ipv4 and r.ipv4.ip or "", gateway=r.ipv4 and r.ipv4.gateway or "",
        interface=n.l3_device or n.device or "",
        portal=r.portal==true,client_mac=r.macaddr or ""}
end
function M.scan(ssid,fresh)
    local result=M.ubus("repeater","scan",{cached=not fresh},20)
    local out={}
    for _,ap in ipairs(result.survey or {}) do
        if ap.ssid==ssid and type(ap.bssid)=="string" and tonumber(ap.signal) then
            out[#out+1]={bssid=ap.bssid,ssid=ssid,signal=tonumber(ap.signal),
                channel=ap.channel or 0,band=ap.band or ""}
        end
    end
    return out
end
function M.probe(config,conn,url)
    local target=url or config.url
    local result={url=target,bssid=conn.bssid,at=os.time(),ok=false,total_ms=0,
        dns_ms=0,connect_ms=0,tls_ms=0,ttfb_ms=0,http=0,code=0}
    if conn.bssid=="" or conn.ip=="" or conn.interface=="" or
        (conn.state and conn.state~="connected") then
        result.code=-1; result.error="上游 Wi-Fi 未连接或尚未取得 IP"; return result
    end
    -- -q must be the first option: ignore curlrc. Never use a proxy, disable
    -- retries, verify TLS, bind to the upstream interface and cap response size.
    local output=M.command("/usr/bin/curl -q --noproxy '*' -4 --interface "..
        M.quote(conn.interface).." --proto '=https' --proto-redir '=https' "..
        "--location --max-redirs 3 --retry 0 --max-filesize 2097152 --silent "..
        "--output /dev/null --connect-timeout "..config.timeout..
        " --max-time "..config.timeout.." --write-out "..
        M.quote("%{http_code} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_starttransfer} %{time_total}")..
        " --url "..M.quote(target).."; printf ' exit=%s' \"$?\"")
    local http,dns,connect,tls,ttfb,total,code=output:match("(%d+)%s+([%d%.]+)%s+([%d%.]+)%s+([%d%.]+)%s+([%d%.]+)%s+([%d%.]+)%s+exit=(%d+)")
    if not code then result.code=-2; result.error="检测工具未返回有效结果"; return result end
    result.http=tonumber(http); result.code=tonumber(code)
    for k,v in pairs({dns_ms=dns,connect_ms=connect,tls_ms=tls,ttfb_ms=ttfb,total_ms=total}) do
        result[k]=math.floor(tonumber(v)*1000+0.5)
    end
    result.ok=result.code==0 and result.http>=200 and result.http<300
    if not result.ok then
        local labels={[6]="DNS 解析失败",[7]="连接目标失败",[28]="请求超时",
            [35]="TLS 握手失败",[60]="TLS 证书验证失败（也可能是路由器时间错误）",
            [47]="重定向次数过多",[63]="页面超过 2 MiB 检测上限"}
        result.error=labels[result.code] or (result.code==0 and ("目标返回 HTTP "..result.http) or ("请求失败，代码 "..result.code))
    end
    return result
end
function M.history()
    local h=M.read(M.dir.."/history.json") or M.read(M.saved) or {}
    return {stats=type(h.stats)=="table" and h.stats or {},
        events=type(h.events)=="table" and h.events or {}}
end
function M.event(history,kind,text)
    history.events[#history.events+1]={at=os.time(),kind=kind,text=text}
    while #history.events>100 do table.remove(history.events,1) end
    M.command("/usr/bin/logger -t netquality "..M.quote(text))
end
function M.save(history)
    fs.mkdir("/etc/netquality","700")
    return M.write(M.saved,history)
end
function M.running()
    local s=M.ubus("service","list",{name="netquality"})
    for _,v in pairs(s.netquality and s.netquality.instances or {}) do
        if v.running then return true end
    end
    return false
end
return M
