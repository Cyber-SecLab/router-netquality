-- SPDX-License-Identifier: MIT
-- Copyright (c) 2026 LaoZ (SecLab)
local core=require "netquality.core"
local total=0
local function check(v,msg) total=total+1;assert(v,msg) end
local function clone(v) if type(v)~='table' then return v end;local t={};for k,x in pairs(v) do t[k]=clone(x) end;return t end
local ORIG='aa:bb:cc:dd:ee:01'
local BAD='aa:bb:cc:dd:ee:02'
local GOOD='aa:bb:cc:dd:ee:03'
local MAC='02:11:22:33:44:55'
local SECRET='PRIVATE-WIFI-KEY-TEST'
local function context(options)
 options=options or {}
 local clock=1700000000
 local wall_shift=0
 local origin=clock
 local sleeps=0
 local jumped=false
 local files,connects={},{}
 local conn={bssid=ORIG,ssid='network',client_mac=MAC,state='connected',ip='10.0.0.2',interface='apcli0',portal=false,signal=-70}
 local worker={running=true,pid=321}
 local config=clone(core.defaults)
 if options.old_limit then config.max_candidates=options.old_limit end
 local profile={ssid='network',bssid=ORIG,mac=MAC,params={ssid='network',bssid=ORIG,key=SECRET,protocol='dhcp'}}
 local root='/tmp/netquality'
 files[root..'/request.json']={job_id='test',kind=options.kind or 'sweep',bssid=options.target or GOOD}
 files[root..'/manual-status.json']={job_id='test',kind=options.kind or 'sweep',phase='queued',ssid='network',results={},original_bssid=ORIG,started_at=clock,deadline=clock+75,started_mono=clock,deadline_mono=clock+75,hard_deadline_mono=clock+900,clock_boot_id='test-boot',updated_mono=clock}
 if options.kind~='check' then files['/etc/netquality/recovery.json']={job_id='test',kind=options.kind or 'sweep',profile=clone(profile)} end
 if not options.no_guard then files[root..'/guard-test']={ready=true} end
 local probes=0
 local fs={access=function(p) return files[p]~=nil end,unlink=function(p) files[p]=nil;return true end,
  rmdir=function(p) files[p]=nil;return true end,mkdir=function(p) if files[p] then return nil end;files[p]=true;return true end}
 local rt={dir=root,prepare=function()end,config=function()return clone(config)end,
  monotime=function()return clock end,boot_id=function()return options.new_boot and "new-boot" or "test-boot" end,
  read=function(p)return clone(files[p])end,write=function(p,v)files[p]=clone(v);return true end,
  connection=function()return clone(conn)end,command=function()return ''end,
  running=function()return worker.running end,history=function()return {stats={},events={}}end,save=function()return true end}
 rt.ubus=function(object,method,args)
  if object=='service' then return {netquality={instances={worker=clone(worker),guard={running=not options.no_guard}}}} end
  if object=='repeater' and method=='status' then
   return {config=clone(profile.params),bssid=conn.bssid,macaddr=MAC}
  end
  if object=='repeater' and method=='connect' then
   connects[#connects+1]=clone(args)
   local fail=args.bssid==BAD or (options.restore_fail and args.bssid==ORIG)
   conn={bssid=args.bssid,ssid='network',client_mac=options.mac_changed and '02:99:88:77:66:55' or MAC,state=fail and 'connecting' or 'connected',ip=fail and '' or '10.0.0.2',interface='apcli0',portal=options.portal and true or false,signal=-60}
   return {}
  end
  return {}
 end
 rt.scan=function()
  if options.crash then error('simulated scan process failure') end
  if options.many then
   local rows={}
   for i=2,14 do rows[#rows+1]={bssid=string.format('aa:bb:cc:dd:ee:%02x',i),ssid='network',signal=-60-i*3} end
   return rows
  end
  return {{bssid=BAD,ssid='network',signal=-40},{bssid=GOOD,ssid='network',signal=-60}}
 end
 rt.probe=function(c,current)
  probes=probes+1
  if options.cancel then files[root..'/cancel']={at=clock} end
  return {url=c.url,bssid=current.bssid,at=clock,ok=current.bssid==GOOD,total_ms=current.bssid==GOOD and 100 or 8000,http=current.bssid==GOOD and 200 or 0,code=current.bssid==GOOD and 0 or 28}
 end
 local killed=false
 local nx={getpid=function()return 123 end,nanosleep=function(n)
   clock=clock+n;sleeps=sleeps+1;assert(sleeps<300,'unbounded guard or connection wait')
   if options.wall_jump and not jumped and clock-origin>=1 then wall_shift=options.wall_jump;jumped=true end
   if options.normal_finish and clock-origin>=options.normal_finish then files[root..'/manual-status.json'].phase='awaiting_restore' end
   if options.ready_after and clock-origin>=options.ready_after then conn.state='connected';conn.ip='10.0.0.2' end
  end,const={SIGTERM=15},
  kill=function(pid)check(pid==321,'guard only kills registered worker');worker.running=false;killed=true end}
 package.loaded['netquality.runtime']=rt;package.loaded['nixio.fs']=fs;package.loaded['nixio']=nx
 package.loaded['netquality.manual']=nil;package.loaded['netquality.jobs']=nil;package.loaded['netquality.connections']=nil
 local manual=require 'netquality.manual'
 local jobs=require 'netquality.jobs'
 return {files=files,rt=rt,manual=manual,jobs=jobs,worker=worker,connects=connects,
  time=function()return clock+wall_shift end,monotime=function()return clock end,advance=function(n)clock=clock+n end,shift=function(n)wall_shift=n end,elapsed=function()return clock-origin end,killed=function()return killed end,
  state=function()return files[root..'/manual-status.json']end,profile=profile}
end
local oldtime=os.time
local function use(c)os.time=c.time end
local c=context();use(c);c.jobs.worker()
local s=c.state()
check(s.phase=='awaiting_restore','sweep hands restoration to independent guard')
check(s.recommended_bssid==GOOD,'successful actual test beats strongest unavailable AP')
check(#s.results==3,'original and two scanned candidates tested')
check(s.results[2].unverified and s.results[2].count==0,'unconnectable AP gets no fabricated latency')
for _,p in ipairs(c.connects) do check(p.macaddr==MAC and p.remember==false,'test preserves client identity and remembered profiles') end
c.jobs.guard();s=c.state()
check(s.phase=='done' and s.restored,'guard restores original after normal sweep')
check(c.connects[#c.connects].bssid==ORIG,'normal sweep never commits recommendation')
check(not c.files['/etc/netquality/recovery.json'],'successful restoration clears private checkpoint')
local function contains(v,needle)if type(v)=='string' then return v:find(needle,1,true)~=nil end;if type(v)=='table' then for _,x in pairs(v) do if contains(x,needle)then return true end end end;return false end
check(not contains(s,SECRET),'public results contain no Wi-Fi password')
c=context();use(c);c.worker.running=false;c.advance(5);c.jobs.guard()
check(c.state().restored and c.connects[1].bssid==ORIG,'worker crash/offline control connection recovers locally')
c=context();use(c);c.state().deadline_mono=c.monotime()-1;c.jobs.guard()
check(c.killed() and c.state().restored,'stalled worker is terminated before restoration')
c=context();use(c);c.files['/tmp/netquality/cancel']={};c.jobs.guard()
check(c.state().phase=='cancelled' and c.state().restored,'cancel restores original')
c=context({restore_fail=true});use(c);c.worker.running=false;c.advance(5);c.jobs.guard()
check(c.state().phase=='restore_failed' and not c.state().restored,'unavailable original AP is reported honestly')
check(#c.connects==3 and c.files['/etc/netquality/recovery.json']~=nil,'failed restoration retries boundedly and keeps recovery checkpoint')
c=context({kind='select'});use(c);c.jobs.worker();c.jobs.guard()
check(c.state().phase=='selected' and c.connects[#c.connects].bssid==GOOD,'only explicit selection commits chosen AP')
check(#c.connects==1,'guard does not undo committed user choice')
c=context({kind='select',target=BAD});use(c);c.jobs.worker();c.jobs.guard()
check(c.state().restored and c.connects[#c.connects].bssid==ORIG,'failed explicit selection rolls back')
c=context({no_guard=true});use(c);c.jobs.worker()
check(#c.connects==1 and c.connects[1].bssid==ORIG and c.state().restored,'missing guard prevents testing and worker restores original itself')
c=context({crash=true});use(c);c.jobs.worker();c.jobs.guard()
check(c.state().restored and c.state().phase=='failed','worker exception hands off to guard')
c=context({kind='check'});use(c);c.jobs.worker()
check(c.state().phase=='done' and #c.connects==0,'one-shot current check never changes BSSID')
c=context({portal=true});use(c);c.jobs.worker()
check(c.state().results[3].needs_auth and not c.state().recommended_bssid,'authentication requirement is excluded from best selection')
c=context({mac_changed=true});use(c);c.jobs.worker()
check(c.state().results[3].unverified and not c.state().recommended_bssid,'identity mismatch is not scored as network quality')
c=context();use(c);c.worker.running=false;c.advance(5);c.files['/tmp/netquality/manual-status.json']=nil;c.files['/tmp/netquality/request.json']=nil;c.jobs.guard()
check(c.state().restored and #c.connects==1,'after reboot only restore is performed, never a new sweep')
c=context({many=true,old_limit=1});use(c);c.jobs.worker()
check(#c.state().results==14 and c.state().total==14,'full sweep tests every visible candidate even with old configured limit')
check(c.state().detected_total==13 and c.state().scope=='all','full-sweep progress reports actual discovered/total count')
check(c.state().hard_deadline_mono>c.monotime()+100,'all-candidate monotonic deadline expands to actual plan size')
c=context({wall_jump=3600,normal_finish=5});use(c);c.jobs.guard()
check(c.state().restored and not c.state().error and c.elapsed()>=5,'NTP forward jump does not trigger a false watchdog timeout')
c=context({wall_jump=-3600});use(c);c.state().deadline_mono=c.monotime()+3;c.jobs.guard()
check(c.state().restored and c.state().error:find('阶段超时') and c.elapsed()<10,'real stage timeout fires despite wall clock moving backward')
c=context();use(c);c.state().hard_deadline_mono=c.monotime()+2;c.jobs.guard()
check(c.state().restored and c.state().error:find('整轮测试'),'overall monotonic deadline is independently enforced')
c=context({new_boot=true});use(c);c.worker.running=false;c.jobs.guard()
check(c.state().restored and c.state().error:find('启动标识'),'previous-boot monotonic deadlines are rejected and original connection restored')
c=context({wall_jump=3600,ready_after=2});use(c);c.manual.connect(c.profile,BAD)
local ready=c.manual.wait_connected(c.profile,BAD,3)
check(ready and c.elapsed()==2,'association wait survives NTP forward jump')
c=context();use(c);c.worker.running=false;c.files['/tmp/netquality/request.lock']=true;c.shift(3600)
check(c.manual.busy(),'queued job remains busy despite wall-clock forward jump')
c.advance(16)
check(not c.manual.busy(),'stale queue expires using monotonic elapsed time')
c=context();use(c);c.worker.running=false;c.state().phase='failed';c.state().error='测试阶段超时，保护进程已接管';c.state().started_mono=nil
local public=c.manual.public_status(core.defaults)
check(public.error==nil and public.task_error:find('超时') and public.legacy_timeout,'failed task status is not misclassified as an RPC error')
check(c.state().error~=nil,'reading public status preserves original failure evidence')
os.time=oldtime
print('PASS: '..total..' manual-job and recovery checks')
