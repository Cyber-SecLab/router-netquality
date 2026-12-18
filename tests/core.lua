-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local core=require "netquality.core"
local count=0
local function check(v, text)
    count=count+1
    assert(v,text)
end
local function config()
    local c={}; for k,v in pairs(core.defaults) do c[k]=v end; return c
end
local c=config()
check(core.validate(c)~=nil,"default settings")
c.url="https://www.baidu.com/"; check(core.validate(c)~=nil,"Baidu target")
c.url="baidu.com"; local norm=core.validate(c); check(norm and norm.url=="https://baidu.com/","bare domain normalized to HTTPS")
c.url="  HTTPS://Example.COM/Path?a=1  "; norm=core.validate(c); check(norm and norm.url=="https://example.com/Path?a=1","trim whitespace, lowercase scheme/host, preserve path case")
c.url="https://example.com/path?q=a&b='$(touch%20/tmp/no)'"; check(core.validate(c)~=nil,"HTTPS path is data")
for _,url in ipairs({"","   ","http://example.com/","https://user:pass@example.com/","https://127.0.0.1/","127.0.0.1","https://example.com:443/","example.com:8080","https://example.com/#fragment","https://example.com/\nother","--url https://example.com/","-bad.example.com","bad..example.com"}) do
    c.url=url; check(not core.validate(c),"reject URL: "..url)
end
c=config();c.interval=15;c.timeout=30;check(not core.validate(c),"reject overlapping timeout")
c=config();c.enabled="false";check(not core.validate(c),"reject non boolean")
c=config();c.failures=1;check(not core.validate(c),"reject failure threshold")
c=config();c.interval=30.2;check(not core.validate(c),"reject fractional interval")
local function sample(ok,ms,bssid,url)
    return {ok=ok,total_ms=ms or 500,bssid=bssid or "aa:bb:cc:dd:ee:01",url=url or c.url}
end
c=config()
check(core.evaluate({sample(false)},c)=="checking","single failure isn't outage")
check(core.evaluate({sample(false),sample(false),sample(false)},c)=="outage","consecutive failures")
check(core.evaluate({sample(false),sample(false),sample(true)},c)=="healthy","success clears streak")
check(core.evaluate({sample(true,4000),sample(true,4000),sample(true,4000)},c)=="slow","sustained slowness")
local now=1700000000
local stats={}
core.record(stats,sample(true,500),now)
core.record(stats,sample(false,8000),now+1)
check(core.summary(stats[core.key(c.url,"aa:bb:cc:dd:ee:01")],now+1).rate==0.5,"record failure in denominator")
core.record(stats,sample(true,200,nil,"https://www.baidu.com/"),now+1)
check(core.summary(stats[core.key(c.url,"aa:bb:cc:dd:ee:01")],now+1).count==2,"targets isolated")
check(core.summary(stats[core.key(c.url,"aa:bb:cc:dd:ee:01")],now+8*86400).count==0,"expire historical samples")
for i=1,50 do core.record(stats,sample(true,i),now+i) end
check(core.summary(stats[core.key(c.url,"aa:bb:cc:dd:ee:01")],now+50).count==30,"history bounded")
stats={}
for i=1,5 do
    core.record(stats,sample(true,500,"good"),now+i)
    core.record(stats,sample(false,8000,"bad"),now+i)
end
local aps={{bssid="bad",signal=-40},{bssid="new",signal=-60},{bssid="good",signal=-70}}
local ranked=core.rank(aps,stats,c.url,"good",now+5)
check(ranked[1].bssid=="good","proven quality outranks stronger failed AP")
check(ranked[2].bssid=="new" and ranked[3].bssid=="bad","untested AP outranks failed AP")
check(ranked[1].current,"current AP marked")
ranked=core.rank(aps,stats,"https://www.baidu.com/","good",now+5)
check(not ranked[1].tested,"don't reuse Google history for Baidu")
local fresh=core.rank(aps,stats,c.url,"good",now+8*86400)
check(not fresh[1].tested,"expired history not used for ranking")
for i=1,150 do core.record(stats,sample(true,100,"ap"..i),now+i) end
local total=0;for _ in pairs(stats) do total=total+1 end
check(total<=100,"bounded BSSID/target combinations")
local all={}
for i=1,14 do all[#all+1]={bssid=string.format('aa:bb:cc:dd:ee:%02x',i),signal=-50-i*3} end
all[#all+1]={bssid='AA:BB:CC:DD:EE:01',signal=-30}
all[#all+1]={bssid='invalid',signal=-10}
local plan,detected=core.plan(all,'aa:bb:cc:dd:ee:ff')
check(#plan==15 and detected==14,'all unique visible APs tested, including weak APs and original baseline')
check(plan[1].bssid=='aa:bb:cc:dd:ee:ff','original baseline retained when absent from scan')
plan,detected=core.plan(all,'aa:bb:cc:dd:ee:01')
check(#plan==14 and plan[1].signal==-30,'deduplicate normalized BSSIDs and retain strongest scan reading')
local fast={bssid='fast',count=3,success=3,median_ms=700,daily_connections=0}
local familiar={bssid='familiar',count=3,success=3,median_ms=850,daily_connections=8}
local slow={bssid='slow',count=3,success=3,median_ms=1400,daily_connections=1000}
local unreliable={bssid='unreliable',count=3,success=2,median_ms=100,daily_connections=9999}
check(core.best({fast,familiar})=='familiar','normal connection history matters when performance is close')
check(core.best({fast,slow})=='fast','large speed difference outweighs connection count')
check(core.best({fast,unreliable})=='fast','current reliability outranks large historical count')
local trials={bssid='trials',count=3,success=3,median_ms=850,daily_connections=0,test_connections=99999}
check(core.best({fast,trials})=='fast','automated test connections do not inflate preference')
local portal={bssid='portal',count=3,success=3,median_ms=10,daily_connections=99999,needs_auth=true}
check(core.best({portal,fast})=='fast','authentication requirement is never outweighed by history')
check(core.best({{bssid='bad',count=3,success=0,median_ms=0,daily_connections=100}})==nil,'no recommendation when all tests fail')
local a={bssid='a',count=3,success=3,median_ms=500,daily_connections=0}
local b={bssid='b',count=3,success=3,median_ms=650,daily_connections=100}
local d={bssid='d',count=3,success=3,median_ms=800,daily_connections=200}
local ordered=core.ordered({d,b,a})
check(ordered[1].bssid=='b' and ordered[2].bssid=='a' and ordered[3].bssid=='d','latency grouping produces a stable transitive ordering')
print("PASS: "..count.." core checks")
