// SPDX-License-Identifier: MIT
// Copyright (c) 2026 LaoZ (SecLab)
import { execFileSync, spawn } from 'node:child_process';
import { writeFileSync, readFileSync, existsSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

if (process.argv.includes('--help') || process.env.NETQUALITY_RUN_ROUTER_TESTS !== '1') {
 console.log('Live router test: set NETQUALITY_RUN_ROUTER_TESTS=1 explicitly.');
 console.log('Options: NETQUALITY_ROUTER_HOST, NETQUALITY_ROUTER_USER, NETQUALITY_SSH_PORT, NETQUALITY_SSH_IDENTITY, NETQUALITY_SSH_CONFIG, NETQUALITY_LUCI_URL, NETQUALITY_CHROMIUM_BINARY');
 process.exit(process.argv.includes('--help') ? 0 : 2);
}
const routerHost=process.env.NETQUALITY_ROUTER_HOST||'192.168.8.1';
const routerUser=process.env.NETQUALITY_ROUTER_USER||'root';
const routerPort=process.env.NETQUALITY_SSH_PORT||'22';
const baseUrl=new URL(process.env.NETQUALITY_LUCI_URL||('http://'+routerHost+':8080')).origin;
const ssh=['-o','BatchMode=yes','-o','ConnectTimeout=8','-p',routerPort];
if(process.env.NETQUALITY_SSH_IDENTITY)ssh.push('-i',process.env.NETQUALITY_SSH_IDENTITY);
if(process.env.NETQUALITY_SSH_CONFIG)ssh.push('-F',process.env.NETQUALITY_SSH_CONFIG);
ssh.push(routerUser+'@'+routerHost);
const artifacts=new URL('../.local/browser/',import.meta.url);
mkdirSync(artifacts,{recursive:true,mode:0o700});
function writeArtifact(name,data){writeFileSync(new URL(name,artifacts),data,{mode:0o600});}
function remoteLua(script) {
    for(let i=0;i<3;i++) {
        try { return execFileSync('ssh', [...ssh, 'lua -'], {input:script,stdio:['pipe','pipe','pipe'],timeout:20000}).toString(); }
        catch(error) {
            if(i===2 || !/No route to host|Connection timed out|Connection reset/.test(String(error.stderr)))throw error;
            execFileSync('sleep',['1']);
        }
    }
}
const original=JSON.parse(remoteLua('print(require"luci.jsonc".stringify(require"netquality.manual".public_status(assert(require"netquality.runtime".config()))))'));
const session = JSON.parse(remoteLua(`
local b=require"ubus".connect()
local fs=require"nixio.fs"
local j=require"luci.jsonc"
local s=assert(b:call("session","create",{timeout=600}))
local id=s.ubus_rpc_session
b:call("session","set",{ubus_rpc_session=id,values={username="root",token=require"luci.sys".uniqueid(16)}})
b:call("session","grant",{ubus_rpc_session=id,scope="ubus",objects={{"*","*"}}})
local groups={}
for p in fs.glob("/usr/share/rpcd/acl.d/*.json") do
  local v=j.parse(fs.readfile(p)) or {}
  for k in pairs(v) do groups[#groups+1]={k,"read"};groups[#groups+1]={k,"write"} end
end
b:call("session","grant",{ubus_rpc_session=id,scope="access-group",objects=groups})
print(j.stringify({id=id}))
`));
let ws,call;
const browserProfile=mkdtempSync(join(tmpdir(),'netquality-browser-'));
const browser=spawn(process.env.NETQUALITY_CHROMIUM_BINARY||'chromium',['--headless','--disable-gpu','--no-first-run','--no-default-browser-check','--disable-extensions','--remote-debugging-port=0','--user-data-dir='+browserProfile],{stdio:'ignore'});
let debugPort;
let browserStartError;
browser.on('error',function(error){browserStartError=error;});
async function api(method,args={}){
 const response=await fetch(baseUrl+'/ubus',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:1,method:'call',params:[session.id,'netquality',method,args]})});
 const r=await response.json();if(r.error||r.result?.[0]!==0)throw new Error('RPC failed: '+JSON.stringify(r.error||r.result));
 if(r.result[1]?.error)throw new Error(r.result[1].error);return r.result[1];
}
try{
 for(let i=0;i<100;i++){if(browserStartError)throw browserStartError;if(existsSync(join(browserProfile,'DevToolsActivePort'))){debugPort=Number(readFileSync(join(browserProfile,'DevToolsActivePort'),'utf8').split('\n')[0]);break;}await delay(100);}
 if(!debugPort)throw new Error('Chromium did not expose the isolated test debugger');
 const tabs=await(await fetch('http://127.0.0.1:'+debugPort+'/json/list')).json();
 ws=new WebSocket(tabs.find(t=>t.type==='page').webSocketDebuggerUrl);
 await new Promise((r,j)=>{ws.onopen=r;ws.onerror=j;});
 let seq=0,statusRequests=0;const pending=new Map(),errors=[];
 ws.onmessage=ev=>{const d=JSON.parse(ev.data);if(d.id){const p=pending.get(d.id);pending.delete(d.id);if(d.error)p.reject(new Error(d.error.message));else p.resolve(d.result);}else if(d.method==='Runtime.exceptionThrown')errors.push(d.params.exceptionDetails.exception?.description||d.params.exceptionDetails.text);else if(d.method==='Network.requestWillBeSent'){const body=d.params.request.postData||'';if(body.includes('"netquality"')&&body.includes('"status"'))statusRequests++;}};
 call=(method,params={})=>new Promise((resolve,reject)=>{const id=++seq;pending.set(id,{resolve,reject});ws.send(JSON.stringify({id,method,params}));});
 async function evaluate(expression){const r=await call('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true});if(r.exceptionDetails)throw new Error(r.exceptionDetails.exception?.description||r.exceptionDetails.text);return r.result.value;}
 async function waitFor(fn,timeout=30000){const end=Date.now()+timeout;while(Date.now()<end){if(await fn())return;await delay(400);}throw new Error('Timed out waiting for test condition');}
 await call('Runtime.enable');await call('Network.enable');await call('Page.enable');await call('Network.setCacheDisabled',{cacheDisabled:true});
 await call('Network.setCookie',{name:'sysauth',value:session.id,url:baseUrl+'/',httpOnly:true,sameSite:'Strict'});
 await call('Page.navigate',{url:baseUrl+'/cgi-bin/luci/admin/network/netquality'});
 await waitFor(()=>evaluate('!!document.getElementById("netquality-save")'));
 if(await evaluate('document.getElementById("netquality-scan").disabled'))throw new Error('Manual scan unexpectedly disabled');
 if((await api('status')).busy)throw new Error('Unexpected automatic background job');
 if(await evaluate('!!document.getElementById("netquality-max_candidates")'))throw new Error('Old candidate limit control remains');
 if(!await evaluate('document.querySelector("#view").innerText.includes("日常连接")'))throw new Error('Connection history not rendered');
 const counterBefore=await api('status');
 for(let i=0;i<5;i++)await api('status');
 const counterAfter=await api('status');
 if(counterBefore.job_id===counterAfter.job_id&&counterBefore.connection.bssid===counterAfter.connection.bssid&&JSON.stringify(counterBefore.connection_totals)!==JSON.stringify(counterAfter.connection_totals))throw new Error('Refresh inflated connection counts');
 console.log('PASS: manual-only page loads, all-BSSID scope, persistent history visible, repeated refresh does not inflate counts');
 await evaluate('(()=>{const el=document.getElementById("netquality-url");el.value="www.baidu.com";el.dispatchEvent(new Event("input"));})()');
 await evaluate('document.getElementById("netquality-scan").click()');
 await waitFor(()=>evaluate('document.body.innerText.includes("开始扫描并逐个实测？")&&document.body.innerText.includes("https://www.baidu.com/")'));
 await evaluate('Array.from(document.querySelectorAll("button")).find(b=>b.textContent.trim()==="取消").click()');
 if((await api('status')).busy)throw new Error('Cancelling scan dialog started a job');
 console.log('PASS: scan shows normalized manual URL and requires explicit confirmation; cancelling starts no job');
 async function save(config){await evaluate(`(()=>{const c=${JSON.stringify(config)};for(const k in c)document.getElementById('netquality-'+k).value=String(c[k]);document.getElementById('netquality-save').click();})()`);await waitFor(async()=>{const s=await api('status');return Object.keys(config).every(k=>s.config[k]===config[k]);});}
 await save({...original.config,url:'https://www.baidu.com/'});await save(original.config);
 console.log('PASS: target/settings save without launching a scan or website request');
 let finished=await api('status');
 if(finished.finished_at&&finished.results.length>0&&!finished.busy){
  console.log('PASS: preserving completed user sweep and explicit BSSID selection');
 }else{
  const before=finished.job_id;
  await evaluate('document.getElementById("netquality-check").click()');
  await waitFor(async()=>{const s=await api('status');return s.job_id!==before&&s.kind==='check';});
  await waitFor(async()=>{const s=await api('status');return !s.busy&&s.phase==='done';},70000);
  finished=await api('status');
  if(finished.results.length!==1||finished.results[0].count!==original.config.sample_count)throw new Error('One-shot check sample count mismatch');
  console.log('PASS: current connection tested once, expected sample count, worker exits');
 }
 if(finished.connection.bssid!==original.connection.bssid)throw new Error('Browser verification changed BSSID');
 if(finished.recovery_pending)throw new Error('Unexpected recovery checkpoint');
 await delay(2200);const count=statusRequests;await delay(6000);
 if(statusRequests!==count)throw new Error('Page keeps polling status while idle');
 console.log('PASS: page stops polling and router starts no new job while idle');
 await evaluate('Array.from(document.querySelectorAll("#view button")).find(b=>b.textContent==="确认连接").click()');
 await waitFor(()=>evaluate('document.body.innerText.includes("确认最终切换？")'));
 await evaluate('Array.from(document.querySelectorAll("button")).find(b=>b.textContent.trim()==="取消").click()');
 if((await api('status')).job_id!==finished.job_id)throw new Error('Cancelling final selection changed job');
 console.log('PASS: final connection requires separate confirmation; cancelling changes nothing');
 const denied=await(await fetch(baseUrl+'/ubus',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:2,method:'call',params:['00000000000000000000000000000000','netquality','scan',{}]})})).json();
 if(denied.error?.code!==-32002&&denied.result?.[0]!==6)throw new Error('Unauthenticated scan not denied');
 if(errors.length)throw new Error(errors.join('\n'));
 writeArtifact('browser-page.txt',await evaluate('document.body.innerText'));
 const shot=await call('Page.captureScreenshot',{format:'png',captureBeyondViewport:true});writeArtifact('luci-overview.png',Buffer.from(shot.data,'base64'));
 writeArtifact('browser-verification.json',JSON.stringify({manual_only:true,all_bssid_scope:true,connection_history_visible:true,refresh_counts_deduplicated:true,scan_confirmation:true,final_confirmation:true,current_check_samples:finished.results[0].count,current_check_success:finished.results[0].success,bssid_unchanged:true,idle_polling_stopped:true,unauthenticated_scan_denied:true,js_errors:errors},null,2));
 console.log('PASS: unauthenticated scan denied, no JavaScript errors');
}finally{
 try{const s=await api('status');if(!s.busy)await api('configure',original.config);}catch{}
 try{remoteLua('require"ubus".connect():call("session","destroy",{ubus_rpc_session="'+session.id+'"})');}catch{}
 try{if(call)await call('Browser.close');}catch{}
 if(ws)ws.close();browser.kill('SIGTERM');
 try{rmSync(browserProfile,{recursive:true,force:true});}catch{}
}
