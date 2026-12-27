const UIDS = ['MYDESKPC_60cf84ad1ea2', 'MYTUFPC_4e8bb5ec68f3'];
// 直連與舊版橋接共用裝置文件。只取當代 payload 寫入的資料和它接受的設定，
// 不把歷史的權限、快照、郵件、路徑或未配套的指令拼進新狀態。
export const directOptions = Object.freeze({
  DeviceAlias: "", DisplayName: "", ServerSwitchX: 640, ServerSwitchY: 549,
  RecordingEnabled: false, RecordingSimple: true, RecordingQuality: "balanced",
  RecordingFps: 30, RecordingCrf: 23, RecordingKeep: 5, RecordingStopMode: "reward_end", RecordingStopTask: "",
});
const directSettings = [
  "ServerScheduleEnabled", "ServerScheduleList", "RuntimeDiagnosticsEnabled", "RuntimeDiagnosticsIntervalSec",
  "RuntimeDiagnosticsErrorKeepCount", "MaxRestartCount", "MaintenanceEnabled", "MaintenanceRefreshRequestId",
  ...Object.keys(directOptions),
];
const directStatus = [
  "schemaVersion", "displayName", "remoteRestartSupported", "remoteRestartVersion",
  "currentStep", "currentStepLevel", "currentStepDetail", "lrmcResumeState", "currentServer", "currentServerLabel",
  "currentServerIndex", "currentServerTotal", "verifiedServer", "serverScheduleEnabled", "serverScheduleJson",
  "serverProgressSchemaVersion", "serverCycleKey", "serverCompletedCycleJson", "serverCompletedCount",
  "serverAllCompletedToday", "serverSwitchNotifyPending", "pendingServerSwitchName", "pendingServerSwitchIndex",
  "pendingServerSwitchSource", "lastServerSwitchCompletedName", "lastServerSwitchCompletedIndex",
  "lastServerSwitchCompletedTotal", "lastServerSwitchCompletedSource", "lastServerSwitchCompletedAt",
  "recentEventsJson", "recentEventCount", "lastRuntimeEventAt", "gameMaintenanceJson",
  "recordingEnabled", "recordingActive", "recordingState", "recordingStateDetail", "recordingStateUpdatedAt",
  "recordingStatusAvailable", "remoteSettingsSchemaVersion", "effectiveSettingsRevision", "directSettingsCursor",
  "lastSettingsAckRevision", "lastSettingsAckResult", "lastSettingsAckDetail", "lastSettingsAckApplied",
  "lastSettingsAckAt", ...directSettings.map((key) => "effective" + key),
];

export function companyView(raw) {
  if (raw?.directControlVersion === 1 || raw?.directControlVersion === 2) {
    const full = raw.directControlVersion === 2;
    const view = {
      directControlVersion: raw.directControlVersion, uid: raw.uid, computerName: raw.computerName,
      status: raw.status, lastHeartbeat: raw.lastHeartbeat, payloadVersion: raw.payloadVersion,
      directCursor: Math.max(raw.directCursor || 0, raw.nonce || 0, raw.lastAckNonce || 0),
    };
    if (full) {
      view.directSession = raw.directSession;
      view.directCommandSession = raw.directCommandSession;
      for (const field of directStatus) {
        if (Object.hasOwn(raw.directInfo || {}, field)) view[field] = raw.directInfo[field];
      }
      // 允許離線儲存到下一次啟動。拒絕上一代舊設定、沒有標記的寫入及跳號。
      const cursor = Math.max(view.directSettingsCursor || 0, view.effectiveSettingsRevision || 0);
      if (raw.desiredSettingsRevision > 0 && raw.directSettingsRevision === raw.desiredSettingsRevision &&
          raw.desiredSettingsRevision >= cursor && raw.desiredSettingsRevision <= cursor + 1) {
        view.desiredSettingsRevision = raw.desiredSettingsRevision;
        for (const key of directSettings) view["desired" + key] = raw["desired" + key];
      }
    }
    if (raw.nonce > 0 && raw.directCommandNonce === raw.nonce) {
      // 新執行個體不接手上一輪未完成的即時指令，但保留歷史與精確回覆。
      for (const field of ["commandHistory", "lastAckNonce", "lastAckState", "lastAckAt", "lastAckResult",
        "lastAckDetail", "lastAckServerIndex", "lastAckServerName"]) {
        if (Object.hasOwn(raw, field)) view[field] = raw[field];
      }
      if (!full || raw.directCommandSession === view.directSession || raw.nonce === raw.lastAckNonce) {
        for (const field of ["nonce", "desiredState", "commandUpdatedAt", "commandRequestId",
          "requestedServerIndex", "requestedServerName"]) view[field] = raw[field];
      }
    }
    return view;
  }
  if (!raw?.companyBridge) return raw;
  return { ...(raw.companySnapshot || { uid: raw.uid, state: 'OFFLINE', lastHeartbeat: 0 }),
    companyBridge: raw.companyBridge, companyRequest: raw.companyRequest, companyReceipt: raw.companyReceipt };
}
export function assertCompanyReady(uid, data, now = Date.now()) {
  const bridge = data?.companyBridge;
  if (!UIDS.includes(uid) || data.uid !== uid || bridge?.version !== 1 || bridge.enabled !== true || !bridge.epoch ||
      !Number.isFinite(bridge.heartbeatAt) || now - bridge.heartbeatAt > 150000 || bridge.heartbeatAt > now + 30000) {
    throw new Error('公司橋接尚未就緒或已過期；請等候下一次 60 秒同步。');
  }
  if (data.online !== true || !Number.isFinite(data.lastHeartbeat) || now - data.lastHeartbeat > 300000 || data.lastHeartbeat > now + 30000) {
    throw new Error('裝置目前離線或心跳過期，不能送出公司操作。');
  }
}
export function companyRequestUpdate(uid, raw, request, serverTimestamp, now = Date.now()) {
  const data = companyView(raw);
  assertCompanyReady(uid, data, now);
  const prior = raw.companyRequest, receipt = raw.companyReceipt;
  if (prior?.id && receipt?.id !== prior.id && prior.id !== request.id) throw new Error('上一筆公司請求仍等待橋接，請勿重複送出。');
  return { companyRequest: { version: 1, epoch: data.companyBridge.epoch, id: request.id, kind: request.kind,
    payload: request.payload, createdAt: serverTimestamp(), expectedNonce: Number(data.nonce), expectedRevision: Number(data.desiredSettingsRevision) } };
}
export function companyRequestStatus(data, kind = 'command') {
  const request = data?.companyRequest, receipt = data?.companyReceipt;
  if (!data?.companyBridge || request?.kind !== kind) return null;
  if (receipt?.id !== request.id) return { state: 'waiting', title: '等待公司橋接', detail: '每 60 秒處理新請求；尚未送達執行端。' };
  if (receipt.status === 'REJECTED') return { state: 'rejected', title: '公司請求未執行', detail: `${receipt.code || 'REJECTED'}：請重新整理確認目前狀態後再操作。` };
  if (receipt.status === 'ACCEPTED' && (kind === 'command' ? data.commandHistory?.some(c => c.commandNonce === receipt.nonce) : Number(data.desiredSettingsRevision) >= receipt.revision)) return null;
  return { state: 'waiting', title: '橋接已受理，等待裝置回覆', detail: '橋接收據不是裝置 ACK，不代表任務已執行。' };
}
