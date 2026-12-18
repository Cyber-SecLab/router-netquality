// SPDX-License-Identifier: MIT
// Copyright (c) 2026 LaoZ (SecLab)
'use strict';
'require view';
'require rpc';
'require poll';
'require ui';

var statusCall=rpc.declare({object:'netquality',method:'status',expect:{'':{}}});
var scanCall=rpc.declare({object:'netquality',method:'scan',expect:{'':{}}});
var checkCall=rpc.declare({object:'netquality',method:'check',expect:{'':{}}});
var cancelCall=rpc.declare({object:'netquality',method:'cancel',expect:{'':{}}});
var recoverCall=rpc.declare({object:'netquality',method:'recover',expect:{'':{}}});
var selectCall=rpc.declare({object:'netquality',method:'select',params:['job_id','bssid'],expect:{'':{}}});
var configureCall=rpc.declare({object:'netquality',method:'configure',params:['url','timeout','sample_count'],expect:{'':{}}});
function when(n){return n?new Date(n*1000).toLocaleString():'暂无';}
function ms(n){return n==null?'—':n+' ms';}
function table(headers,rows){return E('table',{'class':'table'},[
 E('tr',{'class':'tr table-titles'},headers.map(function(h){return E('th',{'class':'th'},h);}))
].concat(rows.length?rows.map(function(r){return E('tr',{'class':'tr'},r.map(function(v){return E('td',{'class':'td'},typeof v==='object'?v:String(v==null?'—':v));}));}):[
 E('tr',{'class':'tr'},E('td',{'class':'td',colspan:String(headers.length)},'尚无本次实测结果'))]));}

return view.extend({
 load:function(){return statusCall();},
 loadError:function(error){this.summary.replaceChildren(E('p',{style:'color:#b44'},'暂时无法连接管理界面。测试和恢复在路由器本机继续；连接恢复后点击“刷新状态”。'+error.message));},
 render:function(data){
  if(data.error)throw new Error(data.error);
  var self=this;this.fields={};this.readonly=!L.hasViewPermission();
  this.summary=E('div');this.results=E('div',{style:'overflow-x:auto'});this.history=E('div',{style:'overflow-x:auto'});this.busy=false;
  function button(id,text,fn){return E('button',{id:id,'class':'cbi-button cbi-button-action',disabled:self.readonly||null,click:ui.createHandlerFn(self,fn)},text);}
  this.scanButton=button('netquality-scan','扫描并逐个实测',function(){
   self.confirm('开始扫描并逐个实测？','将扫描同一 Wi-Fi 的全部可见 BSSID，逐个连接，每个请求 '+self.config.sample_count+' 次；候选多时可能需要较长时间，并会短暂中断上网。任务在路由器本机执行，不依赖网页或 SSH。可随时停止并恢复原连接，最终切换由你确认。',function(){return self.action(scanCall);});
  });
  this.checkButton=button('netquality-check','仅检测当前连接',function(){return self.action(checkCall);});
  this.refreshButton=button('netquality-refresh','刷新状态',function(){return self.refresh().catch(function(e){self.loadError(e);});});
  this.cancelButton=button('netquality-cancel','停止测试并恢复原连接',function(){return self.action(cancelCall);});
  this.recoverButton=button('netquality-recover','重试恢复原连接',function(){return self.action(recoverCall);});
  function field(name,label,min,max){
   var attrs={id:'netquality-'+name,type:name==='url'?'url':'number',value:String(data.config[name]),'class':'cbi-input-text',disabled:self.readonly||null};
   if(min!=null)attrs.min=String(min);if(max!=null)attrs.max=String(max);
   var input=E('input',attrs);self.fields[name]=input;
   return E('div',{'class':'cbi-value'},[E('label',{'class':'cbi-value-title','for':attrs.id},label),E('div',{'class':'cbi-value-field'},input)]);
  }
  this.preset=E('select',{'class':'cbi-input-select',disabled:this.readonly||null,change:function(ev){if(ev.target.value)self.fields.url.value=ev.target.value;}},[
   E('option',{value:''},'选择预设或输入自定义网址'),E('option',{value:'https://www.google.com/'},'Google'),E('option',{value:'https://www.baidu.com/'},'百度')]);
  this.saveButton=button('netquality-save','保存设置',function(){var f=self.fields;return self.action(function(){return configureCall(f.url.value.trim(),Number(f.timeout.value),Number(f.sample_count.value));});});
  var root=E('div',{},[
   E('h2',{},'BSSID 手动扫描与实测'),
   E('p',{},'没有定时检测。断网时打开此页面，手动启动一次测试；测试结束先恢复原连接，再由你确认最终切换。'),
   this.summary,
   E('p',{},[this.scanButton,' ',this.checkButton,' ',this.refreshButton]),
   E('p',{},[this.cancelButton,' ',this.recoverButton]),
   E('h3',{},'本次实测结果'),this.results,
   E('h3',{},'该 Wi-Fi 的历史连接记录'),this.history,
   E('h3',{},'测试设置'),
   E('div',{'class':'cbi-value'},[E('label',{'class':'cbi-value-title'},'网站预设'),E('div',{'class':'cbi-value-field'},this.preset)]),
   field('url','检测网址（HTTPS）'),field('timeout','单次请求超时（秒）',3,30),
   field('sample_count','每个 BSSID 请求次数',1,5),
   E('p',{},this.saveButton),
   E('p',{},'测试全部扫描到的同名网络 BSSID，并保留原连接作为基线，不按信号强弱截断。推荐先看本次成功率，再看速度；速度接近时优先日常连接次数较多的 AP。需要认证、连接超时、身份变化的候选不作为推荐。'),
   E('p',{},'日常连接次数包含本工具确认成功，以及连接事件或页面刷新观测到的连接；重复刷新不增加次数。轮测连接和自动恢复不增加日常次数。轮测连接成功指关联并取得 IP，不代表已通过网页认证或能上网。统计从新版开始，旧版网页请求数不折算连接次数；未观测到的旧连接和重复重连无法补记。'),
   E('p',{},'测试期间可能断网；不要给路由器断电。网页关闭不会停止任务。本机独立保护进程会在异常或超时时尝试恢复原连接。若原 AP 也不可用，恢复可能失败；可用本地管理界面重试。'),
   E('p',{},'意外重启后只尝试恢复未完成任务的原连接，不会自动开始新的扫描或网站检测。检测下载网站 HTML，不包含浏览器的其他资源。')
  ]);
  this.update(data);
  poll.add(function(){if(!self.busy)return Promise.resolve();return self.refresh().catch(function(e){self.loadError(e);});},2);
  return root;
 },
 confirm:function(title,text,fn){ui.showModal(title,[E('p',{},text),E('div',{'class':'right'},[
  E('button',{'class':'cbi-button',click:ui.hideModal},'取消'),' ',
  E('button',{'class':'cbi-button cbi-button-action',click:function(){ui.hideModal();return fn();}},'确认')])]);},
 action:function(fn){var self=this;return fn().then(function(r){if(r.error)throw new Error(r.error);return self.refresh();}).catch(function(e){ui.addNotification(null,E('p',{},e.message));});},
 refresh:function(){return statusCall().then(L.bind(this.update,this));},
 update:function(s){
  if(s.error)throw new Error(s.error);
  var self=this,conn=s.connection||{};this.config=s.config;this.busy=!!s.busy;
  this.scanButton.disabled=this.readonly||s.busy||s.recovery_pending;
  this.checkButton.disabled=this.readonly||s.busy||s.recovery_pending;
  this.saveButton.disabled=this.readonly||s.busy;this.preset.disabled=this.readonly||s.busy;
  Object.keys(this.fields).forEach(function(k){self.fields[k].disabled=self.readonly||s.busy;});
  this.cancelButton.style.display=s.busy?'':'none';this.cancelButton.disabled=this.readonly;
  this.recoverButton.style.display=s.recovery_pending&&!s.busy?'':'none';this.recoverButton.disabled=this.readonly;
  var labels={idle:'等待手动启动',queued:'任务已提交',scanning:'扫描中',connecting:'连接候选中',measuring:'实测中',awaiting_restore:'等待恢复',restoring:'恢复原连接中',done:'已完成',cancelled:'已停止',failed:'任务中断',selected:'已确认切换',restore_failed:'恢复未成功'};
  this.summary.replaceChildren(
   E('h3',{},'状态：'+(labels[s.phase]||s.phase)),E('p',{},s.message||''),
   E('p',{},'测试网站：'+(s.url||s.config.url)+'　Wi-Fi：'+(s.ssid||conn.ssid||'未知')),
   E('p',{},'上次读取的连接：'+(conn.bssid||'未连接')+'　信号：'+(conn.signal==null?'—':conn.signal+' dBm')),
   E('p',{},'原 BSSID：'+(s.original_bssid||'暂无')+(s.total?'　进度：'+(s.index||0)+'/'+s.total:'')),
   E('p',{},s.kind==='check'?'本次只检测当前连接。':(s.scope==='legacy_limited'?'这批结果来自旧版限量测试。下次手动扫描将测试全部可见的同名 BSSID。':(s.detected_total!=null?'本次扫描发现 '+s.detected_total+' 个 BSSID；计划测试 '+s.total+' 个（含原连接基线）。':'扫描范围：全部可见的同名 BSSID'))),
   E('p',{},'开始：'+when(s.started_at)+'　完成：'+when(s.finished_at)),
   E('p',{},s.error?'任务说明：'+s.error:''),E('p',{},s.statistics_error||''),
   E('p',{},s.phase==='selected'?'已确认连接：'+(s.selected_bssid||conn.bssid||'未知'):(s.recommended_bssid?'本次推荐：'+s.recommended_bssid+'（仍需你确认，未自动留在此 AP）':'尚无足够的成功实测可供推荐'))
  );
  var rows=Array.isArray(s.results)?s.results.slice():[];
  this.results.replaceChildren(table(['BSSID','信号 / 频段','本次成功次数','成功请求中位耗时','日常 / 主动选择次数','轮测成功连接次数','结果说明','操作'],rows.map(function(r){
   var choose=E('button',{'class':'cbi-button',disabled:self.readonly||s.busy||!s.finished_at?true:null,click:ui.createHandlerFn(self,function(){
    self.confirm('确认最终切换？','连接 '+r.bssid+'。切换可能短暂断网，部分网络需要你重新完成网页认证；失败时会尝试恢复原连接。',function(){return self.action(function(){return selectCall(s.job_id,r.bssid);});});
   })},'确认连接');
   return [r.bssid+(r.bssid===s.recommended_bssid?'（推荐）':''),(r.signal==null?'—':r.signal+' dBm')+' / '+(r.band||'—'),r.success+'/'+r.count,r.success?ms(r.median_ms):'—',(r.daily_connections||0)+' / '+(r.manual_selections||0),r.test_connections||0,r.note||'',choose];
  })));
  var history=Array.isArray(s.connection_history)?s.connection_history:[];
  var totals=s.connection_totals||{};
  this.history.replaceChildren(E('p',{},'该 Wi-Fi 累计日常连接 '+(totals.daily_connections||0)+' 次，其中主动选择 '+(totals.manual_selections||0)+' 次；另有轮测成功连接 '+(totals.test_connections||0)+' 次。'),
   E('p',{},'开始记录：'+when(s.statistics_since)+'。推荐在成功率相同时，将耗时以最快值的 20% 或至少 200 ms 分档，同档优先日常连接次数更多的 AP；轮测次数不参与加权。'),
   table(['BSSID','日常连接次数','其中主动选择次数','轮测成功 / 尝试次数','最后日常连接'],history.map(function(r){return [r.bssid,r.daily_connections,r.manual_selections,r.test_connections+' / '+r.test_attempts,when(r.last_connected_at)];})));
 }
,handleSaveApply:null,handleSave:null,handleReset:null
});
