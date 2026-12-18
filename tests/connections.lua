-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local files,dirs={},{}
local boot='boot-one'
local writes=0
local failwrite=false
local function clone(v)if type(v)~='table' then return v end;local out={};for k,x in pairs(v)do out[k]=clone(x)end;return out end
local rt={dir='/tmp/netquality',prepare=function()end,
 read=function(p)return clone(files[p])end,
 write=function(p,d)if failwrite then return false end;files[p]=clone(d);writes=writes+1;return true end}
package.loaded['netquality.runtime']=rt
package.loaded['nixio.fs']={access=function(p)return files[p]~=nil or dirs[p]~=nil end,
 mkdir=function(p)if dirs[p]then return nil end;dirs[p]={mtime=os.time()};return true end,
 rmdir=function(p)dirs[p]=nil;return true end,
 stat=function(p)return dirs[p]end,
 readfile=function(p)return boot end}
package.loaded['nixio']={nanosleep=function()end}
local connections=require 'netquality.connections'
local n=0
local function check(v,msg)n=n+1;assert(v,msg)end
local A='aa:bb:cc:dd:ee:01'
local B='aa:bb:cc:dd:ee:02'
local c={ssid='wifi',bssid=A,state='connected',ip='10.0.0.2'}
local function entry(ssid,id)return connections.load().entries[connections.key(ssid,id)]end
check(connections.observe(c),'first observation saved')
check(entry('wifi',A).daily_connections==1,'first live connection counts once')
local startwrites=writes
for i=1,10 do connections.observe(c)end
check(entry('wifi',A).daily_connections==1 and writes==startwrites,'repeated page refresh creates neither counts nor flash writes')
connections.observe({state='unknown'})
connections.observe(c)
check(entry('wifi',A).daily_connections==1,'unknown/failed local status query does not fabricate a reconnection')
connections.observe({state='disconnected'})
connections.observe(c)
check(entry('wifi',A).daily_connections==2,'observed disconnect and reconnect count a new session')
connections.trial('wifi',B,'test-one',true)
connections.trial('wifi',B,'test-one',true)
check(entry('wifi',B).test_connections==1 and entry('wifi',B).test_attempts==1,'trial job events are idempotent')
connections.trial('wifi',B,'test-two',false)
check(entry('wifi',B).test_attempts==2 and entry('wifi',B).connection_failures==1,'failed association recorded separately')
check(entry('wifi',B).daily_connections==0,'tests cannot increase normal connection preference')
connections.choice('wifi',A,'choice-one')
connections.choice('wifi',A,'choice-one')
check(entry('wifi',A).daily_connections==3 and entry('wifi',A).manual_selections==1,'successful confirmed selection counted once')
connections.observe(c)
check(entry('wifi',A).daily_connections==3,'hotplug/page observation after confirmed choice is not double counted')
connections.sync({ssid='wifi',bssid=B,state='connected',ip='10.0.0.3'})
connections.observe({ssid='wifi',bssid=B,state='connected',ip='10.0.0.3'})
check(entry('wifi',B).daily_connections==0,'automatic restore followed by observation does not inflate normal history')
connections.observe({ssid='other',bssid=A,state='connected',ip='10.0.0.4'})
check(entry('other',A).daily_connections==1 and entry('wifi',A).daily_connections==3,'SSID histories isolated even with same BSSID')
package.loaded['netquality.connections']=nil;connections=require 'netquality.connections'
check(entry('wifi',A).manual_selections==1,'cumulative history survives module/process restart')
boot='boot-two'
connections.observe({ssid='other',bssid=A,state='connected',ip='10.0.0.4'})
check(entry('other',A).daily_connections==2,'new router boot distinguishes same AP from repeated page reads')
local rows={{bssid=A},{bssid=B}}
connections.decorate(rows,'wifi')
check(rows[1].daily_connections==3 and rows[2].daily_connections==0,'public rows receive separated connection totals')
local list=connections.list('wifi')
check(#list==2 and list[1].bssid==A,'history table sorted by normal connection count')
check(list[1].last_choice_id==nil and list[1].last_test_id==nil,'internal event identifiers not exposed')
failwrite=true
check(not connections.choice('wifi',A,'choice-failed'),'write failure reported')
check(entry('wifi',A).manual_selections==1,'failed write does not fabricate a persisted count')
failwrite=false
check(connections.choice('wifi',A,'choice-failed'),'failed event can be retried safely')
check(entry('wifi',A).manual_selections==2,'retried event increments once')
local path=connections.path
files[path]={version=999,entries={}}
check(not connections.choice('wifi',A,'corrupt'),'unknown/corrupt format rejected')
check(files[path].version==999,'existing unknown history not overwritten')
print('PASS: '..n..' connection accounting checks')
