import { initializeApp } from "https://www.gstatic.com/firebasejs/10.12.4/firebase-app.js";
import { attachMaintenanceUI, maintenanceViewModel } from "./game-maintenance-view.js?v=maintenance-preview-v3";
import { companyView, assertCompanyReady, companyRequestUpdate, companyRequestStatus, directOptions } from "./direct-client.js?v=20261231-preview";
import {
  collection,
  doc,
  getFirestore,
  onSnapshot,
  query,
  runTransaction,
  serverTimestamp,
  where,
} from "https://www.gstatic.com/firebasejs/10.12.4/firebase-firestore.js";

// TODO: 填入你自己的 Firebase 專案設定
const FIREBASE_CONFIG = {
  apiKey: "AIzaSyDqWHdBixVQPt4OiTi50hseInFxPtk0hf0",
  authDomain: "ww-control-a3988.firebaseapp.com",
  projectId: "ww-control-a3988",
};

const COLLECTION = "ahk_clients";
const MEDIA_DOC_SUFFIX = "__media";
const OFFLINE_THRESHOLD_MS = 5 * 60_000;
const STALE_CLIENT_RETENTION_MS = 7 * 24 * 60 * 60_000;
const STALE_CLIENT_STABILITY_MS = 10 * 60_000;
const STALE_CLEANUP_RETRY_MS = 60 * 60_000;
const ACK_TIMEOUT_MS = 30_000;
const COMMAND_HISTORY_LIMIT = 30;
const SETTINGS_SCHEMA_VERSION = 1;
const SUPPORTED_SERVERS = ["America", "Europe", "Asia", "HMT(HK,MO,TW)", "SEA"];
const MAX_REMOTE_SERVERS = SUPPORTED_SERVERS.length;
const WEB_BUILD = "pages-20261231-preview";

const app = initializeApp(FIREBASE_CONFIG);
const db = getFirestore(app);
// uid 是新舊控制文件都有、media 文件沒有的欄位，可同時相容舊 client。
const clientsQuery = query(collection(db, COLLECTION), where("uid", "!=", ""));

const pcDropdown = document.getElementById("pcDropdown");

const btnPause = document.getElementById("btnPause");
const btnRun = document.getElementById("btnRun");
const btnRestart = document.getElementById("btnRestart");
const btnStop = document.getElementById("btnStop");
const serverTargetSelect = document.getElementById("serverTargetSelect");
const btnSwitchServer = document.getElementById("btnSwitchServer");
const serverSwitchHint = document.getElementById("serverSwitchHint");
const flowServerCard = document.getElementById("flowServerCard");
const currentFlowBadge = document.getElementById("currentFlowBadge");
const currentFlowServer = document.getElementById("currentFlowServer");
const currentFlowStep = document.getElementById("currentFlowStep");
const serverSwitchNotifyStatus = document.getElementById("serverSwitchNotifyStatus");
const serverProgressCycle = document.getElementById("serverProgressCycle");
const serverProgressList = document.getElementById("serverProgressList");
const serverProgressNote = document.getElementById("serverProgressNote");
const statusMsg = document.getElementById("statusMsg");
const selectedDeviceSummary = document.getElementById("selectedDeviceSummary");
const commandStatus = document.getElementById("commandStatus");
const commandStatusTitle = document.getElementById("commandStatusTitle");
const commandStatusDetail = document.getElementById("commandStatusDetail");
const clientMeta = document.getElementById("clientMeta");
const historyBody = document.getElementById("historyBody");
const historyNote = document.getElementById("historyNote");
const latestScreenshot = document.getElementById("latestScreenshot");
const snapshotPlaceholder = document.getElementById("snapshotPlaceholder");
const snapshotMeta = document.getElementById("snapshotMeta");
const btnRefreshSnapshot = document.getElementById("btnRefreshSnapshot");
// 僅允許固定動作；裝置可縮減權限，不能透過心跳新增命令或提供輸入參數。
const rescueLabels = Object.freeze({
  snapshot: "立即截圖", analyze: "重新辨識", release: "釋放按鍵", activate: "遊戲切至前景",
  unstick: "自動脫困", teleport: "重新傳送", retry: "重試目前任務", navigate: "重取導航",
  back: "返回", next: "下一頁", abandon: "放棄挑戰", confirm: "確認",
});
// 這些動作只適用於當前辨識出的遊戲頁面，不提供任意按鍵或按住時間。
const screenActions = new Set(["back", "next", "abandon", "confirm"]);
const rescueStates = {
  normal: "進度正常", suspect: "疑似卡住", stuck: "已卡住", unknown: "尚待判斷",
  inactive: "未執行", unavailable: "無法判斷",
};
const rescueButtons = [...document.querySelectorAll("[data-rescue]")];
const rescueReceipt = document.getElementById("rescueReceipt");
const runtimeEventsBody = document.getElementById("runtimeEventsBody");
const runtimeEventsNote = document.getElementById("runtimeEventsNote");
const recordingStatusBadge = document.getElementById("recordingStatusBadge");
const recordingStatusUpdated = document.getElementById("recordingStatusUpdated");
const recordingStatusNote = document.getElementById("recordingStatusNote");


const viewTabs = [...document.querySelectorAll("[data-view]")];
const viewOverview = document.getElementById("viewOverview");
const viewDiagnostics = document.getElementById("viewDiagnostics");
const viewSettings = document.getElementById("viewSettings");
const settingsSupportBadge = document.getElementById("settingsSupportBadge");
const settingsStatus = document.getElementById("settingsStatus");
const settingsStatusTitle = document.getElementById("settingsStatusTitle");
const settingsStatusDetail = document.getElementById("settingsStatusDetail");
const settingsForm = document.getElementById("settingsForm");
const MAINTENANCE_SETTING_KEYS = ["maintenanceEnabled", "maintenanceOverrideEventId", "maintenanceDelayUntilUtc", "maintenanceSkipEventId", "maintenanceRefreshRequestId"];
const maintenanceUi = attachMaintenanceUI({ card: document.getElementById("gameMaintenanceCard"),
  settingsRoot: document.getElementById("gameMaintenanceSettings"),
  onSave: (patch, uid) => saveRemoteSettings({ preventDefault() {} }, patch, uid),
});

function renderGameMaintenance() {
  const data = selectedClientData() || {};
  const effective = readRemoteSettings(data, false);
  let writable = true;
  try { assertFirestoreControlWritable(data); } catch { writable = false; }
  maintenanceUi.update({ uid: pcDropdown.value, value: readField(data, "gameMaintenanceJson", null),
    deviceFresh: isClientOnline(data), effectiveSettings: effective, writable,
    ack: { desiredRevision: effective.desiredRevision, ackRevision: effective.lastAckRevision,
      effectiveRevision: effective.effectiveRevision, applied: readField(data, "lastSettingsAckApplied", false),
      detail: effective.lastAckDetail } });
}
const settingsServerEnabled = document.getElementById("settingsServerEnabled");
const settingsServerList = document.getElementById("settingsServerList");
const btnAddServer = document.getElementById("btnAddServer");
const settingsMaxRestartCount = document.getElementById("settingsMaxRestartCount");
const settingsDiagnosticsEnabled = document.getElementById("settingsDiagnosticsEnabled");
const settingsDiagnosticsInterval = document.getElementById("settingsDiagnosticsInterval");
const settingsDiagnosticsKeepCount = document.getElementById("settingsDiagnosticsKeepCount");

const settingsDirtyHint = document.getElementById("settingsDirtyHint");
const btnReloadSettings = document.getElementById("btnReloadSettings");
const btnSaveSettings = document.getElementById("btnSaveSettings");

let cache = new Map();
let reconcileInFlightFor = "";
let sending = false;
let sendingState = "";
let commandError = null;
let renderedScreenshotKey = "";
let selectedMediaClientId = "";
let selectedMediaSession = "";
let selectedMediaData = null;
let removedMediaAt = 0;
let stopSelectedMediaListener = null;
let stopClientListener = null;
let clientConnection = "等待裝置清單同步";
let mediaConnection = "";
let missingPreviewSince = 0, lastPreviewRepairAt = 0;
let staleCleanupSweepRunning = false;
let maintenanceNotice = "";
let activeView = ["overview", "diagnostics", "settings"].includes(location.hash.slice(1))
  ? location.hash.slice(1)
  : "overview";
let settingsDirty = false;
let settingsSaving = false;
let settingsFormClientId = "";
let settingsFormSourceKey = "";
let settingsPreferEffective = false;
let settingsError = "";

const clientLastObservedChangeAt = new Map();
const staleCleanupRetryAfter = new Map();

function toInteger(value, fallback = 0) {
  const n = Number(value);
  if (!Number.isFinite(n)) return fallback;
  return Math.trunc(n);
}

function toMillis(value) {
  if (!value) return 0;
  if (typeof value?.toMillis === "function") return value.toMillis();
  if (typeof value?.seconds === "number") {
    return value.seconds * 1000 + Math.floor(Number(value.nanoseconds || 0) / 1_000_000);
  }
  const n = Number(value);
  return Number.isFinite(n) ? n : 0;
}

function fmtTs(value) {
  const ms = toMillis(value);
  if (!ms) return "-";
  const d = new Date(ms);
  return d.toLocaleString("zh-TW", { hour12: false });
}

function fmtAge(value) {
  const ms = toMillis(value);
  if (!ms) return "-";
  const ageMs = Math.max(0, Date.now() - ms);
  const sec = Math.floor(ageMs / 1000);
  if (sec < 60) return `${sec} 秒前`;
  const min = Math.floor(sec / 60);
  if (min < 60) return `${min} 分鐘前`;
  const hr = Math.floor(min / 60);
  const remMin = min % 60;
  return `${hr} 小時 ${remMin} 分鐘前`;
}

function readField(docData, key, def = "") {
  if (!(key in docData)) return def;
  return docData[key];
}

function toBoolean(value, fallback = false) {
  if (typeof value === "boolean") return value;
  const normalized = String(value ?? "").trim().toLowerCase();
  if (["1", "true", "yes", "on"].includes(normalized)) return true;
  if (["0", "false", "no", "off"].includes(normalized)) return false;
  return fallback;
}


function normalizeStatus(v) {
  const s = String(v ?? "UNKNOWN").toUpperCase().replace(/[^A-Z]/g, "");
  if (s === "RUN" || s === "PAUSE" || s === "STOP" || s === "OFFLINE") return s;
  return "UNKNOWN";
}

function isPastStaleClientRetention(data, nowMs = Date.now()) {
  const heartbeat = toMillis(readField(data, "lastHeartbeat", 0));
  if (!heartbeat || heartbeat > nowMs) return false;
  return nowMs - heartbeat >= STALE_CLIENT_RETENTION_MS;
}

async function cleanupStaleClients() {
  if (staleCleanupSweepRunning) return;
  staleCleanupSweepRunning = true;
  let deletedCount = 0;

  try {
    const now = Date.now();
    for (const [id, data] of cache.entries()) {
      if (data.companyBridge || data.directControlVersion) continue;
      if (!isPastStaleClientRetention(data, now)) continue;

      // 網頁剛開啟時先觀察 10 分鐘。若裝置只是系統時鐘錯誤但仍持續心跳，
      // listener 會更新此時間，因而不會誤刪仍活著的裝置。
      const observedAt = clientLastObservedChangeAt.get(id) || now;
      if (now - observedAt < STALE_CLIENT_STABILITY_MS) continue;
      if ((staleCleanupRetryAfter.get(id) || 0) > now) continue;

      const clientRef = doc(db, COLLECTION, id);
      const mediaRef = doc(db, COLLECTION, `${id}${MEDIA_DOC_SUFFIX}`);
      try {
        const deleted = await runTransaction(db, async (transaction) => {
          const current = await transaction.get(clientRef);
          if (!current.exists()) return false;

          const currentData = current.data();
          if (currentData.companyBridge || currentData.directControlVersion) return false;
          if (String(readField(currentData, "uid", "")) !== id) return false;
          if (!isPastStaleClientRetention(currentData)) return false;

          transaction.delete(mediaRef);
          transaction.delete(clientRef);
          return true;
        });

        if (deleted) {
          deletedCount += 1;
          cache.delete(id);
          clientLastObservedChangeAt.delete(id);
          staleCleanupRetryAfter.delete(id);
        }
      } catch (e) {
        staleCleanupRetryAfter.set(id, Date.now() + STALE_CLEANUP_RETRY_MS);
        maintenanceNotice = `7 天離線資料清理失敗：${e?.message || String(e)}`;
        console.warn("stale client cleanup failed", id, e);
      }
    }

    if (deletedCount > 0) {
      maintenanceNotice = `已清除 ${deletedCount} 台離線超過 7 天的舊裝置資料`;
      renderClients();
    }
  } finally {
    staleCleanupSweepRunning = false;
  }
}

function normalizeCommandState(value) {
  const state = String(value ?? "").toUpperCase().replace(/[^A-Z_]/g, "");
  if (
    state === "RUN" ||
    state === "PAUSE" ||
    state === "STOP" ||
    state === "SWITCH_SERVER" ||
    state === "COMPLETE_SERVER" ||
    value === "RESCUE" ||
    state === "GAME_TAP" || state === "RESTART_UPDATE"
  ) return state;
  return "UNKNOWN";
}

function isServerTargetCommand(state) {
  return state === "SWITCH_SERVER" || state === "COMPLETE_SERVER";
}

function readServerSchedule(data) {
  const enabled = Boolean(readField(data || {}, "serverScheduleEnabled", false));
  const raw = String(readField(data || {}, "serverScheduleJson", "") || "");
  let list = [];
  if (raw) {
    try {
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        list = parsed
          .map((value) => String(value ?? "").trim())
          .filter(Boolean)
          .slice(0, 20);
      }
    } catch {
      list = [];
    }
  }

  const currentIndex = toInteger(readField(data || {}, "currentServerIndex", 0), 0);
  const currentName = String(readField(data || {}, "currentServer", "") || "").trim();
  return { enabled, list, currentIndex, currentName };
}

function readServerProgress(data, schedule = readServerSchedule(data || {})) {
  const supported = (
    toInteger(readField(data || {}, "schemaVersion", 0), 0) >= 5 &&
    toInteger(readField(data || {}, "serverProgressSchemaVersion", 0), 0) >= 1
  );
  const raw = supported
    ? String(readField(data || {}, "serverCompletedCycleJson", "") || "")
    : "";
  let completedList = [];
  if (raw) {
    try {
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        const configured = new Set(schedule.list);
        completedList = [...new Set(parsed
          .map((value) => String(value ?? "").trim())
          .filter((name) => name && configured.has(name)))];
      }
    } catch {
      completedList = [];
    }
  }
  const completed = new Set(completedList);
  const cycleKey = String(readField(data || {}, "serverCycleKey", "") || "").trim();
  const allCompleted = supported && schedule.enabled && schedule.list.length > 0 && (
    toBoolean(readField(data || {}, "serverAllCompletedToday", false)) ||
    completed.size >= schedule.list.length
  );
  return { supported, completed, completedList, cycleKey, allCompleted };
}

function formatServerCycleLabel(cycleKey) {
  const match = String(cycleKey || "").match(/^(\d{4})(\d{2})(\d{2})$/);
  if (!match) return "每日 04:00 重置";
  return `${match[1]}/${match[2]}/${match[3]} 04:00 起`;
}

function serverSwitchSourceLabel(value) {
  const source = String(value || "").toUpperCase();
  if (source === "WEB_SERVER_SWITCH") return "網頁手動切換";
  if (source === "AUTO_SCHEDULE") return "自動排程切換";
  return "伺服器切換";
}

function parseServerScheduleText(value) {
  const text = String(value || "").replaceAll("\r", "\n");
  const result = [];
  const seen = new Set();
  let token = "";
  let depth = 0;

  const pushToken = () => {
    const name = token.trim();
    token = "";
    if (!name) return;
    const key = name.toLocaleLowerCase("zh-TW");
    if (seen.has(key)) return;
    seen.add(key);
    result.push(name);
  };

  for (const char of text) {
    if (char === "(" || char === "（") {
      depth += 1;
      token += char;
      continue;
    }
    if (char === ")" || char === "）") {
      depth = Math.max(0, depth - 1);
      token += char;
      continue;
    }
    if (depth === 0 && [",", "，", ";", "；", "|", "\n"].includes(char)) {
      pushToken();
      continue;
    }
    token += char;
  }
  pushToken();
  return result;
}

function canonicalServerName(value) {
  const key = String(value || "").trim().toLocaleLowerCase("zh-TW")
    .replaceAll("（", "(").replaceAll("）", ")").replaceAll("，", ",")
    .replace(/[\s　_\-－—]/gu, "");
  if (["america", "美洲", "美服", "美洲服"].includes(key)) return "America";
  if (["europe", "歐洲", "欧洲", "歐服", "欧服", "歐洲服", "欧洲服"].includes(key)) return "Europe";
  if (["asia", "亞洲", "亚洲", "亞服", "亚服", "亞洲服", "亚洲服"].includes(key)) return "Asia";
  if (["sea", "東南亞", "东南亚", "東南亞服", "东南亚服"].includes(key)) return "SEA";
  if (["hmt", "hmt(hk,mo,tw)", "hmt(hkmotw)", "hmt(hk/mo/tw)", "港澳台", "港澳台服"].includes(key)) return "HMT(HK,MO,TW)";
  return "";
}

function canonicalServerSchedule(value) {
  const result = [];
  for (const item of parseServerScheduleText(value)) {
    const canonical = canonicalServerName(item);
    if (canonical && !result.includes(canonical)) result.push(canonical);
  }
  return result;
}

function isClientOnline(data, nowMs = Date.now()) {
  if (!data) return false;
  const status = normalizeStatus(readField(data, "status", "UNKNOWN"));
  const heartbeat = toMillis(readField(data, "lastHeartbeat", 0));
  if (data.companyBridge && (data.online !== true || data.companyBridge.enabled !== true ||
      !Number.isFinite(data.companyBridge.heartbeatAt) || nowMs - data.companyBridge.heartbeatAt > 150000)) return false;
  return (status === "RUN" || status === "PAUSE") && heartbeat > 0
    && heartbeat <= nowMs + 30000 && nowMs - heartbeat <= OFFLINE_THRESHOLD_MS;
}

function supportsRemoteRestart(data) {
  const payloadVersion = data?.payloadVersion ?? data?.runtime?.payloadVersion;
  return [data, data?.runtime].some((source) => source?.remoteRestartSupported === true &&
    typeof payloadVersion === "string" && payloadVersion.length > 0 && source.remoteRestartVersion === payloadVersion);
}

function readRemoteSettings(data, preferDesired = true) {
  const source = data || {};
  const supported = toInteger(readField(source, "remoteSettingsSchemaVersion", 0), 0) >= SETTINGS_SCHEMA_VERSION;
  const desiredRevision = Math.max(0, toInteger(readField(source, "desiredSettingsRevision", 0), 0));
  const effectiveRevision = Math.max(0, toInteger(readField(source, "effectiveSettingsRevision", 0), 0));
  const useDesired = Boolean(preferDesired && desiredRevision > effectiveRevision &&
    desiredRevision > toInteger(source.lastSettingsAckRevision, 0));

  const serverListText = useDesired
    ? readField(source, "desiredServerScheduleList", "")
    : readField(source, "effectiveServerScheduleList", "");

  return {
    supported,
    desiredRevision,
    effectiveRevision,
    sourceRevision: useDesired ? desiredRevision : effectiveRevision,
    sourceKind: useDesired ? "desired" : "effective",
    direct: source.directControlVersion === 2 ? Object.fromEntries(Object.entries(directOptions).map(([key, fallback]) =>
      [key, readField(source, (useDesired ? "desired" : "effective") + key, fallback)])) : null,
    serverScheduleEnabled: toBoolean(readField(
      source,
      useDesired ? "desiredServerScheduleEnabled" : "effectiveServerScheduleEnabled",
      false,
    )),
    serverScheduleList: canonicalServerSchedule(serverListText).slice(0, MAX_REMOTE_SERVERS),
    mailNotifyEnabled: toBoolean(readField(
      source,
      useDesired ? "desiredMailNotifyEnabled" : "effectiveMailNotifyEnabled",
      false,
    )),
    mailNotifyConfigured: source.companyBridge && readField(source, "mailNotifyConfigured", null) === null
      ? null : toBoolean(readField(source, "mailNotifyConfigured", false)),
    runtimeDiagnosticsEnabled: toBoolean(readField(
      source,
      useDesired ? "desiredRuntimeDiagnosticsEnabled" : "effectiveRuntimeDiagnosticsEnabled",
      true,
    ), true),
    runtimeDiagnosticsIntervalSec: toInteger(readField(
      source,
      useDesired ? "desiredRuntimeDiagnosticsIntervalSec" : "effectiveRuntimeDiagnosticsIntervalSec",
      60,
    ), 60),
    runtimeDiagnosticsErrorKeepCount: toInteger(readField(
      source,
      useDesired ? "desiredRuntimeDiagnosticsErrorKeepCount" : "effectiveRuntimeDiagnosticsErrorKeepCount",
      30,
    ), 30),
    maxRestartCount: toInteger(readField(
      source,
      useDesired ? "desiredMaxRestartCount" : "effectiveMaxRestartCount",
      10,
    ), 10),
    ...Object.fromEntries(MAINTENANCE_SETTING_KEYS.map((key) => [key, readField(source,
      `${useDesired ? "desired" : "effective"}${key[0].toUpperCase()}${key.slice(1)}`,
      key === "maintenanceEnabled" ? true : key === "maintenanceDelayUntilUtc" ? 0 : "")])),
    lastAckRevision: Math.max(0, toInteger(readField(source, "lastSettingsAckRevision", 0), 0)),
    lastAckResult: String(readField(source, "lastSettingsAckResult", "") || "").toUpperCase(),
    lastAckDetail: String(readField(source, "lastSettingsAckDetail", "") || ""),
    lastAckAt: toMillis(readField(source, "lastSettingsAckAt", 0)),
  };
}

function resolvedCurrentServerIndex(schedule) {
  if (schedule.currentIndex >= 1 && schedule.currentIndex <= schedule.list.length) {
    return schedule.currentIndex;
  }
  const nameIndex = schedule.currentName
    ? schedule.list.findIndex((name) => name === schedule.currentName)
    : -1;
  return nameIndex >= 0 ? nameIndex + 1 : 0;
}

function nextServerIndex(schedule) {
  if (schedule.list.length === 0) return 0;
  const currentIndex = resolvedCurrentServerIndex(schedule);
  if (currentIndex > 0) {
    return currentIndex >= schedule.list.length ? 1 : currentIndex + 1;
  }
  return 1;
}

function normalizeHistoryEntry(raw) {
  const entry = raw && typeof raw === "object" ? raw : {};
  return {
    commandId: String(entry.commandId ?? ""),
    commandNonce: Math.max(0, toInteger(entry.commandNonce, 0)),
    requestedState: normalizeCommandState(entry.requestedState),
    // 只保留歷史所需的動作名稱，避免將本輪控制憑據寫入命令歷史。
    ...(entry.requestedState === "RESCUE" && typeof entry.rescueAction === "string" &&
      Object.hasOwn(rescueLabels, entry.rescueAction) ? { rescueAction: entry.rescueAction } : {}),
    targetServerIndex: Math.max(0, toInteger(entry.targetServerIndex, 0)),
    targetServerName: String(entry.targetServerName ?? "").trim(),
    sentAt: toMillis(entry.sentAt),
    status: String(entry.status ?? "WAITING_ACK").toUpperCase(),
    ackAt: toMillis(entry.ackAt),
    ackResult: String(entry.ackResult ?? "").toUpperCase(),
    ackDetail: String(entry.ackDetail ?? ""),
    statusUpdatedAt: toMillis(entry.statusUpdatedAt),
    statusReason: String(entry.statusReason ?? ""),
  };
}

function readCommandHistory(data) {
  const raw = Array.isArray(data?.commandHistory) ? data.commandHistory : [];
  return raw
    .map(normalizeHistoryEntry)
    .filter((entry) => entry.commandNonce > 0 && entry.requestedState !== "UNKNOWN")
    .sort((a, b) => b.commandNonce - a.commandNonce)
    .slice(0, COMMAND_HISTORY_LIMIT);
}

function readRuntimeEvents(data) {
  const raw = String(readField(data, "recentEventsJson", "") || "");
  if (!raw) return [];
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed
      .map((entry) => ({
        at: toMillis(entry?.at),
        name: String(entry?.name ?? "事件"),
        detail: String(entry?.detail ?? ""),
        level: String(entry?.level ?? "INFO").toUpperCase(),
      }))
      .filter((entry) => entry.at > 0 || entry.name || entry.detail)
      .slice(-50)
      .reverse();
  } catch {
    return [];
  }
}


function deriveHistoryEntry(entry, clientData, nowMs = Date.now()) {
  const current = normalizeHistoryEntry(entry);
  const ackNonce = Math.max(0, toInteger(readField(clientData, "lastAckNonce", 0), 0));
  const ackState = normalizeCommandState(readField(clientData, "lastAckState", ""));
  const reportedAckAt = toMillis(readField(clientData, "lastAckAt", 0));
  const reportedAckResult = String(readField(clientData, "lastAckResult", "") || "").toUpperCase();
  const reportedAckDetail = String(readField(clientData, "lastAckDetail", "") || "");
  const reportedAckServerIndex = Math.max(0, toInteger(readField(clientData, "lastAckServerIndex", 0), 0));
  const reportedAckServerName = String(readField(clientData, "lastAckServerName", "") || "").trim();
  const previousStatus = current.status;
  const ackStateMatches = ackNonce === current.commandNonce && ackState === current.requestedState;
  const ackTargetMatches = !isServerTargetCommand(current.requestedState) || (
    reportedAckServerIndex === current.targetServerIndex &&
    reportedAckServerName === current.targetServerName
  );

  let nextStatus = "WAITING_ACK";
  let nextAckAt = current.ackAt;
  let nextAckResult = current.ackResult;
  let nextAckDetail = current.ackDetail;
  let nextReason = "";

  const rejectedResults = new Set([
    "INVALID_COMMAND", "STALE_COMMAND", "LAUNCHER_MISSING", "REJECTED", "ERROR",
    "NO_SERVER_CONFIG",
    "INVALID_TARGET",
    "CONFIG_CHANGED",
    "ALREADY_CURRENT",
    "BUSY",
    "CONFIG_WRITE_FAILED",
    "UNSUPPORTED_CLIENT",
    "HANDLER_ERROR",
    "NO_HANDLER",
  ]);
  const rejectedBecauseAlreadyCompleted =
    reportedAckResult === "ALREADY_COMPLETED_TODAY" &&
    current.requestedState === "SWITCH_SERVER";

  // 一旦看過這筆精確回覆，就永久保留；後續 ACK 前進不應改寫既有結果。
  if (previousStatus === "SUPERSEDED" && current.statusReason === "STOP_PRIORITY") {
    nextStatus = "SUPERSEDED";
    nextReason = "STOP_PRIORITY";
  } else if (previousStatus === "ACKED" || previousStatus === "REJECTED") {
    nextStatus = previousStatus;
    nextReason = current.statusReason || "EXACT_ACK";
  } else if (ackStateMatches && ackTargetMatches) {
    // 救援不可將遺漏或新版未識別的結果當作已套用。受理後仍須看裝置回報。
    const rescueUnconfirmed = current.requestedState === "RESCUE" && !["APPLIED", "ACCEPTED"].includes(reportedAckResult);
    nextStatus = (rescueUnconfirmed || rejectedResults.has(reportedAckResult) || rejectedBecauseAlreadyCompleted)
      ? "REJECTED"
      : "ACKED";
    nextAckAt = reportedAckAt || current.ackAt;
    nextAckResult = reportedAckResult || (rescueUnconfirmed ? "UNCONFIRMED" : "APPLIED");
    nextAckDetail = reportedAckDetail;
    nextReason = nextStatus === "REJECTED" ? nextAckResult : "EXACT_ACK";
  } else if (ackNonce > current.commandNonce) {
    nextStatus = "SUPERSEDED";
    nextReason = "ACK_NONCE_ADVANCED";
  } else if (current.sentAt > 0 && nowMs - current.sentAt >= ACK_TIMEOUT_MS) {
    nextStatus = "UNRESPONSIVE";
    if (ackNonce === current.commandNonce && ackState !== current.requestedState) {
      nextReason = "ACK_STATE_MISMATCH";
    } else if (ackStateMatches && !ackTargetMatches) {
      nextReason = "ACK_TARGET_MISMATCH";
    } else {
      nextReason = "ACK_TIMEOUT";
    }
  }

  // 裝置收件後才執行救援。只用相同會話、命令編號與類型的結果更新「待確認」。
  if (current.requestedState === "RESCUE" && nextStatus === "ACKED" && nextAckResult === "ACCEPTED" &&
      ackStateMatches && clientData.directSession && clientData.directSession === clientData.directCommandSession &&
      clientData.rescueResultNonce === current.commandNonce &&
      ["APPLIED", "UNCONFIRMED"].includes(clientData.rescueResult)) {
    nextAckResult = clientData.rescueResult;
    nextStatus = nextAckResult === "APPLIED" ? "ACKED" : "REJECTED";
    nextAckDetail = String(clientData.rescueDetail || "");
    nextReason = "RESCUE_RESULT";
  }

  const changed =
    nextStatus !== current.status ||
    nextAckAt !== current.ackAt ||
    nextAckResult !== current.ackResult ||
    nextAckDetail !== current.ackDetail ||
    nextReason !== current.statusReason;

  return {
    ...current,
    status: nextStatus,
    ackAt: nextAckAt,
    ackResult: nextAckResult,
    ackDetail: nextAckDetail,
    statusReason: nextReason,
    statusUpdatedAt: changed ? nowMs : current.statusUpdatedAt,
  };
}

function deriveCommandHistory(data, nowMs = Date.now()) {
  return readCommandHistory(data).map((entry) => deriveHistoryEntry(entry, data, nowMs));
}

function historyStatusChanged(before, after) {
  if (before.length !== after.length) return true;
  for (let i = 0; i < before.length; i += 1) {
    const a = before[i];
    const b = after[i];
    if (
      a.commandId !== b.commandId ||
      a.commandNonce !== b.commandNonce ||
      a.status !== b.status ||
      a.ackAt !== b.ackAt ||
      a.ackResult !== b.ackResult ||
      a.ackDetail !== b.ackDetail ||
      a.statusReason !== b.statusReason ||
      a.statusUpdatedAt !== b.statusUpdatedAt
    ) {
      return true;
    }
  }
  return false;
}

function selectedClientData() {
  const id = pcDropdown.value;
  if (!id || !cache.has(id)) return null;
  return cache.get(id);
}

function currentMediaData() {
  const client = selectedClientData(), id = pcDropdown.value, media = selectedMediaData;
  // 只接受同一 UID 與執行輪次的新版遊戲裁圖，拒絕歷史桌面圖及其他裝置的延遲回覆。
  if (!id || selectedMediaClientId !== id || client?.directControlVersion !== 2 || !isClientOnline(client)
      || !client.effectiveRuntimeDiagnosticsEnabled || !client.directSession || media?.clientUid !== id
      || media.docKind !== "game-window-v2" || media.gameSession !== client.directSession) return null;
  // 同輪最後一張安全圖片可以保留作參考，超時後由 tapFrame 禁止點擊。
  // 仍拒絕無時間、未來時間及非本次遊戲的圖片，不跨裝置、斷線或停用設定顯示。
  const capturedAt = Number(media.latestScreenshotAt);
  if (!Number.isSafeInteger(capturedAt) || capturedAt <= 0 || capturedAt > Date.now() + 30000) return null;
  return media;
}

function setActiveView(view, updateHash = true) {
  const nextView = ["overview", "diagnostics", "settings"].includes(view) ? view : "overview";
  activeView = nextView;
  const views = {
    overview: viewOverview,
    diagnostics: viewDiagnostics,
    settings: viewSettings,
  };

  for (const tab of viewTabs) {
    const selected = tab.dataset.view === nextView;
    tab.classList.toggle("active", selected);
    tab.setAttribute("aria-selected", selected ? "true" : "false");
    tab.tabIndex = selected ? 0 : -1;
    views[tab.dataset.view].hidden = !selected;
  }

  if (updateHash && location.hash !== `#${nextView}`) {
    history.replaceState(null, "", `#${nextView}`);
  }
  startSelectedMediaSubscription();
  renderSelectedClient();
}

// 退避依控制查詢或裝置分開保存，與當次監聽生命週期無關。切頁、重讀和
// 背景暫停都可取消計時器，但回來時仍須等到原期限。正常連線可隨時手動重讀。
const retryByTarget = new Map();
function watchServer(ref, receive, waiting) {
  const target = ref === clientsQuery ? clientsQuery : selectedMediaClientId;
  let generation = 0, retryTimer, unsubscribe, serverSince = 0;
  // 穩定期結束時可能是使用者切頁，也可能是 SDK 改用快取或監聽終止。
  // 三種情境都只在確實同步一分鐘後清除舊的重試級距。
  function endServerPeriod() {
    if (serverSince && Date.now() - serverSince >= 60000) retryByTarget.delete(target);
    serverSince = 0;
  }
  function connect() {
    const current = ++generation;
    unsubscribe = onSnapshot(ref, { includeMetadataChanges: true }, snap => {
      if (generation !== current) return;
      if (snap.metadata?.fromCache || snap.metadata?.hasPendingWrites) {
        endServerPeriod();
        waiting("等待伺服器同步");
        return;
      }
      if (!serverSince) serverSince = Date.now();
      receive(snap);
    }, error => {
      if (generation !== current) return;
      generation++;
      unsubscribe?.();
      endServerPeriod();
      const denied = ["permission-denied", "unauthenticated"].includes(error.code);
      const delay = denied ? 300 : retryByTarget.get(target)?.nextDelay || 10;
      const reason = denied ? "讀取權限不足，五分鐘後重試" :
        `連線中斷（${error.code || "讀取失敗"}），將自動重試`;
      retryByTarget.set(target, { until: Date.now() + delay * 1000, nextDelay: Math.min(80, delay * 2), reason, denied });
      retryTimer = window.setTimeout(connect, delay * 1000);
      waiting(reason, denied);
    });
  }
  const retry = retryByTarget.get(target);
  const remaining = retry ? retry.until - Date.now() : 0;
  if (remaining > 0) {
    retryTimer = window.setTimeout(connect, remaining);
    waiting(retry.reason, retry.denied);
  } else connect();
  return () => {
    generation++;
    endServerPeriod();
    window.clearTimeout(retryTimer);
    unsubscribe?.();
  };
}

function startSelectedMediaSubscription(force = false) {
  const id = pcDropdown.value;
  const client = selectedClientData();
  const valid = client?.directControlVersion === 2 && client.directSession && client.uid === id &&
    client.effectiveRuntimeDiagnosticsEnabled && isClientOnline(client);
  const changed = id !== selectedMediaClientId || client?.directSession !== selectedMediaSession;
  const visible = valid && !clientConnection && activeView === "overview" && !document.hidden;
  if (visible && !force && !changed && stopSelectedMediaListener) return;

  missingPreviewSince = 0;
  stopSelectedMediaListener?.();
  stopSelectedMediaListener = null;
  // 重讀或切頁保留同輪安全圖片，停止接收新圖時一律撤銷點擊。換輪、離線、停用則清除。
  if (!valid || changed) {
    selectedMediaClientId = valid ? id : "";
    selectedMediaSession = valid ? client.directSession : "";
    selectedMediaData = null;
    removedMediaAt = 0;
    renderedScreenshotKey = "";
  }
  mediaConnection = valid ? "等待快照同步" : "";
  renderSnapshot();
  if (!visible) return;

  // 文件刪除、授權撤回及身分不符都使既有畫面失效，同時清除裝置詳細狀態的時間。
  function revokeMedia(reason) {
    removedMediaAt = Math.max(removedMediaAt, Number(selectedMediaData?.latestScreenshotAt || 0));
    selectedMediaData = null;
    mediaConnection = reason;
    refreshMeta();
    renderSnapshot();
  }
  const ref = doc(db, COLLECTION, `${id}${MEDIA_DOC_SUFFIX}`);
  stopSelectedMediaListener = watchServer(ref, snap => {
    const next = snap.exists() ? snap.data() : null;
    const at = Number(next?.latestScreenshotAt);
    const last = Number(selectedMediaData?.latestScreenshotAt || 0);
    if (!next) return revokeMedia("等待裝置上傳新畫面");
    if (next.clientUid !== id || next.gameSession !== selectedMediaSession || next.docKind !== "game-window-v2")
      return revokeMedia("裝置或執行輪次不符，等待本輪新畫面");
    if (!Number.isSafeInteger(at) || at > Date.now() + 30000 ||
        at <= removedMediaAt || !validPreviewImage(next.latestScreenshotDataUri)) {
      mediaConnection = "等待本輪有效的遊戲畫面";
    } else if (at === last && next.latestScreenshotDataUri !== selectedMediaData.latestScreenshotDataUri) {
      // 同一時戳不能指向不同圖片，否則畫面上的舊座標可能套到另一個畫面。
      mediaConnection = "圖片時間不一致，等待新畫面";
    } else if (at >= last) {
      selectedMediaData = next;
      mediaConnection = "";
    }
    refreshMeta();
    renderSnapshot();
  }, (reason, denied) => {
    if (denied) return revokeMedia(reason);
    mediaConnection = reason;
    renderSnapshot();
  });
}

// 只有本輪 RUN 的裝置回報可以代表 LRMCAI 進度。ACK 只確認命令已收件，
// 不得拿來判定遊戲就緒或任務已重啟。舊版沒有進度欄位時維持原本顯示。
function resumeProgress(data) {
  if (data?.directControlVersion !== 2 || data.status !== "RUN" || data.desiredState !== "RUN" ||
      !data.directSession || data.directSession !== data.directCommandSession) return null;
  switch (data.lrmcResumeState) {
    case "CHECKING": return { label: "正在恢復", kind: "waiting", detail: "已收到繼續命令，正在核對 LRMCAI 狀態。" };
    case "SENT": return { label: "等待任務啟動", kind: "waiting", detail: "已送出 Ctrl+F1，正在確認 LRMCAI 是否開始執行。" };
    case "ACTIVE": return { label: "LRMCAI 已恢復", kind: "acked", detail: "已確認 LRMCAI 執行中且未暫停。" };
    case "FAILED": return { label: "未恢復執行", kind: "rejected", detail: "未能確認 LRMCAI 已繼續，請檢查最新狀態。" };
    case "UNCONFIRMED": return { label: "尚未確認恢復", kind: "rejected", detail: "未確認新的任務活動，請先檢查 LRMCAI 狀態，避免重複啟動。" };
    default: return null;
  }
}

function renderFlowServerStatus() {
  // 沿用原本的裝置訂閱與心跳時間，離線即隱藏快取的任務資料。
  const device = selectedClientData();
  const live = document.getElementById("lrmLive");
  const alertBox = document.getElementById("lrmAlert");
  const onlineNow = device && isClientOnline(device);
  // 舊主程式沒有進度欄位；新版在登入階段尚未交接給 LRMCAI 時會回傳空字串。
  live.textContent = "";
  if (onlineNow && device.directControlVersion === 2) {
    if (device.lrmProgress) live.textContent = "LRMCAI · " + device.lrmProgress + " · " + fmtTs(device.lastHeartbeat);
    else if (!Object.hasOwn(device, "lrmProgress")) live.textContent = "此裝置尚未回報 LRMCAI 進度，需主程式 5.56 以上。下次啟動會檢查更新。";
    else live.textContent = "等待主腳本交接給 LRMCAI";
  }
  live.hidden = !live.textContent;
  alertBox.textContent = onlineNow ? [device.lrmBlocked, device.lrmControl?.includes("未確認") ? device.lrmControl : ""].filter(Boolean).join(" · ") : "";
  alertBox.hidden = !alertBox.textContent;
  const data = selectedClientData();
  const verified = document.getElementById("verifiedServer");
  verified.hidden = !data?.currentServer || data.directControlVersion !== 2;
  if (!verified.hidden) {
    const ok = data.verifiedServer === data.currentServer;
    verified.dataset.confirmed = ok ? "yes" : "no";
    verified.textContent = !isClientOnline(data) ? "上次回報的排程目標" : ok ? "已驗服並交接 LRMCAI" : "排程目標，等待驗服與交接";
  }
  document.getElementById("clientVersion").textContent = data?.payloadVersion
    ? "主程式 " + data.payloadVersion : "等待裝置";
  if (!data) {
    flowServerCard.dataset.state = "idle";
    currentFlowBadge.className = "flow-server-badge";
    currentFlowBadge.textContent = "等待裝置";
    currentFlowServer.textContent = "尚未取得流程資料";
    currentFlowStep.textContent = "選擇裝置後會顯示目前步驟。";
    serverSwitchNotifyStatus.textContent = "";
    return;
  }

  const schedule = readServerSchedule(data);
  const progress = readServerProgress(data, schedule);
  const online = isClientOnline(data);
  const status = normalizeStatus(readField(data, "status", "UNKNOWN"));
  const stepName = String(readField(data, "currentStep", "") || "").trim();
  const stepDetail = String(readField(data, "currentStepDetail", "") || "").trim();
  const currentIndex = resolvedCurrentServerIndex(schedule);
  const currentMarkedComplete = Boolean(
    schedule.currentName && progress.completed.has(schedule.currentName),
  );

  const resume = resumeProgress(data);
  currentFlowBadge.className = "flow-server-badge";
  if (!online) {
    flowServerCard.dataset.state = "offline";
    currentFlowBadge.classList.add("offline");
    currentFlowBadge.textContent = "離線";
  } else if (resume && resume.kind !== "acked") {
    flowServerCard.dataset.state = "active";
    currentFlowBadge.classList.add(resume.kind === "waiting" ? "active" : "offline");
    currentFlowBadge.textContent = resume.label;
  } else if (progress.allCompleted && schedule.currentName) {
    flowServerCard.dataset.state = "complete";
    currentFlowBadge.classList.add("complete");
    currentFlowBadge.textContent = status === "PAUSE"
      ? "已暫停／今日已完成"
      : "執行中／今日已完成";
  } else if (progress.allCompleted) {
    flowServerCard.dataset.state = "complete";
    currentFlowBadge.classList.add("complete");
    currentFlowBadge.textContent = "今日全部完成";
  } else {
    flowServerCard.dataset.state = "active";
    currentFlowBadge.classList.add("active");
    currentFlowBadge.textContent = status === "PAUSE" ? "已暫停" : "執行中";
  }

  if (schedule.enabled && schedule.currentName) {
    const prefix = currentIndex > 0 ? `第 ${currentIndex} / ${schedule.list.length} 個` : "目前目標";
    currentFlowServer.textContent = `${prefix} · ${schedule.currentName}${currentMarkedComplete ? "（已標記今日完成）" : ""}`;
  } else if (progress.allCompleted) {
    currentFlowServer.textContent = "今日所有伺服器均已完成";
  } else if (schedule.enabled) {
    currentFlowServer.textContent = "正在載入伺服器目標";
  } else {
    currentFlowServer.textContent = "單伺服器模式";
  }
  currentFlowStep.textContent = stepName
    ? `目前步驟：${stepName}${stepDetail ? `｜${stepDetail}` : ""}`
    : "目前步驟尚未回報。";

  const notifyPending = progress.supported && toBoolean(readField(data, "serverSwitchNotifyPending", false));
  const pendingName = progress.supported
    ? String(readField(data, "pendingServerSwitchName", "") || "").trim()
    : "";
  const pendingIndex = progress.supported
    ? toInteger(readField(data, "pendingServerSwitchIndex", 0), 0)
    : 0;
  const lastName = progress.supported
    ? String(readField(data, "lastServerSwitchCompletedName", "") || "").trim()
    : "";
  const lastIndex = progress.supported
    ? toInteger(readField(data, "lastServerSwitchCompletedIndex", 0), 0)
    : 0;
  const lastTotal = progress.supported
    ? toInteger(readField(data, "lastServerSwitchCompletedTotal", 0), 0)
    : 0;
  const lastAt = progress.supported
    ? toMillis(readField(data, "lastServerSwitchCompletedAt", 0))
    : 0;
  const lastSource = serverSwitchSourceLabel(readField(data, "lastServerSwitchCompletedSource", ""));

  if (notifyPending) {
    serverSwitchNotifyStatus.textContent = `正在切換至 ${pendingIndex > 0 ? `${pendingIndex}. ` : ""}${pendingName || "目標伺服器"}，等待 LRMCAI 回報。`;
  } else if (lastAt > 0 && lastName) {
    serverSwitchNotifyStatus.textContent = `上次切換完成：${lastIndex}/${lastTotal} · ${lastName}｜${lastSource}｜${fmtTs(lastAt)}`;
  } else {
    serverSwitchNotifyStatus.textContent = "";
  }
}

function renderServerProgress() {
  serverProgressList.replaceChildren();
  const data = selectedClientData();
  if (!data) {
    serverProgressCycle.textContent = "每日 04:00 重置";
    serverProgressNote.textContent = "請先選擇一台電腦。";
    return;
  }

  const schedule = readServerSchedule(data);
  const progress = readServerProgress(data, schedule);
  serverProgressCycle.textContent = formatServerCycleLabel(progress.cycleKey);
  if (!schedule.enabled || schedule.list.length === 0) {
    serverProgressNote.textContent = "無設定：請先啟用伺服器排程。";
    return;
  }

  const currentIndex = resolvedCurrentServerIndex(schedule);
  const online = isClientOnline(data);
  for (let index = 1; index <= schedule.list.length; index += 1) {
    const name = schedule.list[index - 1];
    const completed = progress.completed.has(name);
    const current = index === currentIndex;
    const row = document.createElement("div");
    row.className = "server-progress-row";

    const nameEl = document.createElement("span");
    nameEl.className = "server-progress-name";
    nameEl.textContent = `${index}. ${name}`;

    const statusEl = document.createElement("span");
    statusEl.className = "server-progress-status";
    if (completed) {
      statusEl.classList.add("completed");
      statusEl.textContent = current ? "執行中／已標記完成" : "今日已完成";
    } else if (current) {
      statusEl.classList.add("current");
      statusEl.textContent = "目前流程";
    } else {
      statusEl.classList.add("pending");
      statusEl.textContent = "待執行";
    }

    const button = document.createElement("button");
    button.type = "button";
    button.className = "server-progress-action";
    button.textContent = completed ? "已完成" : "標記今日完成";
    button.disabled = completed || !progress.supported || !online || sending || Number(data.nonce || 0) > Number(data.lastAckNonce || 0);
    button.addEventListener("click", () => {
      const currentNote = current
        ? "\n目前正在執行的流程不會立刻被強制中斷；結束後今天不會再跑此伺服器。"
        : "\n今天後續排程將直接略過此伺服器。";
      if (!confirm(rescueTargetText(data) + "\n\n" + `確定將 ${index}. ${name} 標記為今天已完成？${currentNote}`)) return;
      void sendCommand("COMPLETE_SERVER", { serverIndex: index, serverName: name });
    });
    row.append(nameEl, statusEl, button);
    serverProgressList.appendChild(row);
  }

  if (!progress.supported) {
    serverProgressNote.textContent = "目前執行端版本尚未支援網頁標記完成；更新 Payload 後才會開放。";
  } else if (!online) {
    serverProgressNote.textContent = "裝置目前離線；『今天完成』屬於即時日期命令，需等裝置在線後操作。";
  } else if (progress.allCompleted) {
    serverProgressNote.textContent = "今日所有伺服器均已完成，程式不會再次啟動鋤地流程；每日 04:00 自動恢復。";
  } else {
    serverProgressNote.textContent = "標記後會寫入執行端 config.ini，今天後續排程直接略過；每日 04:00 自動恢復。";
  }
}

function renderServerSwitch() {
  const data = selectedClientData();
  const previousValue = serverTargetSelect.value;
  const schedule = readServerSchedule(data || {});
  const progress = readServerProgress(data || {}, schedule);
  serverTargetSelect.replaceChildren();

  if (!data || !schedule.enabled || schedule.list.length < 2) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = "無設定";
    serverTargetSelect.appendChild(option);
    serverSwitchHint.textContent = !data
      ? "請先選擇一台電腦。"
      : "無設定：程式必須啟用伺服器排程並至少設定 2 個伺服器。";
    return;
  }

  const currentIndex = resolvedCurrentServerIndex(schedule);
  for (let index = 1; index <= schedule.list.length; index += 1) {
    const name = schedule.list[index - 1];
    if (index === currentIndex) continue;
    if (progress.completed.has(name)) continue;
    const option = document.createElement("option");
    option.value = String(index);
    option.textContent = `${index}. ${name}`;
    serverTargetSelect.appendChild(option);
  }

  // 不使用 option:not(:disabled)：當父層 select 尚處於 disabled 時，瀏覽器可能把
  // 所有子 option 都視為 :disabled，造成找不到目標、value 變空，之後又永久鎖住選單。
  const targets = Array.from(serverTargetSelect.options)
    .filter((option) => option.value && !option.disabled);
  if (targets.length === 0) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = progress.allCompleted ? "今日全部完成" : "沒有其他待執行伺服器";
    serverTargetSelect.appendChild(option);
    serverTargetSelect.selectedIndex = option.index;
    serverSwitchHint.textContent = progress.allCompleted
      ? "今日所有伺服器均已完成；每日 04:00 自動恢復。"
      : "其他伺服器皆已標記今日完成，無可切換目標。";
    return;
  }
  const nextValue = String(nextServerIndex(schedule));
  const selected = targets.find((option) => option.value === previousValue)
    || targets.find((option) => option.value === nextValue)
    || targets[0];
  serverTargetSelect.selectedIndex = selected?.index ?? -1;
  const ordered = schedule.list.map((name, index) => `${index + 1}. ${name}`).join(" → ");
  serverSwitchHint.textContent = `設定順序：${ordered}。預設選取目前伺服器的下一個，也可指定其他目標。`;
}

// 顯示、點擊和 Firestore 交易都重新核對同一台裝置。橋接尚未收件時，唯一的請求欄位不可被覆蓋。
function pageFlow(data) {
  const status = normalizeStatus(readField(data, "status", ""));
  const bridge = data?.companyBridge;
  const pending = toInteger(data?.nonce, 0) > toInteger(data?.lastAckNonce, 0);
  const waiting = bridge && data.companyRequest?.id && data.companyRequest.id !== data.companyReceipt?.id;
  let reason = "";
  const bridgeDown = bridge && (bridge.enabled !== true || !Number.isFinite(bridge.heartbeatAt)
    || Date.now() - bridge.heartbeatAt > 150000 || bridge.heartbeatAt > Date.now() + 30000);
  if (clientConnection) {
    reason = clientConnection;
  } else if (bridgeDown) {
    reason = "控制橋接已中斷，請先恢復橋接連線。";
  } else if (!isClientOnline(data)) {
    reason = "裝置離線，請先在電腦上啟動腳本。";
  } else {
    try { assertFirestoreControlWritable(data); } catch (error) { reason = error.message; }
  }
  const ready = !reason && !waiting;
  return { reason, waiting, pending, bridgeDown,
    RUN: ready && !pending && status === "PAUSE",
    PAUSE: ready && !pending && status === "RUN",
    STOP: ready && !(pending && data.desiredState === "STOP") };
}

function setButtonsDisabled(disabled) {
  const noClient = !pcDropdown.value || !cache.has(pcDropdown.value);
  const data = selectedClientData() || {};
  const flow = pageFlow(data);
  const value = Boolean(disabled || noClient || flow.pending || flow.waiting || flow.reason);
  const schedule = readServerSchedule(selectedClientData() || {});
  const targets = Array.from(serverTargetSelect.options)
    .filter((option) => option.value && !option.disabled);
  const selectedIsTarget = targets.some((option) => option.value === serverTargetSelect.value);
  if (!selectedIsTarget && targets.length > 0) {
    serverTargetSelect.selectedIndex = targets[0].index;
  }
  const noSwitchTarget = !schedule.enabled || schedule.list.length < 2 || targets.length === 0;
  pcDropdown.disabled = Boolean(disabled || cache.size === 0 || (typeof settingsSaving !== "undefined" && settingsSaving));
  btnPause.disabled = value || !flow.PAUSE;
  btnRun.disabled = value || !flow.RUN;
  btnStop.disabled = noClient || !flow.STOP || sendingState === "STOP" || Boolean(disabled && data.companyBridge);
  const restartSupported = supportsRemoteRestart(data);
  btnRestart.disabled = value || !restartSupported || !isClientOnline(data);
  btnRestart.title = !restartSupported ? "執行端尚未回報安全重新啟動能力，請先更新 Payload"
    : !isClientOnline(data) ? "裝置離線，沒有命令接收端" : "完整關閉此裝置的鋤地流程，經正式啟動器更新後恢復；不重開 Windows";
  serverTargetSelect.disabled = Boolean(value || noSwitchTarget);
  btnSwitchServer.disabled = Boolean(value || noSwitchTarget || !serverTargetSelect.value);
}

function renderClients(refreshSelected = true) {
  const now = Date.now();
  const rows = [];
  let onlineCount = 0;

  for (const [id, data] of cache.entries()) {
    const hb = Number(readField(data, "lastHeartbeat", 0));
    const status = normalizeStatus(readField(data, "status", "UNKNOWN"));
    const online = isClientOnline(data, now);
    if (online) onlineCount += 1;

    rows.push({
      id,
      online,
      computerName: readField(data, "computerName", ""),
      displayName: readField(data, "displayName", ""),
      status,
      lastHeartbeat: hb,
      nonce: toInteger(readField(data, "nonce", 0), 0),
      lastAckNonce: toInteger(readField(data, "lastAckNonce", 0), 0),
      lastAckState: readField(data, "lastAckState", ""),
      lastAckAt: toMillis(readField(data, "lastAckAt", 0)),
      currentStep: readField(data, "currentStep", ""),
      currentStepDetail: readField(data, "currentStepDetail", ""),
      currentStepLevel: readField(data, "currentStepLevel", ""),
      currentServer: readField(data, "currentServer", ""),
      currentServerLabel: readField(data, "currentServerLabel", ""),
      currentServerIndex: toInteger(readField(data, "currentServerIndex", 0), 0),
      currentServerTotal: toInteger(readField(data, "currentServerTotal", 0), 0),
    });
  }

  rows.sort((a, b) => b.lastHeartbeat - a.lastHeartbeat);

  const keep = pcDropdown.value;
  pcDropdown.innerHTML = "";
  for (const r of rows) {
    const opt = document.createElement("option");
    opt.value = r.id;
    opt.dataset.online = String(r.online);
    const onlineTag = r.online ? "在線" : "離線";
    const labelName = r.displayName || r.computerName || r.id;
    opt.textContent = `${labelName} · ${onlineTag}`;
    pcDropdown.appendChild(opt);
  }

  if (rows.length === 0) {
    const opt = document.createElement("option");
    opt.value = "";
    opt.textContent = "無可見電腦";
    pcDropdown.appendChild(opt);
  } else if (rows.some((r) => r.id === keep)) {
    pcDropdown.value = keep;
  }

  statusMsg.textContent = clientConnection || (`可見 ${rows.length} 台，在線 ${onlineCount} 台`
    + (maintenanceNotice ? `｜${maintenanceNotice}` : ""));
  startSelectedMediaSubscription();
  if (refreshSelected || keep !== pcDropdown.value) renderSelectedClient();
  else {
    // A quiet selected device can cross the offline threshold while another
    // device updates. Keep these time-dependent summaries fresh without
    // rebuilding its diagnostics, settings or histories.
    renderDeviceSummary();
    renderFlowServerStatus();
  }
}

function renderDeviceSummary() {
  const data = selectedClientData();
  if (!data) {
    selectedDeviceSummary.textContent = "尚未選擇裝置";
    return;
  }
  const displayName = String(data.displayName || data.computerName || pcDropdown.value);
  const online = isClientOnline(data) ? "在線" : "離線";
  const status = normalizeStatus(readField(data, "status", "UNKNOWN"));
  const server = String(readField(data, "currentServerLabel", readField(data, "currentServer", "")) || "");
  const step = String(readField(data, "currentStep", "") || "");
  const resume = resumeProgress(data);
  const statusText = online === "離線" ? online : status === "PAUSE" ? "已暫停"
    : resume && resume.kind !== "acked" ? resume.label : "執行中";
  selectedDeviceSummary.textContent = `${displayName}｜${statusText}${server ? `｜${server}` : ""}${step ? `｜${step}` : ""}`;
}

function refreshMeta() {
  const id = pcDropdown.value;
  clientMeta.innerHTML = "";
  if (!id || !cache.has(id)) return;
  const d = cache.get(id);
  const media = currentMediaData() || {};
  const schedule = readServerSchedule(d);
  const progress = readServerProgress(d, schedule);
  const scheduleText = schedule.enabled && schedule.list.length > 0
    ? schedule.list.map((name, index) => `${index + 1}. ${name}`).join(" → ")
    : "無設定";
  const lines = [
    `主程式版本：${readField(d, "payloadVersion", "—")}`,
    `顯示名稱: ${readField(d, "displayName", "-")}`,
    `電腦: ${readField(d, "computerName", "-")}`,
    `狀態: ${readField(d, "status", "-")}`,
    `目前步驟: ${readField(d, "currentStep", "-")}${readField(d, "currentStepDetail", "") ? ` | ${readField(d, "currentStepDetail", "")}` : ""}`,
    `目前步驟等級: ${readField(d, "currentStepLevel", "-")}`,
    `目前伺服器: ${readField(d, "currentServerLabel", readField(d, "currentServer", "-"))}`,
    `伺服器順序: ${scheduleText}`,
    `今日循環: ${formatServerCycleLabel(progress.cycleKey)}`,
    `今日已完成: ${progress.completedList.length > 0 ? progress.completedList.join("、") : "尚無"}`,
    `最後心跳: ${fmtTs(readField(d, "lastHeartbeat", 0))}`,
    `距今: ${fmtAge(readField(d, "lastHeartbeat", 0))}`,
    `最後畫面: ${fmtTs(readField(media, "latestScreenshotAt", 0))}（${fmtAge(readField(media, "latestScreenshotAt", 0))}）`,
    `錄影狀態: ${recordingStateLabel(String(readField(d, "recordingState", "") || ""))}`,
    `最後 ACK: nonce=${readField(d, "lastAckNonce", 0)} state=${readField(d, "lastAckState", "-")} result=${readField(d, "lastAckResult", "-")} at=${fmtTs(readField(d, "lastAckAt", 0))}`,
  ];
  const ackDetail = String(readField(d, "lastAckDetail", "") || "").trim();
  if (ackDetail) lines.push(`最後 ACK 說明: ${ackDetail}`);
  for (const t of lines) {
    const li = document.createElement("li");
    li.textContent = t;
    clientMeta.appendChild(li);
  }
}

// 與交易共用同一套檢查。樣本有效期獨立於五分鐘在線門檻，不能用新心跳延長舊判斷。
function freshRescueSample(data, now = Date.now()) {
  return Number.isSafeInteger(data.rescueSampleAt) && data.rescueSampleAt <= now + 30000 &&
    now - data.rescueSampleAt <= 180000;
}

function rescueBlock(data, action) {
  if (data.directControlVersion !== 2 || data.rescueSupported !== 1)
    return "這台電腦尚未回報救援功能，請於下次啟動時更新主程式。";
  if (!data.directSession || data.uid !== pcDropdown.value || !isClientOnline(data))
    return "裝置離線或執行階段已變更。";
  if (!freshRescueSample(data))
    return "救援資料已過期或時間異常，請等待新回報。";
  if (typeof data.rescueToken !== "string" || !/^[A-Za-z0-9_-]{1,96}$/.test(data.rescueToken))
    return "等待裝置確認目前救援目標。";
  const flow = pageFlow(data);
  if (flow.reason) return flow.reason;
  if (flow.pending) return "等待上一筆命令回覆，仍可停止。";
  if (!action) return "";
  if (typeof action !== "string" || !Object.hasOwn(rescueLabels, action) || typeof data.rescueActions !== "string" ||
      !data.rescueActions.split("|").includes(action)) return "目前裝置未開放此操作。";
  if (data.status !== "RUN" && !(data.status === "PAUSE" && ["snapshot", "analyze"].includes(action)))
    return "暫停時僅可截圖或重新辨識。";
  if (action === "snapshot" && !data.effectiveRuntimeDiagnosticsEnabled) return "請先啟用診斷快照。";
  return "";
}

function rescueTargetText(data) {
  const device = [data.displayName, data.computerName].filter(Boolean);
  const server = data.verifiedServer || (data.currentServer ? data.currentServer + "（待驗服）" : "區服未回報");
  return [device.length ? [...new Set(device)].join(" / ") : data.uid, server,
    data.lrmProgress || data.currentStep || "任務未回報"].join(" · ");
}

function renderRescue() {
  const data = selectedClientData() || {};
  const supported = data.directControlVersion === 2 && data.rescueSupported === 1;
  const online = isClientOnline(data);
  const visible = supported && online;
  const reason = !data.uid ? "請先選擇裝置。" : rescueBlock(data);
  const state = document.getElementById("rescueState");
  const fresh = visible && freshRescueSample(data);
  const key = fresh && Object.hasOwn(rescueStates, data.rescueState) ? data.rescueState : "unknown";
  state.textContent = !data.uid ? "等待裝置" : !online ? "離線" : !supported ? "未支援" :
    !fresh ? "等待更新" : rescueStates[key];
  state.className = "badge " + ({ normal: "ok", suspect: "warning", stuck: "danger" }[key] || "");
  document.getElementById("rescueTarget").textContent = visible ? rescueTargetText(data) : "";
  document.getElementById("rescueModel").textContent = fresh ? data.rescueModel || "" : "";
  document.getElementById("rescueTime").textContent = visible && data.rescueSampleAt ?
    "取樣 " + fmtAge(data.rescueSampleAt) + (data.rescueProgressAt ? " · 最近進展 " + fmtAge(data.rescueProgressAt) : "") : "";
  document.getElementById("rescueActions").hidden = !supported;
  document.getElementById("rescueSnapshot").hidden = !supported;
  const available = typeof data.rescueActions === "string" ? data.rescueActions.split("|") : [];
  for (const button of rescueButtons) {
    const action = button.dataset.rescue;
    if (screenActions.has(action)) button.hidden = !fresh || data.status !== "RUN" || !available.includes(action);
    const block = reason || rescueBlock(data, action);
    button.disabled = Boolean(sending || block);
    button.title = block || "";
  }
  document.getElementById("rescueHint").textContent = reason || (sending ? "正在送出命令…" :
    rescueButtons.every(button => button.disabled) ? "目前裝置未開放救援操作。" :
    data.status === "PAUSE" ? "暫停中，僅可截圖或重新辨識。" :
    !data.effectiveRuntimeDiagnosticsEnabled ? "啟用診斷快照後才可立即截圖。" :
    available.includes("analyze") ? "畫面變了？按「重新辨識」更新可用操作。" : "");
  // 將最新一次命令與電腦端進度分開，不讓前次成功文字冒充尚在等候的回覆。
  const status = fresh ? data.rescueStatus || "" : "";
  const report = document.getElementById("rescueStatus");
  if (report.textContent !== status) report.textContent = status;
  const error = commandError?.clientId === pcDropdown.value ? commandError : null;
  const relevant = sending ? sending.rescueAction : error ? error.rescueAction :
    data.desiredState === "RESCUE" && data.directCommandSession === data.directSession;
  rescueReceipt.hidden = !relevant;
  if (relevant) {
    const receipt = commandStatusTitle.textContent + " · " + commandStatusDetail.textContent;
    if (rescueReceipt.textContent !== receipt) rescueReceipt.textContent = receipt;
    rescueReceipt.dataset.status = commandStatus.dataset.status;
  }
}

for (const button of rescueButtons) {
  button.addEventListener("click", () => {
    const data = selectedClientData();
    const action = button.dataset.rescue;
    if (!data || sending || !action || rescueBlock(data, action)) return renderRescue();
    // 查詢不改變任務。會影響輸入、焦點或路線的操作一律先展示當下目標。
    const scope = action === "abandon" ? "只會放棄辨識相符的遊戲內挑戰。無法確認時不執行。" :
      action === "confirm" ? "只會確認辨識相符的遊戲內挑戰或教學提示。無法確認時不執行。" :
      "此操作會影響目前遊戲或任務。請先確認沒有人在電腦上操作。";
    if (!["snapshot", "analyze"].includes(action) &&
        !confirm("確定要「" + rescueLabels[action] + "」？\n\n" + rescueTargetText(data) +
          "\n\n" + scope)) return;
    void sendCommand("RESCUE", { action });
  });
}

// 選點只留在瀏覽器。換裝置、換快照或命令競爭時必須重新選取。
const gameTools = document.getElementById("gameTools");
const tapPick = document.getElementById("tapPick");
const tapSend = document.getElementById("tapSend");
const tapHint = document.getElementById("tapHint");
const tapMark = document.getElementById("tapMark");
let aim = null;
let sentFrame = "";
function validPreviewImage(uri) {
  return typeof uri === "string" && uri.length <= 140000 && /^data:image\/jpeg;base64,[A-Za-z0-9+/]+=*$/.test(uri);
}

// 心跳與圖片分開送達。僅讓本輪且不早於圖片的失敗原因覆蓋圖說；
// 若心跳已確認有更新的圖，舊圖先轉唯讀，不把舊圖當成本次擷取結果。
function previewNotice(client, capturedAt) {
  if (clientConnection) return clientConnection;
  if (!client.directSession || client.directSession !== selectedMediaSession) return mediaConnection;
  const statusAt = client.previewStatusAt;
  if (Number.isSafeInteger(statusAt) && statusAt > 0 && statusAt >= capturedAt && statusAt <= Date.now() + 30000) {
    const reasons = {
      CAPTURE: "暫時無法擷取遊戲視窗", OCR: "尚未辨識出可顯示的遊戲畫面",
      PRIVACY: "隱私保護已攔截本次畫面", IMAGE: "遊戲圖片處理失敗",
      UPLOAD: "遊戲圖片上傳失敗", BUSY: "裝置忙碌中", WAITING: "等待遊戲畫面就緒",
    };
    if (Object.hasOwn(reasons, client.previewStatus))
      return [mediaConnection, reasons[client.previewStatus]].filter(Boolean).join(" · ");
  }
  if (mediaConnection) return mediaConnection;
  if (Number.isSafeInteger(client.previewLastOkAt) && client.previewLastOkAt > capturedAt &&
      client.previewLastOkAt <= Date.now() + 30000) return "等待已上傳的新畫面同步";
  return "";
}

// 只有同一輪的成功心跳能證明圖片監聽漏掉新文件。留 15 秒讓兩種快照
// 自然同步，每頁五分鐘最多補訂閱一次。舊版、背景、權限退避與已撤回的圖片不補讀。
function recoverMissingPreview() {
  const now = Date.now(), client = selectedClientData();
  const expected = client?.previewLastOkAt;
  if (!stopSelectedMediaListener || clientConnection || client?.directSession !== selectedMediaSession ||
      !Number.isSafeInteger(expected) || expected <= Math.max(removedMediaAt, selectedMediaData?.latestScreenshotAt || 0) ||
      expected > now + 30000 || expected <= lastPreviewRepairAt || retryByTarget.get(selectedMediaClientId)?.until > now) {
    missingPreviewSince = 0;
    return;
  }
  if (!missingPreviewSince) missingPreviewSince = now;
  if (now - missingPreviewSince < 15000 || now - lastPreviewRepairAt < 300000) return;
  lastPreviewRepairAt = now;
  startSelectedMediaSubscription(true);
}

function previewReadOnly(client, capturedAt) {
  // 命令回覆和新圖走不同文件。即使先收到回覆，救援前的圖片仍只能查看。
  return Boolean(previewNotice(client, capturedAt)) || Date.now() - capturedAt > 180000 ||
    (client.desiredState === "RESCUE" && client.directCommandSession === client.directSession &&
      toMillis(client.commandUpdatedAt) >= capturedAt);
}
function tapFrame(client, media) {
  if (!client || !media || client.lrmTap !== 1 || client.status !== "RUN" || !client.effectiveRuntimeDiagnosticsEnabled ||
      !pageFlow(client).PAUSE || sending || latestScreenshot.hidden) return "";
  const at = toMillis(media.latestScreenshotAt);
  if (previewReadOnly(client, at) || Date.now() - at < -30000) return "";
  return [client.uid, client.directSession, at].join(":");
}
function showTap(frame) {
  if (!frame || aim?.frame !== frame) aim = null;
  gameTools.hidden = !frame;
  tapPick.disabled = frame === sentFrame;
  latestScreenshot.classList.toggle("aiming", !!aim);
  tapPick.textContent = aim ? "取消選點" : "指定點擊位置";
  tapMark.hidden = tapSend.hidden = !aim?.point;
  tapHint.textContent = frame === sentFrame ? "已送出，等待新畫面" : aim?.point ? "請核對藍圈位置再確認" :
    aim ? "點選遊戲畫面中的按鈕" : "僅操作這張畫面，畫面改變時取消";
}
tapPick.addEventListener("click", () => {
  const frame = tapFrame(selectedClientData(), currentMediaData());
  aim = !aim && frame ? { frame } : null;
  showTap(frame);
});
latestScreenshot.addEventListener("click", (event) => {
  const media = currentMediaData();
  const frame = tapFrame(selectedClientData(), media);
  if (!frame || aim?.frame !== frame || !latestScreenshot.complete || !latestScreenshot.naturalWidth) return showTap(frame);
  const rect = latestScreenshot.getBoundingClientRect();
  const x = Math.floor(10000 * (event.clientX - rect.left) / rect.width);
  const y = Math.floor(10000 * (event.clientY - rect.top) / rect.height);
  if (![x,y].every(v => Number.isInteger(v) && v >= 0 && v < 10000)) return;
  aim.point = [toMillis(media.latestScreenshotAt), x, y].join("-");
  tapMark.style.left = x / 100 + "%";
  tapMark.style.top = y / 100 + "%";
  showTap(frame);
});
tapSend.addEventListener("click", () => {
  const frame = tapFrame(selectedClientData(), currentMediaData());
  if (!frame || frame === sentFrame || aim?.frame !== frame || !aim.point) return showTap(frame);
  const point = aim.point;
  sentFrame = frame;
  aim = null;
  showTap(frame);
  void sendCommand("GAME_TAP", { point, frame });
});

function renderSnapshot() {
  // 失效的圖片即使稍後再度出現，也不能恢復先前未送出的選點。
  const data = currentMediaData();
  if (!data) showTap("");
  gameTools.hidden = true;
  snapshotMeta.classList.remove("preview-stale");
  const client = selectedClientData();
  if (!client) {
    btnRefreshSnapshot.disabled = true;
    renderedScreenshotKey = "";
    latestScreenshot.hidden = true;
    latestScreenshot.removeAttribute("src");
    snapshotPlaceholder.hidden = false;
    snapshotPlaceholder.textContent = "請先選擇一台電腦。";
    snapshotMeta.textContent = "尚未收到快照。";
    return;
  }

  btnRefreshSnapshot.disabled = client.directControlVersion !== 2 || !isClientOnline(client) || !client.effectiveRuntimeDiagnosticsEnabled;
  if (!data) {
    renderedScreenshotKey = "";
    latestScreenshot.hidden = true;
    latestScreenshot.removeAttribute("src");
    snapshotPlaceholder.hidden = false;
    snapshotPlaceholder.textContent = client.directControlVersion !== 2 ? "裝置更新至 5.50 後才會回傳遊戲畫面。"
      : !client.effectiveRuntimeDiagnosticsEnabled ? "這台電腦已停用診斷快照。"
        : !isClientOnline(client) ? "裝置離線，已隱藏先前的畫面。" : "等待本輪遊戲畫面。登入、敏感資訊及無法驗證的畫面不會上傳。";
    snapshotMeta.textContent = previewNotice(client, 0) || "只顯示鳴潮視窗，已裁去 UID 區域。";
    return;
  }

  const dataUri = String(readField(data, "latestScreenshotDataUri", "") || "");
  const capturedAt = toMillis(readField(data, "latestScreenshotAt", 0));
  const reason = String(readField(data, "latestScreenshotReason", "") || "定時快照");
  const width = toInteger(readField(data, "latestScreenshotWidth", 0), 0);
  const height = toInteger(readField(data, "latestScreenshotHeight", 0), 0);

  const nextKey = `${pcDropdown.value}:${capturedAt}:${dataUri.length}`;
  if (renderedScreenshotKey !== nextKey) {
    latestScreenshot.src = dataUri;
    renderedScreenshotKey = nextKey;
  }
  latestScreenshot.hidden = false;
  showTap(tapFrame(client, data));
  snapshotPlaceholder.hidden = true;
  const old = previewReadOnly(client, capturedAt);
  snapshotMeta.classList.toggle("preview-stale", old);
  const caption = old ? [previewNotice(client, capturedAt), "上次畫面，僅供查看"].filter(Boolean).join(" · ") : reason;
  snapshotMeta.textContent = `${caption} · ${fmtTs(capturedAt)}（${fmtAge(capturedAt)}）${width && height ? ` · ${width}×${height}` : ""}`;
}

const LEGACY_RECORDING_STATES = new Set([
  "finalize_waiting", "finalize_accepted", "finalizing", "sync_waiting",
  "copying_segments", "segments_synced", "merging", "merge_waiting",
  "central_uploading", "complete_upload_pending", "copying_final", "copy_waiting",
  "credential_waiting", "retry_pending", "uploader_missing", "uploading", "worker_error",
]);

function isLegacyRecordingState(state) {
  return LEGACY_RECORDING_STATES.has(String(state || "").trim().toLowerCase());
}

function recordingStateLabel(state) {
  if (isLegacyRecordingState(state)) return "舊版分段狀態已停用";
  const labels = {
    starting: "準備單檔錄影",
    recording: "單檔錄影中",
    stopping: "正在正常封口",
    complete: "單一 MKV 已完成",
    recording_interrupted: "錄影非預期中斷",
    stop_forced: "強制停止，請檢查檔案",
    final_missing: "找不到有效單檔",
    legacy_retained: "舊分段已原地保留",
    start_failed: "錄影啟動失敗",
    stop_failed: "錄影停止失敗",
  };
  return labels[state] || (state ? state : "尚無資料");
}

function recordingStateClass(state, active) {
  if (isLegacyRecordingState(state)) return "idle";
  if (active || ["starting", "recording", "stopping"].includes(state)) {
    return "running";
  }
  if (state === "complete") return "success";
  if (["start_failed", "stop_failed", "stop_forced", "final_missing", "recording_interrupted"].includes(state)) {
    return "error";
  }
  if (state.includes("waiting")) return "warning";
  return "idle";
}


function renderRecordingStatus() {

  const data = selectedClientData();
  if (!data) {
    recordingStatusBadge.className = "recording-status-badge idle";
    recordingStatusBadge.textContent = "尚無資料";
    recordingStatusUpdated.textContent = "請先選擇一台電腦（點此展開）";
    recordingStatusNote.textContent = "選擇電腦後會顯示本機 MKV 錄影狀態。";
    return;
  }

  const available = Boolean(readField(data, "recordingStatusAvailable", false));
  const enabled = Boolean(readField(data, "recordingEnabled", false));
  const active = Boolean(readField(data, "recordingActive", false));
  const state = String(readField(data, "recordingState", "") || "");
  const detail = String(readField(data, "recordingStateDetail", "") || "");
  const updatedAt = toMillis(readField(data, "recordingStateUpdatedAt", 0));
  const legacyState = isLegacyRecordingState(state);

  if (!available && !state) {
    recordingStatusBadge.className = "recording-status-badge idle";
    recordingStatusBadge.textContent = enabled ? "尚未開始" : "錄影已停用";
    recordingStatusUpdated.textContent = "尚未收到任何錄影工作階段（點此展開）";
    recordingStatusNote.textContent = enabled
      ? "首次開始錄影後，這裡會持續保留最後一次成功或失敗結果。"
      : "可在啟動器設定中啟用螢幕錄影。";
    return;
  }

  if (legacyState) {
    recordingStatusBadge.className = "recording-status-badge idle";
    recordingStatusBadge.textContent = recordingStateLabel(state);
    recordingStatusUpdated.textContent = updatedAt
      ? `舊資料更新於：${fmtTs(updatedAt)}（${fmtAge(updatedAt)}）｜點此展開`
      : "舊資料時間未知｜點此展開";
    recordingStatusNote.textContent = "等待下一次單檔錄影回報。";

    return;
  }

  const stateClass = recordingStateClass(state, active);
  recordingStatusBadge.className = `recording-status-badge ${stateClass}`;
  recordingStatusBadge.textContent = recordingStateLabel(state);
  recordingStatusUpdated.textContent = updatedAt
    ? `最後更新：${fmtTs(updatedAt)}（${fmtAge(updatedAt)}）｜點此展開`
    : "狀態時間未知｜點此展開";
  recordingStatusNote.textContent = detail || (state === "complete"
    ? "單一 MKV 已在執行端指定位置完成封口。"
    : "等待執行端回報單檔錄影狀態。");

}

function runtimeLevelClass(level) {
  if (level === "ERROR") return "error";
  if (level === "WARN") return "warn";
  return "info";
}

function renderRuntimeEvents() {
  runtimeEventsBody.replaceChildren();
  const data = selectedClientData();
  if (!data) {
    runtimeEventsNote.textContent = "請先選擇一台電腦。";
    return;
  }

  const events = readRuntimeEvents(data);
  if (events.length === 0) {
    runtimeEventsNote.textContent = "尚未收到新版流程事件。";
    return;
  }
  runtimeEventsNote.textContent = `顯示最近 ${events.length} 筆，最新事件在最上方。`;

  for (const entry of events) {
    const row = document.createElement("tr");
    const timeCell = document.createElement("td");
    timeCell.dataset.label = "時間";
    timeCell.textContent = fmtTs(entry.at);
    const levelCell = document.createElement("td");
    levelCell.dataset.label = "等級";
    const badge = document.createElement("span");
    badge.className = `event-level ${runtimeLevelClass(entry.level)}`;
    badge.textContent = entry.level;
    levelCell.appendChild(badge);
    const nameCell = document.createElement("td");
    nameCell.dataset.label = "步驟／事件";
    nameCell.textContent = entry.name;
    const detailCell = document.createElement("td");
    detailCell.dataset.label = "詳細內容";
    detailCell.textContent = entry.detail || "-";
    row.append(timeCell, levelCell, nameCell, detailCell);
    runtimeEventsBody.appendChild(row);
  }
}

function historyStatusLabel(entry) {
  if (entry.requestedState === "RESCUE") {
    if (entry.status === "ACKED") return entry.ackResult === "APPLIED" ? "已執行" : "已受理，待確認";
    if (entry.status === "REJECTED") return "未執行或未確認";
  }
  if (entry.status === "SUPERSEDED" && entry.statusReason === "STOP_PRIORITY") return "由關閉腳本優先取代";
  if (entry.status === "ACKED" && entry.requestedState === "RESTART_UPDATE" && entry.ackResult === "ACCEPTED") return "已受理／排程中";
  if (entry.status === "ACKED") return "已 ACK";
  if (entry.status === "REJECTED") return "未執行";
  if (entry.status === "SUPERSEDED") return "被後續命令跨過";
  if (entry.status === "UNRESPONSIVE") return "未回應";
  return "等待 ACK";
}

function historyStatusClass(entry) {
  if (entry.requestedState === "RESCUE" && entry.status === "ACKED" && entry.ackResult !== "APPLIED") return "waiting";
  if (entry.status === "ACKED" && entry.requestedState === "RESTART_UPDATE" && entry.ackResult === "ACCEPTED") return "waiting";
  if (entry.status === "ACKED") return "acked";
  if (entry.status === "REJECTED") return "rejected";
  if (entry.status === "SUPERSEDED") return "superseded";
  if (entry.status === "UNRESPONSIVE") return "unresponsive";
  return "waiting";
}

function historyStatusDetail(entry, clientData) {
  if (entry.requestedState === "RESCUE" && entry.status === "ACKED") {
    const detail = entry.ackResult === "APPLIED" ? "請核對最新畫面與任務進度。" : "尚未確認完成，請查看救援回報。";
    return [entry.ackDetail, detail].filter(Boolean).join(" · ");
  }
  if (entry.status === "ACKED" && entry.requestedState === "RESTART_UPDATE" && entry.ackResult === "ACCEPTED") {
    return `${entry.ackDetail ? `${entry.ackDetail}；` : ""}僅表示已排程，尚未完成；需等待新心跳與版本／流程進度回報確認。`;
  }
  if (entry.status === "ACKED") {
    if (entry.ackDetail) return entry.ackDetail;
    return entry.ackAt ? `ACK：${fmtTs(entry.ackAt)}` : "已收到 nonce 與狀態完全相符的 ACK";
  }
  if (entry.status === "REJECTED") {
    const result = entry.ackResult || "REJECTED";
    return entry.ackDetail ? `${result}：${entry.ackDetail}` : result;
  }
  if (entry.status === "SUPERSEDED") {
    if (entry.statusReason === "STOP_PRIORITY") return "此命令已由關閉腳本（STOP）優先取代，不會重新排程。";
    return `ACK 已前進至 nonce=${toInteger(readField(clientData, "lastAckNonce", 0), 0)}，本筆沒有逐筆 ACK`;
  }
  if (entry.status === "UNRESPONSIVE") {
    if (entry.statusReason === "ACK_STATE_MISMATCH") {
      return `收到相同 nonce，但 ACK 狀態不是 ${entry.requestedState}`;
    }
    if (entry.statusReason === "ACK_TARGET_MISMATCH") {
      return `收到相同 nonce 與狀態，但 ACK 的伺服器目標不相符`;
    }
    return `送出超過 ${ACK_TIMEOUT_MS / 1000} 秒仍沒有對應 ACK`;
  }
  return `等待 nonce=${entry.commandNonce}、state=${entry.requestedState} 的精確 ACK`;
}

function commandHistoryLabel(entry) {
  if (entry.requestedState === "RESCUE") return rescueLabels[entry.rescueAction] || "遠端救援";
  if (entry.requestedState === "RESTART_UPDATE") return "重新啟動並更新鋤地流程";
  const target = entry.targetServerName || "未知伺服器";
  const prefix = entry.targetServerIndex > 0 ? `${entry.targetServerIndex}. ` : "";
  if (entry.requestedState === "SWITCH_SERVER") return `切換伺服器 → ${prefix}${target}`;
  if (entry.requestedState === "COMPLETE_SERVER") return `標記今日完成 → ${prefix}${target}`;
  return { RUN: "繼續", PAUSE: "暫停", STOP: "停止", GAME_TAP: "遊戲畫面點擊" }[entry.requestedState] || entry.requestedState;
}

function renderHistory() {
  historyBody.replaceChildren();
  const data = selectedClientData();
  if (!data) {
    historyNote.textContent = "請先選擇一台電腦。";
    return;
  }

  const history = deriveCommandHistory(data);
  if (history.length === 0) {
    historyNote.textContent = "這台電腦尚無新版命令紀錄。";
    return;
  }

  historyNote.textContent = `顯示最近 ${history.length} 筆；最多保留 ${COMMAND_HISTORY_LIMIT} 筆。`;
  for (const entry of history) {
    const row = document.createElement("tr");

    const sentCell = document.createElement("td");
    sentCell.dataset.label = "送出時間";
    sentCell.textContent = fmtTs(entry.sentAt);

    const stateCell = document.createElement("td");
    stateCell.dataset.label = "指令";
    stateCell.textContent = commandHistoryLabel(entry);

    const nonceCell = document.createElement("td");
    nonceCell.dataset.label = "Nonce";
    nonceCell.textContent = String(entry.commandNonce);

    const statusCell = document.createElement("td");
    statusCell.dataset.label = "狀態";
    const badge = document.createElement("span");
    badge.className = `status-badge ${historyStatusClass(entry)}`;
    badge.textContent = historyStatusLabel(entry);
    statusCell.appendChild(badge);

    const detailCell = document.createElement("td");
    detailCell.dataset.label = "說明";
    detailCell.textContent = historyStatusDetail(entry, data);

    row.append(sentCell, stateCell, nonceCell, statusCell, detailCell);
    historyBody.appendChild(row);
  }
}

function setCommandStatus(kind, title, detail) {
  commandStatus.dataset.status = kind;
  commandStatusTitle.textContent = title;
  commandStatusDetail.textContent = detail;
}

function renderCommandStatus() {
  if (sending) {
    const action = { RUN: "繼續", PAUSE: "暫停", STOP: "停止", GAME_TAP: "遊戲畫面點擊" }[sendingState] || sendingState;
    setCommandStatus("sending", "正在送出「" + action + "」…", "等待裝置回覆。");
    return;
  }

  if (commandError && commandError.clientId === pcDropdown.value) {
    if (commandError.result === "NO_SERVER_CONFIG") {
      const isCompletion = commandError.state.startsWith("標記今日完成");
      setCommandStatus(
        "rejected",
        isCompletion ? "無設定：無法標記完成" : "無設定：無法切換伺服器",
        commandError.message,
      );
      return;
    }
    if (commandError.result) {
      setCommandStatus("rejected", `未執行：${commandError.state}`, `${commandError.result}：${commandError.message}`);
      return;
    }
    setCommandStatus("error", `下發 ${commandError.state} 失敗`, commandError.message);
    return;
  }

  const data = selectedClientData();
  if (!data) {
    setCommandStatus("idle", "尚未選擇電腦", "選擇裝置後才能送出命令。");
    return;
  }

  const flow = pageFlow(data);
  if (flow.reason) {
    const stopped = normalizeStatus(data.status) === "OFFLINE" && data.lastAckState === "STOP"
      && data.lastAckResult === "APPLIED" && Number(data.nonce) > 0 && Number(data.nonce) === Number(data.lastAckNonce)
      && data.desiredState === "STOP" && !flow.bridgeDown;
    setCommandStatus("idle", stopped ? "腳本已停止" : "目前無法控制", flow.reason);
    return;
  }
  const companyStatus = companyRequestStatus(data);
  if (companyStatus) { setCommandStatus(companyStatus.state, companyStatus.title, companyStatus.detail); return; }
  const latest = deriveCommandHistory(data)[0];
  if (!latest) {
    setCommandStatus("idle", flow.RUN ? "腳本已暫停" : "腳本執行中", flow.RUN ? "按「繼續」接回原任務。" : "按「暫停」可稍後繼續。");
    return;
  }

  if (latest.requestedState === "RESCUE" && ["ACKED", "REJECTED"].includes(latest.status)) {
    setCommandStatus(historyStatusClass(latest), commandHistoryLabel(latest) + " · " + historyStatusLabel(latest),
      historyStatusDetail(latest, data));
    return;
  }
  if (latest.status === "ACKED") {
    const resume = resumeProgress(data);
    if (resume && latest.requestedState === "RUN" && latest.commandNonce === data.lastAckNonce) {
      setCommandStatus(resume.kind, resume.label, resume.detail);
      return;
    }
    const restartScheduled = latest.requestedState === "RESTART_UPDATE" && latest.ackResult === "ACCEPTED";
    // 重啟受理和新程序心跳分開顯示，不把程序上線當成已進遊戲。
    if (restartScheduled && data.directControlVersion === 2 && data.directCommandSession
        && data.directCommandSession !== data.directSession && latest.commandNonce === data.lastAckNonce) {
      setCommandStatus("acked", "重啟後已重新上線", "已收到新程序的心跳，請查看上方步驟與驗服狀態。");
      return;
    }
    setCommandStatus(
      restartScheduled ? "waiting" : "acked",
      `${restartScheduled ? "已受理／排程中" : "已 ACK"}：${commandHistoryLabel(latest)}（nonce=${latest.commandNonce}）`,
      restartScheduled ? historyStatusDetail(latest, data) : latest.ackDetail || (latest.ackAt ? `裝置回覆時間：${fmtTs(latest.ackAt)}` : "nonce 與狀態均已確認相符。"),
    );
    return;
  }

  if (latest.status === "REJECTED") {
    const noSetting = latest.ackResult === "NO_SERVER_CONFIG";
    const noSettingTitle = latest.requestedState === "COMPLETE_SERVER"
      ? "無設定：無法標記完成"
      : "無設定：無法切換伺服器";
    setCommandStatus(
      "rejected",
      noSetting
        ? noSettingTitle
        : `未執行：${commandHistoryLabel(latest)}（nonce=${latest.commandNonce}）`,
      historyStatusDetail(latest, data),
    );
    return;
  }

  if (latest.status === "SUPERSEDED") {
    setCommandStatus(
      "superseded",
      `未逐筆 ACK：${commandHistoryLabel(latest)}（nonce=${latest.commandNonce}）`,
      historyStatusDetail(latest, data),
    );
    return;
  }

  if (latest.status === "UNRESPONSIVE") {
    setCommandStatus(
      "unresponsive",
      `未回應：${commandHistoryLabel(latest)}（nonce=${latest.commandNonce}）`,
      historyStatusDetail(latest, data),
    );
    return;
  }

  const elapsed = Math.max(0, Date.now() - latest.sentAt);
  const secondsLeft = Math.max(0, Math.ceil((ACK_TIMEOUT_MS - elapsed) / 1000));
  setCommandStatus(
    "waiting",
    `已送出 ${commandHistoryLabel(latest)}（nonce=${latest.commandNonce}），等待 ACK`,
    `尚未確認成功；${secondsLeft} 秒後若仍沒有精確 ACK，會標示未回應。`,
  );
}

function settingsSourceKey(clientId, settings) {
  return `${clientId}:${settings.sourceKind}:${settings.sourceRevision}:${JSON.stringify({
    serverScheduleEnabled: settings.serverScheduleEnabled,
    serverScheduleList: settings.serverScheduleList,
    direct: settings.direct,
    mailNotifyEnabled: settings.mailNotifyEnabled,
    runtimeDiagnosticsEnabled: settings.runtimeDiagnosticsEnabled,
    runtimeDiagnosticsIntervalSec: settings.runtimeDiagnosticsIntervalSec,
    runtimeDiagnosticsErrorKeepCount: settings.runtimeDiagnosticsErrorKeepCount,
    maxRestartCount: settings.maxRestartCount,
  })}`;
}

function currentServerOrderValues() {
  return [...settingsServerList.querySelectorAll("select[data-server-name]")]
    .map((select) => select.value.trim());
}

function renderSettingsServerRows(values) {
  const list = Array.isArray(values) ? values.slice(0, MAX_REMOTE_SERVERS) : [];
  settingsServerList.replaceChildren();
  if (list.length === 0) {
    const empty = document.createElement("div");
    empty.className = "server-order-empty";
    empty.textContent = "尚未設定伺服器；請按「新增伺服器」。";
    settingsServerList.appendChild(empty);
    return;
  }

  list.forEach((name, index) => {
    const row = document.createElement("div");
    row.className = "server-order-row";

    const order = document.createElement("span");
    order.className = "server-order-index";
    order.textContent = String(index + 1);

    const input = document.createElement("select");
    input.dataset.serverName = "true";
    input.setAttribute("aria-label", `第 ${index + 1} 個伺服器名稱`);
    SUPPORTED_SERVERS.forEach((server) => input.append(new Option(server, server)));
    input.value = canonicalServerName(name) || SUPPORTED_SERVERS.find((server) => !list.includes(server)) || SUPPORTED_SERVERS[0];
    input.addEventListener("change", markSettingsDirty);

    const up = document.createElement("button");
    up.type = "button";
    up.textContent = "上移";
    up.disabled = index === 0 || settingsSaving;
    up.setAttribute("aria-label", `將 ${name || `第 ${index + 1} 項`} 上移`);
    up.addEventListener("click", () => {
      const next = currentServerOrderValues();
      [next[index - 1], next[index]] = [next[index], next[index - 1]];
      renderSettingsServerRows(next);
      markSettingsDirty();
    });

    const down = document.createElement("button");
    down.type = "button";
    down.textContent = "下移";
    down.disabled = index === list.length - 1 || settingsSaving;
    down.setAttribute("aria-label", `將 ${name || `第 ${index + 1} 項`} 下移`);
    down.addEventListener("click", () => {
      const next = currentServerOrderValues();
      [next[index], next[index + 1]] = [next[index + 1], next[index]];
      renderSettingsServerRows(next);
      markSettingsDirty();
    });

    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "remove-server";
    remove.textContent = "移除";
    remove.disabled = settingsSaving;
    remove.setAttribute("aria-label", `移除 ${name || `第 ${index + 1} 項`}`);
    remove.addEventListener("click", () => {
      const next = currentServerOrderValues();
      next.splice(index, 1);
      renderSettingsServerRows(next);
      markSettingsDirty();
    });

    row.append(order, input, up, down, remove);
    settingsServerList.appendChild(row);
  });
}

// 直連欄位按名稱對映到 payload 白名單，禁止把整個表單或裝置文件原樣寫回。
function directControl(name) {
  return document.getElementById("settings" + name);
}

function readDirectForm() {
  const result = {};
  for (const [name, fallback] of Object.entries(directOptions)) {
    const control = directControl(name);
    const value = control.value.trim();
    if (typeof fallback === "boolean") {
      result[name] = control.checked;
    } else if (typeof fallback === "number") {
      if (!/^\d+$/.test(value) || Number(value) < Number(control.min) || Number(value) > Number(control.max))
        throw new Error(control.closest("label").firstChild.textContent.trim() + " 請輸入 " + control.min + "～" + control.max + " 的整數");
      result[name] = Number(value);
    } else {
      if ((control.maxLength > 0 && value.length > control.maxLength) || /[\x00-\x1f\x7f"\\]|[a-zA-Z]:\/|:\/\/|@[\w.-]+\.[a-zA-Z]{2,}|^'|'$/.test(value))
        throw new Error("名稱不可填入檔案路徑、郵件、網址、引號或控制字元");
      result[name] = value;
    }
  }
  if (result.RecordingEnabled && result.RecordingStopMode === "lrmc_task_end" && !result.RecordingStopTask)
    throw new Error("請指定停止錄影的 LRMCAI 任務名稱");
  return result;
}

function updateRecordingInputs() {
  const simple = directControl("RecordingSimple").checked;
  const quality = directControl("RecordingQuality").value;
  directControl("RecordingQuality").disabled = !simple;
  directControl("RecordingFps").disabled = !simple;
  directControl("RecordingCrf").disabled = !simple || quality !== "custom";
  if (simple && quality !== "custom")
    directControl("RecordingCrf").value = String(({ low: 28, balanced: 23, high: 18 })[quality]);
  directControl("RecordingStopTask").disabled = directControl("RecordingStopMode").value !== "lrmc_task_end";
}

function setSettingsFormDisabled(disabled) {
  const value = Boolean(disabled);
  settingsForm.dataset.disabled = value ? "true" : "false";
  for (const control of settingsForm.querySelectorAll("input, button, select")) {
    control.disabled = value;
  }
  if (!value) {
    const data = selectedClientData();
    if (data?.directControlVersion === 2) updateRecordingInputs();
    const pending = Number(data?.desiredSettingsRevision || 0) > Math.max(Number(data?.lastSettingsAckRevision || 0), Number(data?.effectiveSettingsRevision || 0));
    btnSaveSettings.disabled = !settingsDirty || settingsSaving || pending;
    btnAddServer.disabled = currentServerOrderValues().length >= MAX_REMOTE_SERVERS || settingsSaving;
    btnReloadSettings.disabled = settingsSaving;
    for (const [index, row] of [...settingsServerList.querySelectorAll(".server-order-row")].entries()) {
      const buttons = row.querySelectorAll("button");
      if (buttons[0]) buttons[0].disabled = index === 0 || settingsSaving;
      if (buttons[1]) buttons[1].disabled = index === settingsServerList.querySelectorAll(".server-order-row").length - 1 || settingsSaving;
      if (buttons[2]) buttons[2].disabled = settingsSaving;
    }
  }
}

function setSettingsStatus(kind, title, detail) {
  settingsStatus.dataset.status = kind;
  settingsStatusTitle.textContent = title;
  settingsStatusDetail.textContent = detail;
}

function populateSettingsForm(settings, clientId) {
  settingsServerEnabled.checked = settings.serverScheduleEnabled;
  renderSettingsServerRows(settings.serverScheduleList);
  if (settings.direct) {
    for (const [key, value] of Object.entries(settings.direct)) {
      const control = directControl(key);
      if (control.type === "checkbox") control.checked = Boolean(value);
      else control.value = String(value);
    }
  }
  settingsDiagnosticsEnabled.checked = settings.runtimeDiagnosticsEnabled;
  settingsDiagnosticsInterval.value = String(settings.runtimeDiagnosticsIntervalSec || 60);
  settingsDiagnosticsKeepCount.value = String(settings.runtimeDiagnosticsErrorKeepCount || 30);
  settingsMaxRestartCount.value = String(settings.maxRestartCount || 10);
  settingsFormClientId = clientId;
  settingsFormSourceKey = settingsSourceKey(clientId, settings);
  settingsDirty = false;
  settingsError = "";
}

function markSettingsDirty() {
  if (!selectedClientData()) return;
  settingsDirty = true;
  settingsError = "";
  settingsDirtyHint.textContent = "有尚未儲存的變更";
  renderSettingsStatus();
  setSettingsFormDisabled(settingsSaving);
}

function renderSettingsStatus() {
  const data = selectedClientData();
  if (!data) {
    document.getElementById("settingsEffectiveSummary").textContent = "目前實際生效值：—";
    setSettingsStatus("idle", "尚未選擇裝置", "請先選擇一台電腦。");
    return;
  }

  const settings = readRemoteSettings(data, !settingsPreferEffective);
  const effective = readRemoteSettings(data, false);
  document.getElementById("settingsEffectiveSummary").textContent = effective.supported
    ? `目前實際生效值（revision ${effective.effectiveRevision || "—"}）：排程 ${effective.serverScheduleEnabled ? "開" : "關"}（${effective.serverScheduleList.join(" → ") || "未設定"}）｜重啟上限 ${effective.maxRestartCount}｜診斷 ${effective.runtimeDiagnosticsEnabled ? "開" : "關"}/${effective.runtimeDiagnosticsIntervalSec} 秒${effective.direct ? `｜錄影設定 ${effective.direct.RecordingEnabled ? "開" : "關"}` : ""}`
    : "目前實際生效值：裝置尚未支援回報";
  const companyStatus = companyRequestStatus(data, 'settings');
  if (companyStatus) { setSettingsStatus(companyStatus.state === 'waiting' ? 'pending' : companyStatus.state, companyStatus.title, companyStatus.detail); return; }
  if (!settings.supported) {
    setSettingsStatus("rejected", "此裝置尚不支援網頁設定", "需更新執行端 Payload；舊版裝置仍可使用總覽控制功能。");
    return;
  }
  if (settingsSaving) {
    setSettingsStatus("pending", "正在儲存設定…", "Firestore 原子交易提交中，尚未宣告成功。");
    return;
  }
  if (settingsError) {
    setSettingsStatus("error", "設定尚未儲存", settingsError);
    return;
  }
  if (settingsDirty) {
    setSettingsStatus("dirty", "有尚未儲存的變更", "按下「儲存到所選裝置」後，才會建立新的設定 revision。");
    return;
  }

  if (settings.desiredRevision <= 0) {
    setSettingsStatus("idle", "目前顯示本機設定", "尚未從網頁送出設定；第一次儲存後會顯示套用 ACK。");
    return;
  }

  if (settings.lastAckRevision === settings.desiredRevision) {
    if (settings.lastAckResult === "APPLIED") {
      setSettingsStatus("applied", `已套用 revision ${settings.desiredRevision}`, settings.lastAckDetail || `裝置回覆時間：${fmtTs(settings.lastAckAt)}`);
      return;
    }
    if (settings.lastAckResult === "SAVED_NEXT_RUN") {
      setSettingsStatus("next-run", `已儲存 revision ${settings.desiredRevision}`, settings.lastAckDetail || "伺服器設定會在下一次流程啟動時生效。");
      return;
    }
    setSettingsStatus(
      "rejected",
      `裝置未套用 revision ${settings.desiredRevision}`,
      `${settings.lastAckResult || "REJECTED"}：${settings.lastAckDetail || "裝置拒絕設定"}`,
    );
    return;
  }

  if (settings.effectiveRevision >= settings.desiredRevision) {
    setSettingsStatus("applied", `已寫入本機 revision ${settings.desiredRevision}`, "設定已持久保存；最後 ACK 顯示可能因網路中斷而延遲。");
    return;
  }

  if (isClientOnline(data)) {
    setSettingsStatus("pending", `已送出 revision ${settings.desiredRevision}，等待 ACK`, "沿用現有 10 秒輪詢；不會另外增加資料庫讀取頻率。");
  } else {
    setSettingsStatus("pending", `已儲存 revision ${settings.desiredRevision}`, "裝置目前離線；下次上線仍會套用，不會遺失。");
  }
}

function renderSettingsPage(force = false) {
  const id = pcDropdown.value;
  const data = selectedClientData();
  for (const section of settingsForm.querySelectorAll("[data-direct-options]"))
    section.hidden = data?.directControlVersion !== 2;
  if (settingsFormClientId !== id) {
    settingsForm.reset();
    settingsServerList.replaceChildren();
  }
  if (!id || !data) {
    settingsSupportBadge.className = "settings-support-badge idle";
    settingsSupportBadge.textContent = "等待裝置";
    settingsFormClientId = "";
    settingsFormSourceKey = "";
    settingsDirty = false;
    setSettingsFormDisabled(true);
    renderSettingsStatus();
    return;
  }

  const settings = readRemoteSettings(data, !settingsPreferEffective);
  if (!settings.supported) {
    settingsSupportBadge.className = "settings-support-badge unsupported";
    settingsSupportBadge.textContent = "需更新 Payload";
    setSettingsFormDisabled(true);
    renderSettingsStatus();
    return;
  }

  settingsSupportBadge.className = "settings-support-badge supported";
  settingsSupportBadge.textContent = "支援遠端設定";
  const nextSourceKey = settingsSourceKey(id, settings);
  if (force || settingsFormClientId !== id || (!settingsDirty && settingsFormSourceKey !== nextSourceKey)) {
    populateSettingsForm(settings, id);
  }


  settingsDirtyHint.textContent = settingsDirty ? "有尚未儲存的變更" : "沒有未儲存的變更";
  setSettingsFormDisabled(settingsSaving);
  renderSettingsStatus();
}

function validateSettingsForm(data) {
  const serverScheduleList = currentServerOrderValues();
  if (serverScheduleList.length > MAX_REMOTE_SERVERS) {
    throw new Error(`伺服器最多 ${MAX_REMOTE_SERVERS} 個`);
  }
  if (settingsServerEnabled.checked && serverScheduleList.length === 0) {
    throw new Error("啟用伺服器排程時，至少要設定 1 個伺服器");
  }
  const seen = new Set();
  for (const name of serverScheduleList) {
    if (!SUPPORTED_SERVERS.includes(name)) throw new Error(`不支援的伺服器：${name}`);
    const key = name;
    if (seen.has(key)) throw new Error(`伺服器名稱重複：${name}`);
    seen.add(key);
  }

  for (const control of [settingsMaxRestartCount, settingsDiagnosticsInterval, settingsDiagnosticsKeepCount]) {
    if (!/^\d+$/.test(control.value)) throw new Error("重啟次數和診斷數值都須為整數");
  }
  const maxRestartCount = toInteger(settingsMaxRestartCount.value, 0);
  const runtimeDiagnosticsIntervalSec = toInteger(settingsDiagnosticsInterval.value, 0);
  const runtimeDiagnosticsErrorKeepCount = toInteger(settingsDiagnosticsKeepCount.value, 0);
  if (maxRestartCount < 1 || maxRestartCount > 50) throw new Error("最大重啟次數必須介於 1～50");
  if (runtimeDiagnosticsIntervalSec < 60 || runtimeDiagnosticsIntervalSec > 600) {
    throw new Error("快照間隔必須介於 60～600 秒；最低 60 秒用來保護免費額度");
  }
  if (runtimeDiagnosticsErrorKeepCount < 5 || runtimeDiagnosticsErrorKeepCount > 200) {
    throw new Error("錯誤圖片保留份數必須介於 5～200");
  }

  const currentSettings = readRemoteSettings(data, false);
  // 舊橋接相容時只沿用裝置現有的寄信開關，不向直連裝置傳遞郵件欄位。
  return {
    serverScheduleEnabled: settingsServerEnabled.checked,
    serverScheduleList,
    mailNotifyEnabled: currentSettings.mailNotifyEnabled,
    direct: currentSettings.direct ? readDirectForm() : null,
    runtimeDiagnosticsEnabled: settingsDiagnosticsEnabled.checked,
    runtimeDiagnosticsIntervalSec,
    runtimeDiagnosticsErrorKeepCount,
    maxRestartCount,
  };
}

function assertFirestoreControlWritable(data) {
  if (data.companyBridge) { assertCompanyReady(data.uid, data); return; }
  const mode = String(readField(data, "selfHostedMode", "shadow") || "shadow").trim().toLowerCase();
  const writesFrozen = toBoolean(readField(data, "selfHostedWritesFrozen", false));
  if (writesFrozen || ["cutover", "primary", "disabled"].includes(mode)) {
    throw new Error(writesFrozen
      ? "控制來源正在安全切換，暫時停止送出；請稍後重新整理。"
      : "這台裝置目前不接受 Firestore 控制，請改用一般控制台。");
  }
}

async function saveRemoteSettings(event, maintenancePatch = null, expectedId = pcDropdown.value) {
  event.preventDefault();
  const id = pcDropdown.value;
  const data = selectedClientData();
  if (!id || !data) return;
  if (id !== expectedId) throw new Error("選取裝置已改變，請重新確認。");
  if (settingsSaving) throw new Error("上一筆設定仍在儲存中");
  const formSourceKey = settingsFormSourceKey;
  const preferDesired = !settingsPreferEffective;

  let values;
  try {
    values = maintenancePatch ? readRemoteSettings(data, false) : validateSettingsForm(data);
  } catch (error) {
    settingsError = error?.message || String(error);
    renderSettingsPage();
    return;
  }

  settingsSaving = true;
  pcDropdown.disabled = true;
  settingsError = "";
  renderSettingsPage();
  try {
    const ref = doc(db, COLLECTION, id);
    const updatedAt = Date.now();
    const requestId = crypto.randomUUID();
    const result = await runTransaction(db, async (transaction) => {
      const snap = await transaction.get(ref);
      if (!snap.exists()) throw new Error("選取的電腦文件不存在");
      const raw = snap.data();
      const current = companyView(raw);
      assertFirestoreControlWritable(current);
      if (maintenancePatch) {
        const model = maintenanceViewModel(readField(current, "gameMaintenanceJson", null), Date.now(), isClientOnline(current));
        if (!model.canOperate) throw new Error("裝置維護能力尚未就緒或狀態已過期。");
        if ((maintenancePatch.maintenanceSkipEventId && maintenancePatch.maintenanceSkipEventId !== model.eventId)
          || (maintenancePatch.maintenanceOverrideEventId && maintenancePatch.maintenanceOverrideEventId !== model.eventId))
          throw new Error("維護事件已變更，請重新確認。");
        values = readRemoteSettings(current, false);
      }
      if (toInteger(readField(current, "remoteSettingsSchemaVersion", 0), 0) < SETTINGS_SCHEMA_VERSION) {
        throw new Error("裝置版本尚不支援遠端設定");
      }

      const desiredRevision = Math.max(0, toInteger(readField(current, "desiredSettingsRevision", 0), 0));
      const ackRevision = Math.max(0, toInteger(readField(current, "lastSettingsAckRevision", 0), 0));
      if (desiredRevision > ackRevision && desiredRevision > toInteger(current.effectiveSettingsRevision, 0)) {
        throw new Error(`上一版設定 ${desiredRevision} 尚未收到 ACK，不能覆蓋。`);
      }

      if (pcDropdown.value !== id || (current.directControlVersion === 2 && current.uid !== id))
        throw new Error("裝置已切換，請重新確認。");
      if (!maintenancePatch && formSourceKey !== settingsSourceKey(id, readRemoteSettings(current, preferDesired)))
        throw new Error("設定已由其他控制台變更，請重新載入設定後再編輯；未覆寫新設定。");

      if (current.companyBridge) {
        const payload = { ...values, schemaVersion: SETTINGS_SCHEMA_VERSION, serverScheduleList: values.serverScheduleList.join(' | '),
          liveQualityProfile: readField(current, 'effectiveLiveQualityProfile', 'balanced'),
          ...Object.fromEntries(MAINTENANCE_SETTING_KEYS.map(key => [key, maintenancePatch && Object.hasOwn(maintenancePatch, key)
            ? maintenancePatch[key] : readField(current, `effective${key[0].toUpperCase()}${key.slice(1)}`, key === 'maintenanceEnabled' ? true : key === 'maintenanceDelayUntilUtc' ? 0 : '')])) };
        // Form metadata is not a writable setting.
        const allowed = ['schemaVersion','serverScheduleEnabled','serverScheduleList','mailNotifyEnabled','runtimeDiagnosticsEnabled',
          'runtimeDiagnosticsIntervalSec','runtimeDiagnosticsErrorKeepCount','maxRestartCount','liveQualityProfile',...MAINTENANCE_SETTING_KEYS];
        const update = companyRequestUpdate(id, raw, { id: requestId, kind: 'settings', payload: Object.fromEntries(allowed.map(k => [k, payload[k]])) }, serverTimestamp);
        transaction.update(ref, update);
        return { nextRevision: null, data: companyView({ ...raw, ...update }) };
      }

      const currentRevision = Math.max(
        0,
        desiredRevision,
        ackRevision,
        toInteger(readField(current, "effectiveSettingsRevision", 0), 0),
        toInteger(current.directSettingsCursor, 0),
      );
      const nextRevision = currentRevision + 1;
      if (nextRevision > 2147483647) throw new Error("設定版本已達上限，請檢查電腦端紀錄。");
      const update = {
        desiredSettingsSchemaVersion: SETTINGS_SCHEMA_VERSION,
        desiredSettingsRevision: nextRevision,
        desiredServerScheduleEnabled: values.serverScheduleEnabled,
        desiredServerScheduleList: values.serverScheduleList.join(" | "),
        ...(current.directControlVersion === 2 ? {
          directSettingsRevision: nextRevision,
          ...Object.fromEntries(Object.keys(directOptions).map((name) => ["desired" + name, values.direct[name]])),
        } : { desiredMailNotifyEnabled: values.mailNotifyEnabled }),
        desiredRuntimeDiagnosticsEnabled: values.runtimeDiagnosticsEnabled,
        desiredRuntimeDiagnosticsIntervalSec: values.runtimeDiagnosticsIntervalSec,
        desiredRuntimeDiagnosticsErrorKeepCount: values.runtimeDiagnosticsErrorKeepCount,
        desiredMaxRestartCount: values.maxRestartCount,
        desiredSettingsUpdatedAt: updatedAt,
        // Preserve omitted maintenance fields from the transaction's fresh document.
        ...Object.fromEntries((current.directControlVersion === 2
          ? ["maintenanceEnabled", "maintenanceRefreshRequestId"] : MAINTENANCE_SETTING_KEYS).map((key) => {
          const suffix = `${key[0].toUpperCase()}${key.slice(1)}`;
          return [`desired${suffix}`, maintenancePatch && Object.hasOwn(maintenancePatch, key)
            ? maintenancePatch[key] : readField(current, `effective${suffix}`, key === "maintenanceEnabled" ? true : key === "maintenanceDelayUntilUtc" ? 0 : "")];
        })),
        ...(current.directControlVersion === 2 ? {} : { desiredLiveQualityProfile: readField(current, "effectiveLiveQualityProfile", "balanced") }),
      };
      transaction.update(ref, update);
      return { nextRevision, data: { ...current, ...update } };
    });

    // 裝置的即時回覆可能先於交易結果，不能讓晚到的本地副本將已套用狀態蓋回等待。
    const observed = cache.get(id);
    if (!result.nextRevision || !observed || (Number(observed.lastSettingsAckRevision || 0) < result.nextRevision
        && Number(observed.desiredSettingsRevision || 0) < result.nextRevision)) cache.set(id, result.data);
    settingsSaving = false;
    settingsDirty = false;
    settingsPreferEffective = false;
    settingsFormSourceKey = "";
    renderSelectedClient();
    return { revision: result.nextRevision };
  } catch (error) {
    settingsSaving = false;
    settingsError = error?.message || String(error);
    pcDropdown.disabled = false;
    renderSettingsPage();
    if (maintenancePatch) throw error;
  }
}

function renderSelectedClient() {
  renderGameMaintenance();
  renderDeviceSummary();
  renderFlowServerStatus();
  refreshMeta();
  renderSnapshot();
  if (activeView === "diagnostics") {

    renderRecordingStatus();
    renderRuntimeEvents();
    renderHistory();
  }
  renderCommandStatus();
  renderRescue();
  renderServerProgress();
  renderServerSwitch();
  renderSettingsPage();
  setButtonsDisabled(sending);
}

async function reconcileClientHistory(id) {
  if (!id || reconcileInFlightFor) return;
  const cachedData = cache.get(id);
  if (!cachedData) return;
  if (cachedData.companyBridge || cachedData.directControlVersion) return;
  const cachedBefore = readCommandHistory(cachedData);
  if (cachedBefore.length === 0) return;
  const cachedAfter = cachedBefore.map((entry) => deriveHistoryEntry(entry, cachedData));
  if (!historyStatusChanged(cachedBefore, cachedAfter)) return;

  reconcileInFlightFor = id;

  try {
    const ref = doc(db, COLLECTION, id);
    const result = await runTransaction(db, async (transaction) => {
      const snap = await transaction.get(ref);
      if (!snap.exists()) return null;

      const data = companyView(snap.data());
      if (data.directControlVersion || data.companyBridge) return null;
      const before = readCommandHistory(data);
      if (before.length === 0) return { data, changed: false };

      const after = before.map((entry) => deriveHistoryEntry(entry, data));
      const changed = historyStatusChanged(before, after);
      if (changed) {
        transaction.update(ref, { commandHistory: after.slice(0, COMMAND_HISTORY_LIMIT) });
      }
      return {
        data: changed ? { ...data, commandHistory: after } : data,
        changed,
      };
    });

    if (result?.data) {
      cache.set(id, result.data);
      if (pcDropdown.value === id) renderSelectedClient();
    }
  } catch (e) {
    if (pcDropdown.value === id) {
      historyNote.textContent = `命令狀態同步失敗：${e.message}`;
    }
  } finally {
    reconcileInFlightFor = "";
  }
}

function startClientListener() {
  if (document.hidden) {
    stopClientListener?.();
    stopClientListener = null;
    clientConnection = "等待裝置清單同步";
    renderClients();
    return;
  }
  if (stopClientListener) return;
  stopClientListener = watchServer(clientsQuery, snap => {
    // 重連前可能漏掉刪除事件，快取轉為伺服器資料時也可能只有 metadata 改變。
    // 直接核對同次查詢已有的文件，不執行額外讀取。
    const reconnecting = Boolean(clientConnection);
    clientConnection = "";
    const observedNow = Date.now();
    const selectedIdBefore = pcDropdown.value;
    const changes = reconnecting ? snap.docs.map(doc => ({ type: "added", doc })) : snap.docChanges();
    if (reconnecting) {
      const ids = new Set(snap.docs.map(doc => doc.id));
      for (const id of cache.keys()) if (!ids.has(id)) changes.push({ type: "removed", doc: { id } });
    }
    changes.forEach((change) => {
      if (change.type === "removed") {
        cache.delete(change.doc.id);
        clientLastObservedChangeAt.delete(change.doc.id);
        staleCleanupRetryAfter.delete(change.doc.id);
      } else {
        cache.set(change.doc.id, companyView(change.doc.data()));
        clientLastObservedChangeAt.set(change.doc.id, observedNow);
      }
    });
    renderClients(reconnecting || changes.some((change) => change.doc.id === selectedIdBefore));
    void cleanupStaleClients();
    const selectedId = pcDropdown.value;
    if (selectedId) void reconcileClientHistory(selectedId);
  }, (reason, denied) => {
    if (denied) cache.clear();
    clientConnection = "裝置清單" + reason;
    renderClients();
  });
}

function commandValidationError(result, message) {
  const error = new Error(message);
  error.commandResult = result;
  return error;
}

async function sendCommand(state, payload = {}) {
  if (sending && (state !== "STOP" || sendingState === "STOP")) return;
  const id = pcDropdown.value;
  if (!id) {
    statusMsg.textContent = "請先選擇一台在線電腦";
    return;
  }

  const commandState = normalizeCommandState(state);
  if (commandState === "UNKNOWN") {
    setCommandStatus("error", "命令無效", `不支援的狀態：${state}`);
    return;
  }
  const selected = selectedClientData() || {};
  if (commandState === "RESTART_UPDATE" &&
      (!supportsRemoteRestart(selected) || !isClientOnline(selected))) {
    setCommandStatus("rejected", "無法重新啟動", "需要在線執行端明確回報安全重新啟動能力；舊版本或離線裝置不能接收此命令。");
    return;
  }
  const basic = ["RUN", "PAUSE", "STOP"].includes(commandState);
  if (basic) {
    const flow = pageFlow(selected);
    if (!flow[commandState] || (sending && selected.companyBridge)) {
      setCommandStatus("rejected", "目前無法執行", flow.reason || (flow.pending || flow.waiting || sending
        ? "請等待上一筆命令回覆。" : "腳本狀態已改變，請重新確認。"));
      return;
    }
  }

  let requestedServerIndex = 0;
  let requestedServerName = "";
  if (isServerTargetCommand(commandState)) {
    const schedule = readServerSchedule(selectedClientData() || {});
    const progress = readServerProgress(selectedClientData() || {}, schedule);
    requestedServerIndex = toInteger(payload.serverIndex, 0);
    requestedServerName = String(payload.serverName || "").trim();

    if (commandState === "COMPLETE_SERVER" && !progress.supported) {
      setCommandStatus(
        "rejected",
        "執行端版本尚未支援",
        "請先更新 Payload，等裝置重新回報後再標記今日完成。",
      );
      return;
    }

    const minimumServers = commandState === "SWITCH_SERVER" ? 2 : 1;
    if (!schedule.enabled || schedule.list.length < minimumServers) {
      setCommandStatus(
        "rejected",
        commandState === "SWITCH_SERVER" ? "無設定：無法切換伺服器" : "無設定：無法標記完成",
        commandState === "SWITCH_SERVER"
          ? "程式必須啟用伺服器排程並至少設定 2 個伺服器。"
          : "程式必須先啟用伺服器排程。",
      );
      return;
    }
    if (
      requestedServerIndex < 1 ||
      requestedServerIndex > schedule.list.length ||
      schedule.list[requestedServerIndex - 1] !== requestedServerName
    ) {
      renderServerSwitch();
      setCommandStatus("rejected", "伺服器設定已變更", "已重新載入順序，請再選擇一次。");
      return;
    }
    if (
      commandState === "SWITCH_SERVER" &&
      requestedServerIndex === schedule.currentIndex &&
      requestedServerName === schedule.currentName
    ) {
      setCommandStatus("rejected", "不需要切換", `${requestedServerIndex}. ${requestedServerName} 就是目前伺服器。`);
      return;
    }
    if (progress.completed.has(requestedServerName)) {
      if (commandState === "COMPLETE_SERVER") {
        setCommandStatus("acked", "今天原本就已完成", `${requestedServerIndex}. ${requestedServerName} 不會再次執行。`);
      } else {
        setCommandStatus("rejected", "今天已完成，禁止再次切入", `${requestedServerIndex}. ${requestedServerName} 已列入今日完成清單。`);
      }
      return;
    }
  }

  // 停止可插隊取代直連命令。舊交易的延遲回覆不得改寫新命令的狀態。
  const rescueAction = commandState === "RESCUE" ? payload.action : "";
  const flight = { rescueAction };
  sending = flight;
  sendingState = commandState === "SWITCH_SERVER"
    ? `切換伺服器 → ${requestedServerIndex}. ${requestedServerName}`
    : commandState === "COMPLETE_SERVER"
      ? `標記今日完成 → ${requestedServerIndex}. ${requestedServerName}`
      : rescueAction ? rescueLabels[rescueAction] : commandState;
  commandError = null;
  renderSelectedClient();

  try {
    const ref = doc(db, COLLECTION, id);
    const sentAt = Date.now();
    const requestId = crypto.randomUUID();
    const result = await runTransaction(db, async (transaction) => {
      const current = await transaction.get(ref);
      if (!current.exists()) throw new Error("選取的電腦文件不存在");

      const raw = current.data();
      const data = companyView(raw);
      assertFirestoreControlWritable(data);
      if (data.directControlVersion === 1 && !basic) throw commandValidationError("UNSUPPORTED_CLIENT", "裝置需更新至 5.50。");
      if (data.directControlVersion === 2) {
        if (!isClientOnline(data)) throw commandValidationError("DEVICE_OFFLINE", "裝置已離線。");
        if (!data.directSession || data.directSession !== selected.directSession || selected.uid !== id || data.uid !== id)
          throw commandValidationError("STATE_CHANGED", "裝置已重新啟動或目標已變更，請重新確認。");
      }
      if (commandState === "RESCUE") {
        // Firestore 交易可能因另一個頁面提交而重試。即使其命令已 ACK，
        // 也不可將原先的確認套到下一個序號或不同區服／執行階段。
        const block = rescueBlock(data, rescueAction);
        if (!rescueAction || block || data.rescueToken !== selected.rescueToken ||
            data.directCursor !== selected.directCursor || data.currentServer !== selected.currentServer ||
            data.verifiedServer !== selected.verifiedServer || data.status !== selected.status ||
            Date.now() - sentAt > ACK_TIMEOUT_MS || !/^\d{13}$/.test(String(sentAt)))
          throw commandValidationError("STATE_CHANGED", block || "救援目標或命令狀態已變更，請重新確認。");
      }
      if (commandState === "GAME_TAP") {
        const media = currentMediaData();
        if (!media || data.lrmTap !== 1 || !pageFlow(data).PAUSE || !data.effectiveRuntimeDiagnosticsEnabled ||
            [id, data.directSession, toMillis(media.latestScreenshotAt)].join(":") !== payload.frame ||
            !/^\d{13}-\d{1,4}-\d{1,4}$/.test(payload.point) || previewReadOnly(data, toMillis(media.latestScreenshotAt)))
          throw commandValidationError("STATE_CHANGED", "畫面已更新，請重新選點。");
      }
      if (commandState === "RESTART_UPDATE") {
        if (!supportsRemoteRestart(data)) {
          throw commandValidationError("UNSUPPORTED_CLIENT", "執行端尚未回報安全重新啟動能力，請先更新 Payload。");
        }
        if (!isClientOnline(data)) throw commandValidationError("DEVICE_OFFLINE", "裝置離線，沒有命令接收端。");
      }
      if (sending !== flight) throw commandValidationError("SUPERSEDED", "已由停止命令取代。");
      if (basic) {
        const flow = pageFlow(data);
        if (!flow[commandState]) throw commandValidationError("STATE_CHANGED", flow.reason || "狀態已變更或命令仍待回覆，請確認裝置狀態。");
      }
      if (isServerTargetCommand(commandState)) {
        const currentSchedule = readServerSchedule(data);
        const currentProgress = readServerProgress(data, currentSchedule);
        if (commandState === "COMPLETE_SERVER" && !currentProgress.supported) {
          throw commandValidationError(
            "UNSUPPORTED_CLIENT",
            "執行端尚未回報伺服器完成協定，請先更新 Payload。",
          );
        }
        const minimumServers = commandState === "SWITCH_SERVER" ? 2 : 1;
        if (!currentSchedule.enabled || currentSchedule.list.length < minimumServers) {
          throw commandValidationError(
            "NO_SERVER_CONFIG",
            commandState === "SWITCH_SERVER"
              ? "程式尚未啟用至少 2 個伺服器的排程。"
              : "程式尚未啟用伺服器排程。",
          );
        }
        if (
          requestedServerIndex < 1 ||
          requestedServerIndex > currentSchedule.list.length ||
          currentSchedule.list[requestedServerIndex - 1] !== requestedServerName
        ) {
          throw commandValidationError(
            "CONFIG_CHANGED",
            "裝置的伺服器順序已變更，請重新選擇。",
          );
        }
        if (commandState === "SWITCH_SERVER" && currentProgress.completed.has(requestedServerName)) {
          throw commandValidationError(
            "ALREADY_COMPLETED_TODAY",
            `${requestedServerIndex}. ${requestedServerName} 今天已完成，不會再次執行。`,
          );
        }
        if (
          commandState === "SWITCH_SERVER" &&
          requestedServerIndex === currentSchedule.currentIndex &&
          requestedServerName === currentSchedule.currentName
        ) {
          throw commandValidationError(
            "ALREADY_CURRENT",
            `${requestedServerIndex}. ${requestedServerName} 就是目前伺服器。`,
          );
        }
      }

      if (data.companyBridge) {
        const update = companyRequestUpdate(id, raw, { id: requestId, kind: 'command', payload: {
          command: commandState, serverIndex: requestedServerIndex, serverName: requestedServerName,
        } }, serverTimestamp);
        transaction.update(ref, update);
        return { nextNonce: null, data: companyView({ ...raw, ...update }) };
      }
      const currentNonce = Math.max(0, toInteger(readField(data, "nonce", 0), 0));
      const ackNonce = Math.max(0, toInteger(readField(data, "lastAckNonce", 0), 0));
      const pending = currentNonce > ackNonce;
      if (readField(data, "commandRequestId", "") === requestId && normalizeCommandState(readField(data, "desiredState", "")) === commandState ||
          pending && commandState === "STOP" && normalizeCommandState(readField(data, "desiredState", "")) === "STOP") {
        return { nextNonce: currentNonce, data };
      }
      if (pending && commandState !== "STOP") throw commandValidationError("COMMAND_PENDING", "上一筆命令尚未 ACK，不能覆蓋；仍可使用關閉腳本。");
      // 切回 Firebase 時，本機已處理的命令可能超過舊文件。只調高下一個序號，不合成回覆。
      const nextNonce = Math.max(currentNonce, ackNonce, toInteger(data.directCursor, 0)) + 1;
      const reconciled = deriveCommandHistory(data, sentAt).map((entry) => pending && entry.commandNonce === currentNonce
        ? { ...entry, status: "SUPERSEDED", statusUpdatedAt: sentAt, statusReason: "STOP_PRIORITY" } : entry);
      const newEntry = {
        commandId: String(nextNonce),
        commandNonce: nextNonce,
        requestedState: commandState,
        ...(rescueAction ? { rescueAction } : {}),
        targetServerIndex: requestedServerIndex,
        targetServerName: requestedServerName,
        sentAt,
        status: "WAITING_ACK",
        ackAt: 0,
        ackResult: "",
        ackDetail: "",
        statusUpdatedAt: sentAt,
        statusReason: "",
      };
      const commandHistory = [newEntry, ...reconciled]
        .filter((entry, index, all) =>
          all.findIndex((other) => other.commandNonce === entry.commandNonce) === index)
        .sort((a, b) => b.commandNonce - a.commandNonce)
        .slice(0, COMMAND_HISTORY_LIMIT);

      // nonce、desiredState 與歷史在同一筆交易提交；多個頁面同時操作時交易會重試，
      // 因而不會再產生相同 nonce。歷史內刻意使用 commandNonce/requestedState，
      // 避免 AHK REST 端的欄位 regex 誤抓巢狀資料。
      transaction.update(ref, {
        desiredState: commandState,
        ...(commandState === "GAME_TAP" ? { directTap: payload.point } : {}),
        // 時戳與 commandUpdatedAt 完全一致。執行端以本輪狀態及時間拒絕過期或重播。
        ...(rescueAction ? { directRescue: [rescueAction, data.rescueToken, sentAt].join(":") } : {}),
        nonce: nextNonce,
        // 裝置只接受同一筆交易標記的直連命令，避免重播切換前的指令。
        ...(data.directControlVersion ? { directCommandNonce: nextNonce } : {}),
        ...(data.directControlVersion === 2 ? { directCommandSession: data.directSession } : {}),
        requestedServerIndex,
        requestedServerName,
        commandUpdatedAt: sentAt,
        commandRequestId: requestId,
        commandHistory,
      });

      return {
        nextNonce,
        data: {
          ...data,
          desiredState: commandState,
          ...(data.directControlVersion === 2 ? { directCommandSession: data.directSession, directCursor: nextNonce } : {}),
          nonce: nextNonce,
          requestedServerIndex,
          requestedServerName,
          commandUpdatedAt: sentAt,
          commandRequestId: requestId,
          commandHistory,
        },
      };
    });

    if (sending !== flight) return;
    // 監聽器可能比交易的 Promise 更早收到裝置回覆，不用較舊的快照蓋掉它。
    const observed = cache.get(id);
    if (observed && observed.directSession === result.data.directSession &&
      (Number(observed.lastAckNonce || 0) <= Number(result.data.lastAckNonce || 0)
      && Number(observed.nonce || 0) < Number(result.data.nonce || 0)
      && (!result.data.companyRequest || observed.companyReceipt?.id !== result.data.companyRequest.id))) {
      cache.set(id, result.data);
    }
    sending = false;
    sendingState = "";
    commandError = null;
    renderSelectedClient();
  } catch (e) {
    if (sending !== flight) return;
    sending = false;
    sendingState = "";
    commandError = {
      clientId: id,
      rescueAction,
      state: commandState === "SWITCH_SERVER"
        ? `切換伺服器 → ${requestedServerIndex}. ${requestedServerName}`
        : commandState === "COMPLETE_SERVER"
          ? `標記今日完成 → ${requestedServerIndex}. ${requestedServerName}`
          : rescueAction ? rescueLabels[rescueAction] : commandState,
      result: e?.commandResult || "",
      message: e?.message || String(e),
    };
    renderSelectedClient();
  }
}

btnPause.addEventListener("click", () => void sendCommand("PAUSE"));
btnRun.addEventListener("click", () => void sendCommand("RUN"));
btnRestart.addEventListener("click", () => {
  if (!confirm(rescueTargetText(selectedClientData()) + "\n\n確定要完整關閉鋤地腳本／遊戲／LRMCAI，再由正式啟動器檢查更新並恢復流程？不會重新啟動 Windows。")) return;
  void sendCommand("RESTART_UPDATE");
});
btnStop.addEventListener("click", () => {
  if (!confirm(rescueTargetText(selectedClientData()) + "\n\n確定要停止這台電腦的腳本、遊戲和 LRMCAI？停止後須在電腦上重新開啟腳本。")) return;
  void sendCommand("STOP");
});
btnSwitchServer.addEventListener("click", () => {
  const schedule = readServerSchedule(selectedClientData() || {});
  if (!schedule.enabled || schedule.list.length < 2) {
    setCommandStatus(
      "rejected",
      "無設定：無法切換伺服器",
      "程式必須啟用伺服器排程並至少設定 2 個伺服器。",
    );
    return;
  }

  const serverIndex = toInteger(serverTargetSelect.value, 0);
  const serverName = schedule.list[serverIndex - 1] || "";
  if (!serverIndex || !serverName) {
    setCommandStatus("rejected", "尚未選擇伺服器", "請先選擇要跳轉的伺服器。");
    return;
  }
  if (!confirm(rescueTargetText(selectedClientData()) + "\n\n" + `確定要結束目前流程，並跳到 ${serverIndex}. ${serverName}？`)) return;
  void sendCommand("SWITCH_SERVER", { serverIndex, serverName });
});
pcDropdown.addEventListener("change", () => {
  renderedScreenshotKey = "";
  settingsDirty = false;
  settingsError = "";
  settingsPreferEffective = false;
  settingsFormClientId = "";
  settingsFormSourceKey = "";
  startSelectedMediaSubscription();
  renderSelectedClient();

  void reconcileClientHistory(pcDropdown.value);
});
btnRefreshSnapshot.addEventListener("click", () => {
  startSelectedMediaSubscription(true);
});
for (const tab of viewTabs) {
  tab.addEventListener("click", () => setActiveView(tab.dataset.view));
  tab.addEventListener("keydown", (event) => {
    const index = viewTabs.indexOf(tab);
    let nextIndex = index;
    if (event.key === "ArrowRight" || event.key === "ArrowDown") nextIndex = (index + 1) % viewTabs.length;
    else if (event.key === "ArrowLeft" || event.key === "ArrowUp") nextIndex = (index - 1 + viewTabs.length) % viewTabs.length;
    else if (event.key === "Home") nextIndex = 0;
    else if (event.key === "End") nextIndex = viewTabs.length - 1;
    else return;
    event.preventDefault();
    const nextTab = viewTabs[nextIndex];
    setActiveView(nextTab.dataset.view);
    nextTab.focus();
  });
}
window.addEventListener("hashchange", () => setActiveView(location.hash.slice(1), false));
document.addEventListener("visibilitychange", startClientListener);


settingsForm.addEventListener("submit", (event) => void saveRemoteSettings(event));
for (const control of [
  settingsServerEnabled,
  settingsMaxRestartCount,
  settingsDiagnosticsEnabled,
  settingsDiagnosticsInterval,
  settingsDiagnosticsKeepCount,
  ...Object.keys(directOptions).map(directControl),
]) {
  control.addEventListener("input", markSettingsDirty);
  control.addEventListener("change", markSettingsDirty);
}
btnAddServer.addEventListener("click", () => {
  const values = currentServerOrderValues();
  if (values.length >= MAX_REMOTE_SERVERS) {
    settingsError = `伺服器最多 ${MAX_REMOTE_SERVERS} 個`;
    renderSettingsPage();
    return;
  }
  const available = SUPPORTED_SERVERS.find((server) => !values.includes(server));
  if (!available) {
    settingsError = "五個正式伺服器都已加入";
    renderSettingsPage();
    return;
  }
  values.push(available);
  renderSettingsServerRows(values);
  markSettingsDirty();
  settingsServerList.querySelector(".server-order-row:last-child select")?.focus();
});
btnReloadSettings.addEventListener("click", () => {
  settingsPreferEffective = true;
  settingsDirty = false;
  settingsError = "";
  settingsFormSourceKey = "";
  renderSettingsPage(true);
});


document.getElementById("webBuild").textContent = `網頁版本 ${WEB_BUILD}`;
statusMsg.textContent = "正在讀取裝置…";
setActiveView(activeView, false);

startClientListener();
// 連線中斷時不會再收到快照，沿用本地計時器更新按鈕，不增加雲端讀取。
window.setInterval(() => {
  // 無新心跳時也要讓清單、標記完成、維護操作和圖片訂閱一起離線。只在跨過門檻時重繪。
  if (Array.from(pcDropdown.options).some((option) => option.value &&
      option.dataset.online !== String(isClientOnline(cache.get(option.value))))) renderClients();
  setButtonsDisabled(sending);
  renderCommandStatus();
  if (activeView === "overview" && !document.hidden) {
    recoverMissingPreview();
    renderRescue();
    renderSnapshot();
    renderDeviceSummary();
    renderFlowServerStatus();
  }
}, 1000);
window.setInterval(renderSettingsStatus, 1000);
window.setInterval(() => void cleanupStaleClients(), 60_000);
