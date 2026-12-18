-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local M = {}
M.defaults = {enabled=false, autostart=false, url="https://www.google.com/",
    interval=30, timeout=8, failures=3, slow_ms=3000, scan_interval=600,
    max_candidates=0, sample_count=3}

function M.normalize_url(raw)
    if type(raw) ~= "string" or raw:find("%c") then
        return nil, "请输入有效的 HTTPS 网址（最多 512 字符）"
    end
    local url = raw:match("^ *(.-) *$")
    if url == "" or url:find("%s") then
        return nil, "请输入有效的 HTTPS 网址（最多 512 字符）"
    end
    if url:match("^[Hh][Tt][Tt][Pp][Ss]://") then
        url = "https://" .. url:sub(9)
    elseif not url:find("://", 1, true) then
        url = "https://" .. url
    end
    local host, tail = url:match("^https://([%w%.%-]+)(.*)$")
    if not host or not host:find("%.") or host:match("^%.") or host:match("%.$") or
        host:match("^%-") or host:match("%-$") or host:find("..", 1, true) or
        (tail ~= "" and tail:sub(1,1) ~= "/") or tail:find("#", 1, true) then
        return nil, "网址须为有效域名（HTTPS，可省略 https://），不支持端口、账号或片段"
    end
    if host:match("^%d+%.%d+%.%d+%.%d+$") then return nil, "检测目标请使用网站域名" end
    host = host:lower()
    if tail == "" then tail = "/" end
    url = "https://" .. host .. tail
    if #url > 512 then
        return nil, "请输入有效的 HTTPS 网址（最多 512 字符）"
    end
    return url
end

function M.validate(c)
    if type(c) ~= "table" then return nil, "配置格式错误" end
    local out = {}
    for _, k in ipairs({"enabled", "autostart"}) do
        if type(c[k]) ~= "boolean" then return nil, "启停设置格式错误" end
        out[k] = c[k]
    end
    local url, why = M.normalize_url(c.url)
    if not url then return nil, why end
    out.url = url
    local bounds = {interval={15,3600}, timeout={3,30}, failures={2,10},
        slow_ms={500,30000}, scan_interval={120,3600},max_candidates={0,256},sample_count={1,5}}
    for k, b in pairs(bounds) do
        local n = c[k]
        if type(n) ~= "number" or n ~= math.floor(n) or n < b[1] or n > b[2] then
            return nil, k .. " 超出允许范围"
        end
        out[k] = n
    end
    if out.interval < out.timeout + 2 then return nil, "检测间隔至少比超时多 2 秒" end
    return out
end

function M.key(url, bssid) return url .. "|" .. (bssid or "unknown") end

function M.evaluate(samples, config)
    local failed, slow = 0, 0
    for i = #samples, 1, -1 do
        if samples[i].ok then break end
        failed = failed + 1
    end
    for i = math.max(1, #samples-4), #samples do
        if samples[i].ok and samples[i].total_ms > config.slow_ms then slow=slow+1 end
    end
    if failed >= config.failures then return "outage", failed end
    if failed > 0 then return "checking", failed end
    if slow >= 3 then return "slow", failed end
    return "healthy", failed
end

function M.record(stats, sample, now)
    if not sample.bssid or sample.bssid == "" then return end
    local key = M.key(sample.url, sample.bssid)
    local s = stats[key]
    -- Expired history must not dilute the current measurements.
    if not s or now-(s.last_at or 0) > 7*86400 then
        s={url=sample.url, bssid=sample.bssid, recent={}}
        stats[key]=s
    end
    s.recent = s.recent or {}
    s.recent[#s.recent+1]={ok=sample.ok, ms=sample.total_ms, at=now}
    while #s.recent > 30 do table.remove(s.recent,1) end
    s.last_at=now
    for k,v in pairs(stats) do
        if now-(v.last_at or 0)>7*86400 then stats[k]=nil end
    end
    local entries={}
    for k,v in pairs(stats) do entries[#entries+1]={key=k,at=v.last_at or 0} end
    table.sort(entries,function(a,b) return a.at>b.at end)
    for i=101,#entries do stats[entries[i].key]=nil end
end

function M.summary(s, now)
    local n, good, times=0,0,{}
    for _,v in ipairs(s and s.recent or {}) do
        if now-(v.at or 0)<=7*86400 then
            n=n+1
            if v.ok then good=good+1; times[#times+1]=v.ms end
        end
    end
    table.sort(times)
    return {count=n, success=good, rate=n>0 and good/n or 0,
        median_ms=#times>0 and times[math.ceil(#times/2)] or 0,
        last_at=s and s.last_at or 0}
end

function M.rank(candidates, stats, url, current, now)
    local rows={}
    for _,ap in ipairs(candidates or {}) do
        local h=M.summary(stats[M.key(url,ap.bssid)],now)
        rows[#rows+1]={bssid=ap.bssid,ssid=ap.ssid,signal=ap.signal,band=ap.band,
            channel=ap.channel,current=ap.bssid==current,history=h,
            tested=h.count>=5}
    end
    table.sort(rows,function(a,b)
        -- Only recent, sufficiently sampled, successful candidates outrank
        -- untested ones. Recently failed APs go below untested candidates.
        local function tier(r)
            if r.tested and r.history.rate>=0.8 then return 2 end
            if r.tested then return 0 end
            return 1
        end
        local at,bt=tier(a),tier(b)
        if at~=bt then return at>bt end
        if at==2 and a.history.rate~=b.history.rate then return a.history.rate>b.history.rate end
        if at==2 and a.history.median_ms~=b.history.median_ms then return a.history.median_ms<b.history.median_ms end
        if a.signal~=b.signal then return a.signal>b.signal end
        return a.bssid<b.bssid
    end)
    return rows
end

function M.eligible(r)
    return r.count and r.count>0 and r.success>0 and not r.needs_auth and not r.unverified
end

-- Transitive ranking: rate first, then speed bands anchored to the fastest
-- candidate at that rate. Normal connection frequency matters within a band;
-- trial/recovery frequency must never make a candidate more attractive.
function M.ordered(results)
    local rows,fastest={},{}
    for _,r in ipairs(results or {}) do
        rows[#rows+1]=r
        if M.eligible(r) then
            local rate=r.success/r.count
            fastest[rate]=math.min(fastest[rate] or math.huge,r.median_ms)
        end
    end
    local function band(r)
        if not M.eligible(r) then return math.huge end
        local base=fastest[r.success/r.count]
        return math.floor((r.median_ms-base)/math.max(200,base*0.2)+0.0000001)
    end
    table.sort(rows,function(a,b)
        local ae,be=M.eligible(a) and true or false,M.eligible(b) and true or false
        if ae~=be then return ae end
        local ar,br=(a.success or 0)/(math.max(1,a.count or 0)),(b.success or 0)/(math.max(1,b.count or 0))
        if ar~=br then return ar>br end
        local ab,bb=band(a),band(b)
        if ab~=bb then return ab<bb end
        local ac,bc=a.daily_connections or 0,b.daily_connections or 0
        if ac~=bc then return ac>bc end
        if a.median_ms~=b.median_ms then return a.median_ms<b.median_ms end
        return a.bssid<b.bssid
    end)
    return rows
end
function M.best(results)
    local rows=M.ordered(results)
    return rows[1] and M.eligible(rows[1]) and rows[1].bssid or nil
end

function M.plan(candidates,original)
    local unique={}
    for _,ap in ipairs(candidates or {}) do
        if type(ap.bssid)=="string" and ap.bssid:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
            local id=ap.bssid:lower()
            if not unique[id] or (ap.signal or -1000)>(unique[id].signal or -1000) then
                local copy={};for k,v in pairs(ap) do copy[k]=v end;copy.bssid=id;unique[id]=copy
            end
        end
    end
    local rows={};for _,ap in pairs(unique) do rows[#rows+1]=ap end
    table.sort(rows,function(a,b)
        if (a.signal or -1000)~=(b.signal or -1000) then return (a.signal or -1000)>(b.signal or -1000) end
        return a.bssid<b.bssid
    end)
    local id=original:lower()
    local plan={unique[id] or {bssid=id}}
    for _,ap in ipairs(rows) do if ap.bssid~=id then plan[#plan+1]=ap end end
    return plan,#rows
end

return M
