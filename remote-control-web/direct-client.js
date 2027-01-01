// 正式控制台只使用直連裝置回報的欄位。兩代直連協定共用資料格式，
// 第二代必須與本輪執行識別相符，未配套的設定、歷史權限及原始日誌均不公開。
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
  // 只讀本輪裝置端的預覽結果，不從過往命令或圖片反推最近一次擷取是否成功。
  "previewStatus", "previewLastOkAt", "previewStatusAt",
  // 救援權限只採用本輪心跳的明確宣告；不從版本號、頂層命令或歷史推測。
  "rescueSupported", "rescueState", "rescueStatus", "rescueModel", "rescueToken", "rescueActions",
  "rescueSampleAt", "rescueProgressAt", "rescueResultNonce", "rescueResult", "rescueDetail",
  "schemaVersion", "displayName", "remoteRestartSupported", "remoteRestartVersion",
  "currentStep", "currentStepLevel", "currentStepDetail", "lrmcResumeState", "lrmProgress", "lrmBlocked", "lrmControl", "lrmTap", "currentServer", "currentServerLabel",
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
  // 保留舊文件的不可操作標記，避免被當成直連裝置或被過期清理流程刪除。
  return { uid: raw?.uid, status: "OFFLINE", companyBridge: { enabled: false } };
}

// 舊版裝置只讀。即使重讀交易時裝置從直連變為舊格式，也必須中止寫入。
export function assertCompanyReady() {
  throw new Error("舊版橋接已停用，請從電腦啟動新版程式。");
}
export function companyRequestStatus(data) {
  return data?.companyBridge ? { state: "idle", title: "舊版橋接已停用", detail: "請從電腦啟動新版程式。" } : null;
}
export const companyRequestUpdate = assertCompanyReady;
