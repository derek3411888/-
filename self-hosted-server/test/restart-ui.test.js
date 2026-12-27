import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import test from "node:test";

const companySource = readFileSync(new URL("../../remote-control-web/app.js", import.meta.url), "utf8");
const centralSource = readFileSync(new URL("../public/app.js", import.meta.url), "utf8");
const bridgeSource = readFileSync(new URL("../../remote-control-web/company-bridge-client.js", import.meta.url), "utf8");
const bridge = await import(`data:text/javascript;base64,${Buffer.from(bridgeSource).toString('base64')}`);
function functions(source, names) {
  return names.map((name) => {
    const match = new RegExp(`^(?:async )?function ${name}\\(`, "m").exec(source);
    assert.ok(match, `production function ${name} exists`);
    const rest = source.slice(match.index);
    const end = /\n(?:async )?function |\nbtnPause\.addEventListener|\nfunction refreshAdmin/.exec(rest);
    return end ? rest.slice(0, end.index) : rest;
  }).join("\n");
}

function companyHarness(overrides = {}) {
  let stored = { nonce: 7, lastAckNonce: 7, status: "RUN", lastHeartbeat: Date.now(), remoteRestartSupported: true, remoteRestartVersion: "5.33", payloadVersion: "5.33", ...overrides };
  const writes = [];
  const messages = [];
  let release = null;
  const context = vm.createContext({ Date, Map, Math, Set, String, Number, Boolean, Error,
    ...bridge, serverTimestamp: () => Date.now(),
    pcDropdown: { value: "PC" }, statusMsg: {}, db: {}, COLLECTION: "clients", cache: new Map(),
    COMMAND_HISTORY_LIMIT: 30, OFFLINE_THRESHOLD_MS: 300000, crypto: { randomUUID: () => "company-request-1" },
    sending: false, sendingState: "", commandError: null,
    selectedClientData: () => stored,
    readField: (data, field, fallback) => data?.[field] ?? fallback,
    toInteger: (value, fallback = 0) => Number.isFinite(Number(value)) ? Math.trunc(Number(value)) : fallback,
    toMillis: (input) => Number(input) || 0,
    deriveCommandHistory: (data) => data.commandHistory || [],
    renderSelectedClient: () => {}, assertFirestoreControlWritable: () => {},
    setCommandStatus: (...args) => messages.push(args), doc: () => ({}),
    runTransaction: async (_db, callback) => {
      if (release) await new Promise((resolve) => { release = resolve; });
      return callback({ get: async () => ({ exists: () => true, data: () => stored }),
        update: (_ref, patch) => { writes.push(patch); stored = { ...stored, ...patch }; } });
    }, window: { setTimeout: () => {} },
  });
  vm.runInContext(functions(companySource, ["normalizeStatus", "normalizeCommandState", "isServerTargetCommand", "isClientOnline", "supportsRemoteRestart", "commandValidationError", "pageFlow", "sendCommand"]), context);
  return { context, writes, messages, send: (command) => context.sendCommand(command),
    hold: () => { release = true; }, release: () => { const resolve = release; release = null; resolve(); },
    setStored: (patch) => { stored = { ...stored, ...patch }; } };
}

test("直連二版的六種命令都帶有當次執行識別，切服及完成需比對順序與名稱", async () => {
  const raw={uid:"PC",status:"RUN",directControlVersion:2,directSession:"start-1",directCursor:151,payloadVersion:"5.50",
    directInfo:{remoteRestartSupported:true,remoteRestartVersion:"5.50",serverScheduleEnabled:true,schemaVersion:8,
      serverProgressSchemaVersion:1,serverScheduleJson:'["HMT(HK,MO,TW)","Asia"]',currentServerIndex:1,currentServer:"HMT(HK,MO,TW)"}};
  for(const state of ["PAUSE","RUN","STOP","RESTART_UPDATE","SWITCH_SERVER","COMPLETE_SERVER"]){
    const h=companyHarness({...raw,status:state==="RUN"?"PAUSE":"RUN"});
    const view=bridge.companyView({...raw,status:state==="RUN"?"PAUSE":"RUN",lastHeartbeat:Date.now()});
    h.context.selectedClientData=()=>view;
    h.context.toBoolean=Boolean;
    vm.runInContext(functions(companySource,["readServerSchedule","readServerProgress","assertFirestoreControlWritable"]),h.context);
    await h.context.sendCommand(state,{serverIndex:2,serverName:"Asia"});
    const patch=h.writes[0];
    assert.equal(h.writes.length,1,state + JSON.stringify(h.messages));
    assert.equal(patch.directCommandSession,"start-1");
    assert.equal(patch.directCommandNonce,152);
    assert.equal(patch.desiredState,state);
    if(state.endsWith("_SERVER")) {
      assert.equal(patch.requestedServerIndex,2);
      assert.equal(patch.requestedServerName,"Asia");
    }
  }
  // 交易開始到提交期間若接收腳本已重建，不把先前畫面上的命令送給新程序。
  const stale=companyHarness({...raw,directSession:"start-2"});
  stale.context.selectedClientData=()=>bridge.companyView({...raw,lastHeartbeat:Date.now()});
  await stale.send("PAUSE");
  assert.equal(stale.writes.length,0);
});

test("Firebase 直連忽略舊橋接與舊命令，游標只用於配置新序號", async () => {
  // 重現舊橋接離線、本機已處理到 151、Firebase 停在 147 的切換情境。
  const raw = { uid: "PC", directControlVersion: 1, directCursor: 151, status: "RUN", lastHeartbeat: Date.now(),
    companyBridge: { enabled: true, heartbeatAt: 1 }, companySnapshot: { status: "OFFLINE" },
    selfHostedMode: "primary", nonce: 147, lastAckNonce: 146, desiredState: "STOP", remoteSettingsSchemaVersion: 1 };
  const h = companyHarness(raw);
  h.context.selectedClientData = () => bridge.companyView(raw);
  h.context.toBoolean = Boolean;
  vm.runInContext(functions(companySource, ["assertFirestoreControlWritable"]), h.context);
  const view = h.context.selectedClientData();
  assert.equal(view.companyBridge, undefined);
  assert.equal(view.remoteSettingsSchemaVersion, undefined);
  assert.equal(view.desiredState, undefined);
  assert.equal(view.lastAckNonce, undefined);
  assert.equal(h.context.pageFlow(view).PAUSE, true);
  for (const [i, command] of ["PAUSE", "RUN", "STOP"].entries()) {
    await h.send(command);
    const patch = h.writes[i];
    assert.equal(patch?.nonce, 152 + i);
    assert.equal(patch.directCommandNonce, patch.nonce);
    assert.equal(patch.desiredState, command);
    assert.equal(patch.companyRequest, undefined);
    Object.assign(raw, patch, { directCursor: patch.nonce });
    assert.equal(h.context.pageFlow(bridge.companyView(raw)).pending, true);
    Object.assign(raw, { status: command === "STOP" ? "OFFLINE" : command, lastAckNonce: patch.nonce, lastAckState: command });
    h.setStored(raw);
  }
  await h.send("RUN");
  assert.equal(h.writes.length, 3);
  assert.equal(bridge.companyView({ ...raw, nonce: 155 }).desiredState, undefined);
});

test("GitHub Pages 的暫停和開始僅適用於相反狀態，停止不排入離線裝置", async () => {
  for (const [status, command] of [["RUN", "PAUSE"], ["PAUSE", "RUN"]]) {
    const h = companyHarness({ status });
    await h.send(status);
    assert.equal(h.writes.length, 0);
    await h.send(command);
    assert.equal(h.writes.length, 1);
    assert.equal(h.writes[0].desiredState, command);
    const changed = companyHarness({ status });
    changed.hold();
    const previous = changed.send(command);
    changed.setStored({ status: command });
    changed.release();
    await previous;
    assert.equal(changed.writes.length, 0, "交易讀取的狀態已改變，不可重複切換");
  }
  for (const command of ["RUN", "PAUSE", "STOP"]) {
    const offline = companyHarness({ status: "OFFLINE" });
    await offline.send(command);
    assert.equal(offline.writes.length, 0);
  }
});

test("GitHub Pages 橋接離線或未取得收據時不覆蓋先前請求", async () => {
  const uid = 'MYTUFPC_4e8bb5ec68f3';
  const snapshot = { uid, nonce: 12, lastAckNonce: 12, desiredSettingsRevision: 4, status: "PAUSE", online: true, lastHeartbeat: Date.now() };
  for (const [age, outstanding, expected] of [[0, false, 1], [151000, false, 0], [0, true, 0]]) {
    const h = companyHarness({ ...snapshot, companySnapshot: snapshot,
      companyRequest: outstanding ? { id: "older", kind: "command" } : null,
      companyBridge: { version: 1, enabled: true, epoch: "v1", heartbeatAt: Date.now() - age } });
    h.context.pcDropdown.value = uid;
    await h.send("RUN");
    assert.equal(h.writes.length, expected);
    if (expected) {
      assert.deepEqual(Object.keys(h.writes[0]), ["companyRequest"]);
      assert.equal(h.writes[0].companyRequest.payload.command, "RUN");
    }
  }
});

test("GitHub Pages 停止優先，較早送出的指令回來時不能再寫入或解除停止", async () => {
  const h = companyHarness();
  h.hold();
  const paused = h.send("PAUSE");
  h.release();
  const stop = h.send("STOP");
  await Promise.all([paused, stop]);
  assert.deepEqual(h.writes.map((row) => row.desiredState), ["STOP"]);
});

test("company real sender emits restart once, blocks pending and lets STOP replace it", async () => {
  const harness = companyHarness();
  await harness.send("RESTART_UPDATE");
  assert.equal(harness.writes.length, 1);
  assert.equal(harness.writes[0].desiredState, "RESTART_UPDATE");
  assert.equal(harness.writes[0].nonce, 8);
  await harness.send("RESTART_UPDATE");
  assert.equal(harness.writes.length, 1);
  await harness.send("STOP");
  assert.equal(harness.writes.length, 2);
  assert.equal(harness.writes[1].nonce, 9);
  assert.equal(harness.writes[1].commandHistory[1].statusReason, "STOP_PRIORITY");
  await harness.send("STOP");
  assert.equal(harness.writes.length, 2);
});

test('company real sender writes bridge request without allocating central nonce', async () => {
  const uid = 'MYTUFPC_4e8bb5ec68f3';
  const snapshot = { uid, nonce: 149, lastAckNonce: 149, desiredSettingsRevision: 4, state: 'RUN', status: 'RUN', online: true,
    lastHeartbeat: Date.now(), remoteRestartSupported: true, remoteRestartVersion: '5.42', payloadVersion: '5.42' };
  const harness = companyHarness({ ...snapshot, companySnapshot: snapshot, companyBridge: {version:1,enabled:true,epoch:'epoch',heartbeatAt:Date.now()} });
  harness.context.pcDropdown.value = uid;
  await harness.send('RESTART_UPDATE');
  assert.equal(harness.writes.length, 1);
  assert.deepEqual(Object.keys(harness.writes[0]), ['companyRequest']);
  assert.equal(harness.writes[0].companyRequest.payload.command, 'RESTART_UPDATE');
  assert.equal(harness.writes[0].companyRequest.expectedNonce, 149);
});

test("company sender checks fresh transaction capability and blocks duplicate in-flight submit", async () => {
  for (const fields of [{ remoteRestartSupported: false }, { remoteRestartSupported: "true" }, { payloadVersion: "5.28" },
    { payloadVersion: "5.28", runtime: { remoteRestartSupported: true, remoteRestartVersion: "5.33", payloadVersion: "5.33" } },
    { status: "STOP" }, { lastHeartbeat: Date.now() - 301000 }]) {
    const harness = companyHarness(fields);
    await harness.send("RESTART_UPDATE");
    assert.equal(harness.writes.length, 0);
  }
  const harness = companyHarness();
  harness.hold();
  const first = harness.send("RESTART_UPDATE");
  await harness.send("RESTART_UPDATE");
  harness.setStored({ remoteRestartSupported: false });
  harness.release();
  await first;
  assert.equal(harness.writes.length, 0, "capability must be checked inside transaction, not only cached UI");
});

test("both real click handlers confirm only managed app restart, not Windows reboot", async () => {
  for (const [source, start, end, buttonName] of [
    [companySource, "btnPause.addEventListener", "btnSwitchServer.addEventListener", "btnRestart"],
    [centralSource, '$("pauseButton").addEventListener', '$("switchButton").addEventListener', "restartButton"],
  ]) {
    const buttons = new Map();
    const button = (name) => buttons.get(name) || (buttons.set(name, { addEventListener: (_event, fn) => buttons.get(name).click = fn }), buttons.get(name));
    const sent = [];
    const confirmations = [];
    let approved = false;
    const context = { $: button, btnPause: button("pause"), btnRun: button("run"), btnStop: button("stop"), btnRestart: button("btnRestart"),
      confirm: (text) => { confirmations.push(text); return approved; }, sendCommand: async (command) => sent.push(command), toast: () => {} };
    vm.runInNewContext(source.slice(source.indexOf(start), source.indexOf(end, source.indexOf(start))), context);
    assert.equal(typeof button(buttonName).click, "function");
    button(buttonName).click();
    assert.equal(sent.length, 0);
    approved = true;
    button(buttonName).click();
    await Promise.resolve();
    assert.deepEqual(sent, ["RESTART_UPDATE"]);
    assert.match(confirmations[0], /Windows/);
    assert.match(confirmations[0], /更新/);
    assert.match(confirmations[0], /完整關閉/);
  }
});

function centralHarness(devicePatch = {}) {
  const sent = [];
  const releases = [];
  let held = false;
  let requestNonce = 0;
  const elements = new Map();
  const element = (id) => elements.get(id) || (elements.set(id, {}), elements.get(id));
  const device = { uid: "PC", online: true, state: "RUN", status: { remoteRestartSupported: true, remoteRestartVersion: "5.33", payloadVersion: "5.33" }, ...devicePatch };
  const context = vm.createContext({ state: { selectedUid: "PC", devices: [device], details: { device }, migration: { mode: "primary" }, commandSending: new Map() },
    AbortSignal, $: element, setText: (id, value) => { element(id).textContent = value; }, clearTimeout() {}, setTimeout: () => 1, scheduleFullRefresh() {},
    crypto: { randomUUID: () => `central-request-${++requestNonce}` }, Date, Error, String, Set,
    selectedDevice: () => device, toast: () => {}, refresh: async () => {},
    api: async (path, input) => { sent.push({ path, ...input }); if (held) await new Promise((resolve) => { releases.push(resolve); }); return { nonce: 8 }; } });
  vm.runInContext(functions(centralSource, ["supportsRemoteRestart", "flowControls", "renderCommandControls", "pollCommandStatus", "commandLabel", "restartScheduledText", "sendCommand"]), context);
  context.renderCommandControls();
  return { context, sent, device, element, hold: () => { held = true; }, release: () => { held = false; releases.shift()(); }, send: (command) => context.sendCommand(command) };
}

test("開始只恢復已暫停的裝置，離線不排入新命令", async () => {
  for (const [state, command] of [["RUN", "RUN"], ["PAUSE", "PAUSE"], ["OFFLINE", "PAUSE"], ["OFFLINE", "STOP"]]) {
    const harness = centralHarness({ state, online: state !== "OFFLINE" });
    await assert.rejects(harness.send(command));
    assert.equal(harness.sent.length, 0);
  }
  const harness = centralHarness({ state: "PAUSE" });
  await harness.send("RUN");
  assert.equal(harness.sent[0].path, "/api/v1/devices/PC/commands");
  assert.equal(harness.sent[0].body.command, "RUN");
});

test("central real sender rejects legacy/offline and duplicate submit without disabling STOP", async () => {
  for (const patch of [{ status: {} }, { online: false }, { status: { remoteRestartSupported: "true" } },
    { status: { remoteRestartSupported: true, remoteRestartVersion: "5.33", payloadVersion: "5.28" } },
    { status: { payloadVersion: "5.28", runtime: { remoteRestartSupported: true, remoteRestartVersion: "5.33", payloadVersion: "5.33" } } }]) {
    const harness = centralHarness(patch);
    await assert.rejects(harness.send("RESTART_UPDATE"));
    assert.equal(harness.sent.length, 0);
  }
  const harness = centralHarness();
  harness.hold();
  const first = harness.send("RESTART_UPDATE");
  await harness.send("RESTART_UPDATE").catch(() => {});
  assert.equal(harness.sent.length, 1);
  const stop = harness.send("STOP");
  assert.equal(harness.sent[1].body.command, "STOP");
  harness.release(); await first;
  assert.equal(harness.context.state.commandSending.get("PC").requestId, "central-request-2", "finishing older request must not clear active STOP");
  harness.release(); await stop;
});

test("central sender rejects an already pending command locally but STOP still reaches transport", async () => {
  for (const patch of [{ pending_nonce: 7 }, { firestore_command: { pending: true, nonce: 7 } }]) {
    const harness = centralHarness(patch);
    if (patch.firestore_command) harness.context.state.migration.mode = "fallback";
    await assert.rejects(harness.send("RESTART_UPDATE"), /ACK|命令/);
    assert.equal(harness.sent.length, 0);
    await harness.send("STOP");
    assert.equal(harness.sent[0].body.command, "STOP");
  }
});

test("company real control renderer gates restart and never offers offline RUN; STOP remains available", () => {
  for (const [patch, disabled] of [[{}, false], [{ payloadVersion: "5.28" }, true], [{ remoteRestartSupported: false }, true],
    [{ lastHeartbeat: Date.now() - 301000 }, true], [{ nonce: 8 }, true]]) {
    const harness = companyHarness(patch);
    const button = () => ({ disabled: false, title: "" });
    Object.assign(harness.context, { btnPause: button(), btnRun: button(), btnRestart: button(), btnStop: button(),
      btnSwitchServer: button(), serverTargetSelect: { options: [], value: "" },
      readServerSchedule: () => ({ enabled: false, list: [] }) });
    harness.context.cache.set("PC", {});
    vm.runInContext(functions(companySource, ["setButtonsDisabled"]), harness.context);
    harness.context.setButtonsDisabled(false);
    assert.equal(harness.context.btnRestart.disabled, disabled);
    assert.equal(harness.context.btnStop.disabled, Boolean(patch.lastHeartbeat));
    assert.equal(harness.context.btnRun.disabled, true);
    assert.equal(harness.context.btnPause.disabled, Boolean(patch.lastHeartbeat || patch.nonce));
  }
});

test("只有同版執行端有重新啟動能力，待處理指令仍可被停止取代", () => {
  for (const [patch, disabled] of [[{}, false], [{ online: false }, true], [{ pending_nonce: 8 }, true],
    [{ status: { remoteRestartSupported: true, remoteRestartVersion: "5.33", payloadVersion: "5.28" } }, true]]) {
    const { element, device } = centralHarness(patch);
    assert.equal(element("restartButton").disabled, disabled);
    assert.equal(element("stopButton").disabled, !device.online);
    if (!device.online) assert.equal(element("runButton").disabled, true);
  }
});

test("自架和備援皆區分重啟受理、完成與裝置拒絕", () => {
  for (const firestore of [false, true]) {
    const { context, device, element } = centralHarness();
    context.state.migration.mode = firestore ? "shadow" : "primary";
    for (const result of ["ACCEPTED", "HANDLER_ERROR"]) {
      const command = { command: "RESTART_UPDATE", nonce: 8, status: "ACKED", ack_result: result, ack_detail: "裝置拒絕" };
      if (firestore) device.firestore_command = { ...command, lastAckNonce: 8, lastAckState: command.command,
        lastAckResult: result, lastAckDetail: command.ack_detail };
      else device.last_command = command;
      context.renderCommandControls();
      const output = element("commandStatus");
      if (result === "ACCEPTED") {
        assert.match(output.textContent, /尚未完成/);
        assert.match(output.textContent, /心跳.*版本/);
        assert.match(output.className, /warning/);
      } else {
        assert.match(output.textContent, /裝置拒絕/);
        assert.match(output.className, /danger/);
      }
    }
  }
});

test("暫停、開始、停止的按鈕跟著實際狀態變化，延遲回覆期間不會重複送出", async () => {
  const { context, device, element, send, sent } = centralHarness();
  const check = (run, pause, stop) => {
    context.renderCommandControls();
    assert.deepEqual(["runButton", "pauseButton", "stopButton"].map((id) => !element(id).disabled), [run, pause, stop]);
  };
  check(false, true, true);
  for (const [index, command] of ["PAUSE", "RUN", "STOP"].entries()) {
    context.api = async (path, { body }) => { sent.push({ path, body }); return { nonce: index + 8 }; };
    await send(command);
    check(false, false, command !== "STOP");
    await send(command).catch(() => {});
    assert.equal(sent.length, index + 1);
    device.last_command = { command, status: "ACKED", nonce: index + 8, ack_result: command === "STOP" ? "APPLIED" : "ACCEPTED" };
    device.online = command !== "STOP";
    device.state = device.online ? command : "OFFLINE";
    check(command === "PAUSE", command === "RUN", device.online);
  }
  assert.match(element("commandStatus").textContent, /已停止.*電腦/);
  assert.deepEqual(sent.map(({ body }) => body.command), ["PAUSE", "RUN", "STOP"]);
});

// 即使回覆已到，也不能把尚未更新的舊心跳當成下一次點擊依據。
test("受理先於心跳時，只開放停止；停止失敗時保留重試能力", async () => {
  const now = Date.now();
  const { context, device, send, element } = centralHarness({ last_seen: new Date(now - 2000).toISOString() });
  await send("PAUSE");
  device.last_command = { command: "PAUSE", nonce: 8, status: "ACKED", ack_result: "ACCEPTED", acked_at: new Date(now - 1000).toISOString() };
  context.renderCommandControls();
  assert.equal(element("pauseButton").disabled, true);
  assert.equal(element("runButton").disabled, true);
  assert.equal(element("stopButton").disabled, false);
  assert.match(element("commandStatus").textContent, /等待腳本回報/);
  device.state = "PAUSE";
  device.last_seen = new Date(now).toISOString();
  context.renderCommandControls();
  assert.equal(element("runButton").disabled, false);
  device.last_command = { command: "STOP", nonce: 9, status: "ACKED", ack_result: "HANDLER_ERROR", ack_detail: "關閉失敗" };
  context.renderCommandControls();
  assert.equal(element("stopButton").disabled, false);
  assert.match(element("commandStatus").textContent, /關閉失敗/);
});

test("按鈕送出正確指令，停止必須先確認，取消不送出", async () => {
  const start = centralSource.indexOf('$("pauseButton").addEventListener');
  const end = centralSource.indexOf('$("switchButton").addEventListener', start);
  const clicks = {}, sent = [];
  let confirmed = false;
  vm.runInNewContext(centralSource.slice(start, end), {
    $: (id) => ({ addEventListener: (_event, handler) => { clicks[id] = handler; } }),
    confirm: (text) => { assert.match(text, /停止.*電腦上重新開啟/); return confirmed; },
    sendCommand: async (command) => sent.push(command), toast: () => {},
  });
  clicks.pauseButton();
  clicks.runButton();
  clicks.stopButton();
  assert.deepEqual(sent, ["PAUSE", "RUN"]);
  confirmed = true;
  clicks.stopButton();
  assert.deepEqual(sent, ["PAUSE", "RUN", "STOP"]);
});

test("切換裝置或寫入凍結時，不得把舊畫面的命令交給新裝置", async () => {
  const { context, send, sent, element } = centralHarness();
  context.state.selectedUid = "OTHER";
  context.renderCommandControls();
  assert.equal(element("stopButton").disabled, true);
  await assert.rejects(send("STOP"));
  context.state.selectedUid = "PC";
  context.state.migration.writesFrozen = true;
  await assert.rejects(send("PAUSE"));
  assert.equal(sent.length, 0);
});

test("網路錯誤解除送出鎖定，舊裝置的晚到回覆不能改變新裝置的按鈕", async () => {
  const { context, send, element, hold, release } = centralHarness();
  const api = context.api;
  context.api = async () => { throw new Error("network"); };
  await assert.rejects(send("PAUSE"), /network/);
  assert.equal(element("pauseButton").disabled, false);
  context.api = api;
  hold();
  const first = send("PAUSE");
  context.state.selectedUid = "OTHER";
  context.state.details = { device: { uid: "OTHER", state: "PAUSE", online: true } };
  context.renderCommandControls();
  release();
  await first;
  assert.equal(element("runButton").disabled, false);
  assert.equal(element("pauseButton").disabled, true);
});

test("restart ACCEPTED history is scheduled, never completed by ACK alone", () => {
  const context = vm.createContext({ fmtTs: () => "time", readField: (_data, _key, fallback) => fallback, toInteger: Number, ACK_TIMEOUT_MS: 30000 });
  vm.runInContext(functions(companySource, ["historyStatusLabel", "historyStatusClass", "historyStatusDetail", "commandHistoryLabel"]), context);
  const entry = { requestedState: "RESTART_UPDATE", status: "ACKED", ackResult: "ACCEPTED", ackDetail: "scheduled", commandNonce: 8 };
  assert.match(context.commandHistoryLabel(entry), /重新啟動/);
  assert.match(context.historyStatusLabel(entry), /排程|受理/);
  assert.equal(context.historyStatusClass(entry), "waiting");
  assert.match(context.historyStatusDetail(entry, {}), /心跳/);
  assert.match(context.historyStatusDetail(entry, {}), /進度|版本/);
});

test("company reconciliation preserves explicit priority STOP supersession before any later ACK", () => {
  const context = vm.createContext({ Date, Set, Math, String, Number, ACK_TIMEOUT_MS: 30000,
    readField: (data, key, fallback) => data[key] ?? fallback, toInteger: (input) => Number(input) || 0,
    toMillis: (input) => Number(input) || 0 });
  vm.runInContext(functions(companySource, ["normalizeCommandState", "isServerTargetCommand", "normalizeHistoryEntry", "deriveHistoryEntry", "historyStatusLabel", "historyStatusDetail"]), context);
  const entry = { commandNonce: 8, requestedState: "RESTART_UPDATE", status: "SUPERSEDED", statusReason: "STOP_PRIORITY", sentAt: 1000 };
  for (const lastAckNonce of [7, 8, 9]) {
    const actual = context.deriveHistoryEntry(entry, { lastAckNonce, lastAckState: "RESTART_UPDATE", lastAckResult: "ACCEPTED" }, 2000);
    assert.equal(actual.status, "SUPERSEDED");
    assert.equal(actual.statusReason, "STOP_PRIORITY");
    assert.match(context.historyStatusLabel(actual), /關閉|STOP/);
    assert.match(context.historyStatusDetail(actual, {}), /優先/);
    assert.doesNotMatch(context.historyStatusDetail(actual, {}), /ACK 已前進/);
  }
});
