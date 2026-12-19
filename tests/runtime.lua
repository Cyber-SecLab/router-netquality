-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
-- Exercise command boundaries without accessing the router or internet.
local core=require "netquality.core"
local parsed={}
package.loaded['luci.jsonc']={
    stringify=function(t) return next(t)==nil and '[]' or '{"cached":true}' end,
    parse=function(s) return parsed[s] end
}
package.loaded['nixio.fs']={mkdir=function(_,mode) assert(mode=='700') end,
    chmod=function(_,mode) assert(mode=='700') end}
package.loaded['uci']={}
local rt=require "netquality.runtime"
local n=0
local function check(v,msg) n=n+1; assert(v,msg) end
local captured
rt.prepare()
parsed.reply={ok=true}
rt.command=function(cmd) captured=cmd; return 'reply' end
check(rt.ubus('repeater','status').ok,'parse ubus output')
check(captured:find("'{}'",1,true)~=nil,'empty arguments serialized as object, not array')
local conn={bssid='aa:bb:cc:dd:ee:ff',ip='10.0.0.2',interface='apcli0'}
rt.command=function(cmd) captured=cmd; return '200 0.010 0.020 0.030 0.040 0.050 exit=0' end
local result=rt.probe(core.defaults,conn)
check(result.ok and result.total_ms==50 and result.dns_ms==10,'parse timing units')
check(captured:find("curl -q --noproxy '*'",1,true)~=nil,'ignore curlrc and proxies')
check(captured:find("--interface 'apcli0'",1,true)~=nil,'bind upstream')
rt.command=function() return '000 0.000 0.000 0.000 0.000 8.000 exit=28' end
result=rt.probe(core.defaults,conn)
check(not result.ok and result.code==28 and result.error=='请求超时','timeout classified')
rt.command=function() return '403 0.010 0.020 0.030 0.040 0.050 exit=0' end
result=rt.probe(core.defaults,conn)
check(not result.ok and result.http==403,'HTTP refusal not success')
rt.command=function() return 'malformed response' end
check(rt.probe(core.defaults,conn).code==-2,'malformed output is failure')
rt.command=function() error('network must not be accessed without upstream') end
check(rt.probe(core.defaults,{bssid='',ip='',interface=''}).code==-1,'unassociated state avoids request')
check(rt.probe(core.defaults,{bssid='old',ip='old',interface='old',state='disconnected'}).code==-1,'disconnected state avoids stale route request')
local q=rt.quote("https://example.com/a'$(id)")
check(q=="'https://example.com/a'\\''$(id)'",'shell metacharacters remain quoted data')
rt.ubus=function() return {survey={{ssid='wanted',bssid='one',signal=-60},{ssid='other',bssid='two',signal=-20},{ssid='',bssid='hidden',signal=-30}}} end
local candidates=rt.scan('wanted',false)
check(#candidates==1 and candidates[1].bssid=='one','never suggest unrelated or hidden SSIDs')
local fs=package.loaded['nixio.fs']
fs.readfile=function(path)
 if path=='/proc/uptime' then return '123.45 999.00\n' end
 if path=='/proc/sys/kernel/random/boot_id' then return '01234567-89ab-cdef-0123-456789abcdef\n' end
end
check(rt.monotime()==123.45,'task clock reads kernel uptime rather than civil time')
check(rt.boot_id()=='01234567-89ab-cdef-0123-456789abcdef','boot identity separates monotonic clock epochs')
fs.readfile=function()return nil end
package.loaded['nixio']={sysinfo=function()return {uptime=456}end}
check(rt.monotime()==456,'sysinfo uptime provides a non-wall-clock fallback')
package.loaded['nixio']={sysinfo=function()return {}end}
check(not pcall(rt.monotime),'unavailable monotonic clock never falls back to system date')
print('PASS: '..n..' runtime checks')
