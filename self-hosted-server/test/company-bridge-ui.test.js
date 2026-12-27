import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import vm from 'node:vm';
import { projectCompanySnapshot } from '../src/company-bridge.js';
const appSource = await fs.readFile(new URL('../../remote-control-web/app.js',import.meta.url),'utf8');
function functions(names) { return names.map(name => appSource.match(new RegExp(`(?:async )?function ${name}\\([^]*?\\n\\}`))[0]).join('\n'); }
function historyContext() {
 const context=vm.createContext({Date,Set,Math,String,Number,ACK_TIMEOUT_MS:30000,
  readField:(d,k,f)=>d[k]??f,toInteger:v=>Number(v)||0,toMillis:v=>Number(v)||0});
 vm.runInContext(functions(['normalizeCommandState','isServerTargetCommand','normalizeHistoryEntry','deriveHistoryEntry']),context);
 return context;
}
const source = await fs.readFile(new URL('../../remote-control-web/company-bridge-client.js', import.meta.url), 'utf8');
const {companyView, assertCompanyReady, companyRequestUpdate, companyRequestStatus, directOptions} = await import(`data:text/javascript;base64,${Buffer.from(source).toString('base64')}`);
const uid='MYTUFPC_4e8bb5ec68f3', now=1793934000000;

// 命令回覆與遊戲進度是兩個時間點。只有同一輪執行的任務活動可以顯示為恢復。
test('網頁區分恢復檢查、已送鍵、日誌確認與未恢復，不使用過期回報',()=>{
 const ctx=vm.createContext({});
 vm.runInContext(functions(['resumeProgress']),ctx);
 const doc={uid,directControlVersion:2,directSession:'a',directCommandSession:'a',
  status:'RUN',nonce:2,directCommandNonce:2,lastAckNonce:2,desiredState:'RUN',lastAckResult:'ACCEPTED'};
 for(const [state,kind] of Object.entries({CHECKING:'waiting',SENT:'waiting',ACTIVE:'acked',FAILED:'rejected',UNCONFIRMED:'rejected'})){
  const view=companyView({...doc,directInfo:{lrmcResumeState:state}});
  assert.equal(ctx.resumeProgress(view).kind,kind);
  assert.equal(ctx.resumeProgress({...view,directSession:'b'}),null);
  assert.equal(ctx.resumeProgress({...view,status:'PAUSE'}),null);
 }
 assert.equal(ctx.resumeProgress(companyView(doc)),null);
});
const raw=()=>({state:'STOP',nonce:3,controlSecret:'never', companyBridge:{version:1,enabled:true,epoch:'new',heartbeatAt:now}, companySnapshot:{uid,state:'RUN',online:true,lastHeartbeat:now,nonce:149,desiredSettingsRevision:4}, companyRequest:null});
test('heartbeat cursor ahead of precise ACK cannot mark a pending command successful',()=>{
 const snapshot=projectCompanySnapshot({device:{uid,state:'RUN',command_nonce:128,last_nonce:128},commands:[
  {nonce:128,command:'PAUSE',status:'PENDING',created_at:now},
  {nonce:127,command:'PAUSE',status:'ACKED',ack_result:'APPLIED',acked_at:now-1000}]});
 assert.equal(historyContext().deriveHistoryEntry(snapshot.commandHistory[0],snapshot,now).status,'WAITING_ACK');
 assert.equal(snapshot.lastAckNonce,127);
 const target=projectCompanySnapshot({device:{uid},commands:[{nonce:129,command:'SWITCH_SERVER',status:'ACKED',payload:{serverIndex:1,serverName:'HMT(HK,MO,TW)'},ack_payload:{serverIndex:2,serverName:'Asia'}}]});
 assert.equal(target.lastAckServerIndex,2);assert.equal(target.lastAckServerName,'Asia');
});
test('all rejected central ACK outcomes render as rejected, preserving completion semantics',()=>{
 const context=historyContext();
 for(const result of ['REJECTED','ERROR','NO_SERVER_CONFIG','INVALID_TARGET','CONFIG_CHANGED','ALREADY_CURRENT','BUSY','CONFIG_WRITE_FAILED','UNSUPPORTED_CLIENT','HANDLER_ERROR','NO_HANDLER','ALREADY_COMPLETED_TODAY']) {
  const snapshot=projectCompanySnapshot({device:{uid},commands:[{nonce:9,command:'SWITCH_SERVER',status:'ACKED',ack_result:result,created_at:now}]});
  assert.equal(context.deriveHistoryEntry(snapshot.commandHistory[0],snapshot,now).status,'REJECTED',result);
 }
 const snapshot=projectCompanySnapshot({device:{uid},commands:[{nonce:9,command:'COMPLETE_SERVER',status:'ACKED',ack_result:'ALREADY_COMPLETED_TODAY'}]});
 assert.equal(context.deriveHistoryEntry(snapshot.commandHistory[0],snapshot,now).status,'ACKED');
});
test('company view never merges old legacy fields into authoritative snapshot',()=>{
 const view=companyView(raw()); assert.equal(view.state,'RUN');assert.equal(view.nonce,149);assert.equal(view.controlSecret,undefined);
 assert.equal(companyView({...raw(),companySnapshot:null}).state,'OFFLINE');
});
test('requests write only companyRequest, no local nonce or settings revision allocation',()=>{
 const update=companyRequestUpdate(uid,raw(),{id:'test-id',kind:'command',payload:{command:'PAUSE'}},()=>({sentinel:'serverTimestamp'}),now);
 assert.deepEqual(Object.keys(update),['companyRequest']);
 assert.equal(update.companyRequest.expectedNonce,149);assert.equal(update.companyRequest.expectedRevision,4);assert.equal(update.companyRequest.epoch,'new');
 assert.deepEqual(update.companyRequest.createdAt,{sentinel:'serverTimestamp'});
});
test('stale/disabled/wrong uid/offline/pending bridge fails closed, same request can retry',()=>{
 for(const changed of [{companyBridge:{...raw().companyBridge,heartbeatAt:now-150001}},{companyBridge:{...raw().companyBridge,enabled:false}},{companySnapshot:{...raw().companySnapshot,lastHeartbeat:now-300001,online:false}}]) assert.throws(()=>assertCompanyReady(uid,companyView({...raw(),...changed}),now));
 assert.throws(()=>assertCompanyReady('other',companyView(raw()),now));
 const pending={...raw(),companyRequest:{id:'old',kind:'command'}};
 assert.throws(()=>companyRequestUpdate(uid,pending,{id:'new'},()=>now,now));
 assert.equal(companyRequestUpdate(uid,pending,{id:'old',kind:'command',payload:{}},()=>now,now).companyRequest.id,'old');
});
test('bridge receipt is not device ACK and rejection is visible',()=>{
 let data=companyView({...raw(),companyRequest:{id:'request',kind:'command'}});
 assert.equal(companyRequestStatus(data).state,'waiting');
 data.companyReceipt={id:'request',status:'REJECTED',code:'COMPANY_STALE_BASELINE'};
 assert.equal(companyRequestStatus(data).state,'rejected');
 data.companyReceipt={id:'request',status:'ACCEPTED',nonce:150};
 assert.equal(companyRequestStatus(data).state,'waiting');
 data.commandHistory=[{commandNonce:150}];
 assert.equal(companyRequestStatus(data),null);
});

function settingsHarness() {
 const document=raw(); document.companyBridge.heartbeatAt=Date.now();
 Object.assign(document.companySnapshot,{lastHeartbeat:Date.now(),remoteSettingsSchemaVersion:1,lastSettingsAckRevision:4,effectiveSettingsRevision:4,
  effectiveMailNotifyEnabled:true,effectiveServerScheduleEnabled:true,effectiveServerScheduleList:'Asia',effectiveMaxRestartCount:10});
 const writes=[],summary={textContent:'previous device'};
 const context=vm.createContext({Date,Set,Math,Object,String,Number,Boolean,Error,crypto:{randomUUID:()=> 'test-id'},
  companyView,assertCompanyReady,companyRequestUpdate,companyRequestStatus,serverTimestamp:()=>123,
  pcDropdown:{value:uid},selectedClientData:()=>companyView(document),readField:(d,k,f)=>d[k]??f,
  toInteger:(v,f)=>Number.isFinite(Number(v))?Number(v):f,toBoolean:(v,f=false)=>v??f,toMillis:v=>Number(v)||0,
  SETTINGS_SCHEMA_VERSION:1,MAX_REMOTE_SERVERS:5,SUPPORTED_SERVERS:['Asia','HMT(HK,MO,TW)'],MAINTENANCE_SETTING_KEYS:[],
  canonicalServerSchedule:s=>String(s).split('|').map(x=>x.trim()).filter(Boolean),currentServerOrderValues:()=>['Asia'],renderSettingsServerRows:()=>{},
  settingsServerEnabled:{checked:true},settingsMailEnabled:{checked:true},settingsDiagnosticsEnabled:{checked:true},
  settingsDiagnosticsInterval:{value:'60'},settingsDiagnosticsKeepCount:{value:'30'},settingsMaxRestartCount:{value:'10'},
  settingsSaving:false,settingsError:'',settingsDirty:false,settingsPreferEffective:false,settingsFormSourceKey:'',settingsFormClientId:'',
  db:{},COLLECTION:'ahk_clients',doc:()=>({}),cache:new Map(),renderSettingsPage:()=>{},renderSelectedClient:()=>{},
  document:{getElementById:()=>summary},setSettingsStatus:()=>{},isClientOnline:()=>true,fmtTs:()=>'',
  runTransaction:async(_db,cb)=>cb({get:async()=>({exists:()=>true,data:()=>document}),update:(_ref,p)=>writes.push(p)})});
 vm.runInContext(functions(['readRemoteSettings','settingsSourceKey','populateSettingsForm','validateSettingsForm','assertFirestoreControlWritable','saveRemoteSettings','renderSettingsStatus']),context);
 context.populateSettingsForm(context.readRemoteSettings(companyView(document)),uid);
 return {context,document,writes,summary};
}
test('unknown company SMTP capability permits preserving enabled mail, not falsely disabling it',async()=>{
 const {context,writes,document}=settingsHarness();
 const result=await context.saveRemoteSettings({preventDefault(){}});
 assert.equal(writes.length,1,context.settingsError);assert.equal(result.revision,null);
 assert.equal(writes[0].companyRequest.payload.mailNotifyEnabled,true);
 document.companySnapshot.effectiveMailNotifyEnabled=false;
 assert.equal(context.validateSettingsForm(companyView(document)).mailNotifyEnabled,false);
 document.companySnapshot.mailNotifyConfigured=false;
 document.companySnapshot.effectiveMailNotifyEnabled=true;
 assert.equal(context.validateSettingsForm(companyView(document)).mailNotifyEnabled,true);
});
test('dirty company form keeps its original baseline and refuses a newer acknowledged revision',async()=>{
 const {context,writes,document}=settingsHarness(); document.companySnapshot.mailNotifyConfigured=true;
 context.settingsDirty=true;context.settingsMaxRestartCount.value='12';
 Object.assign(document.companySnapshot,{desiredSettingsRevision:5,effectiveSettingsRevision:5,lastSettingsAckRevision:5,effectiveServerScheduleEnabled:false});
 await context.saveRemoteSettings({preventDefault(){}});
 assert.equal(writes.length,0);assert.match(context.settingsError,/設定.*變更|重新載入/);
 assert.equal(context.settingsDirty,true);
});
test('pending company settings refresh effective summary when selecting another device',()=>{
 const {context,document,summary}=settingsHarness();
 document.companyRequest={id:'pending',kind:'settings'};
 context.renderSettingsStatus();
 assert.match(summary.textContent,/revision 4/);assert.match(summary.textContent,/Asia/);
});

test('real company settings handler writes only versioned request and preserves maintenance fields', async()=>{
 const {context,document,writes}=settingsHarness();
 context.MAINTENANCE_SETTING_KEYS=['maintenanceEnabled','maintenanceDelayUntilUtc','maintenanceOverrideEventId','maintenanceSkipEventId','maintenanceRefreshRequestId'];
 Object.assign(document.companySnapshot,{effectiveMaintenanceEnabled:false,effectiveMaintenanceDelayUntilUtc:0,effectiveLiveQualityProfile:'balanced'});
 const result=await context.saveRemoteSettings({preventDefault(){}});
 assert.equal(writes.length,1,context.settingsError);
 assert.deepEqual(Object.keys(writes[0]),['companyRequest']);
 assert.equal(writes[0].companyRequest.payload.maintenanceEnabled,false);
 assert.equal(writes[0].companyRequest.payload.serverScheduleList,'Asia');
 assert.equal(result.revision,null);
});

// 直連文件可能帶著上一代橋接或舊程序未完成的指令。狀態只能來自本輪回報，
// 歷史可追查，但過期指令不能讓按鈕永遠卡在等待中，也不能回填本機私有值。
test('直連只顯示本輪狀態，略過舊命令、跳號設定及未開放欄位',()=>{
 const data={...raw(),uid,directControlVersion:2,directSession:'new',directCommandSession:'old',
  directCommandNonce:3,commandHistory:[{nonce:3}],desiredState:'STOP',desiredSettingsRevision:9,directSettingsRevision:9,
  directInfo:{effectiveSettingsRevision:5,displayName:'測試機',effectiveMailNotifyEnabled:true,effectiveGamePath:'local'}};
 const view=companyView(data);
 assert.equal(view.displayName,'測試機');
 assert.equal(view.commandHistory.length,1);
 assert.equal(view.directCursor,3);
 for(const key of ['desiredState','nonce','desiredSettingsRevision','companyBridge','controlSecret','effectiveMailNotifyEnabled','effectiveGamePath'])
  assert.ok(!Object.hasOwn(view,key),key);
 assert.equal(companyView({...data,directCommandSession:'new'}).desiredState,'STOP');
 assert.equal(companyView({...data,directControlVersion:1}).remoteSettingsSchemaVersion,undefined);
});

// 測試實際儲存函式，包含先前被拒的版本、離線預存與下一筆待確認設定不能被覆蓋。
test('直連拒絕後從本機值繼續，離線只寫入白名單且不覆蓋等待中的版本',async()=>{
 const {context,document,writes}=settingsHarness();
 const controls=Object.fromEntries(Object.entries(directOptions).map(([key,value])=>[key,
  {type:typeof value==='boolean'?'checkbox':'text',value:'',min:0,max:16383}]));
 Object.assign(context,{directOptions,directControl:key=>controls[key],isClientOnline:()=>false});
 vm.runInContext(functions(['readDirectForm']),context);
 Object.assign(document,{uid,directControlVersion:2,directSession:'a',status:'OFFLINE',
  directInfo:{...document.companySnapshot,lastSettingsAckRevision:5,lastSettingsAckApplied:false,directSettingsCursor:5,
   effectiveRecordingFps:30,effectiveMaintenanceEnabled:false},
  desiredSettingsRevision:5,directSettingsRevision:5,desiredRecordingFps:180});
 context.populateSettingsForm(context.readRemoteSettings(companyView(document)),uid);
 assert.equal(controls.RecordingFps.value,'30');
 controls.RecordingFps.value='50';
 const saved=await context.saveRemoteSettings({preventDefault(){}});
 assert.equal(writes.length,1,context.settingsError);
 assert.equal(saved.revision,6);
 assert.equal(writes[0].directSettingsRevision,6);
 assert.equal(writes[0].desiredRecordingFps,50);
 assert.equal(writes[0].desiredMaintenanceEnabled,false);
 assert.ok(!Object.keys(writes[0]).some(key=>/mail|path|smtp|password|args|exe|directory/i.test(key)));
 Object.assign(document,writes[0]);
 await context.saveRemoteSettings({preventDefault(){}});
 assert.equal(writes.length,1);
 assert.match(context.settingsError,/尚未收到 ACK/);
});
