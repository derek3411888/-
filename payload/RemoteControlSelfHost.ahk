; Self-hosted control transport for AHK v2.
; Firestore remains authoritative in shadow mode. In primary mode the same
; durable nonce/claim/ACK state machine in RemoteControlFirestore.ahk consumes
; this transport's Firestore-shaped response.

global RCSH_CFG_PATH := ""
global RCSH_SERVER_URL := ""
global RCSH_MODE := "shadow"
global RCSH_TRANSPORT := "migration"
global RCSH_EPOCH := ""
global RCSH_FIRESTORE_FALLBACK_UNTIL := 0
global RCSH_DEVICE_TOKEN := ""
global RCSH_ENROLLED := false
global RCSH_LAST_ERROR := ""
global RCSH_LAST_CONTROL_OK := 0
global RCSH_LAST_HEARTBEAT_OK := 0
global RCSH_LAST_FIRESTORE_READ_AT := 0
global RCSH_LAST_FIRESTORE_WRITE_AT := 0
global RCSH_LIVE_PID := 0
global RCSH_LIVE_URL := ""
global RCSH_LIVE_SOURCE_URL := ""
global RCSH_LIVE_STARTED_AT := 0
global RCSH_LIVE_ROUTE := "public"
global RCSH_LIVE_CANDIDATES := []
global RCSH_LIVE_CANDIDATE_INDEX := 0
global RCSH_LIVE_EXPIRES_AT := 0
global RCSH_LIVE_PROFILE := ""
global RCSH_LIVE_ENCODER := ""
global RCSH_LIVE_STATE := "idle"
global RCSH_LIVE_DETAIL := "尚無觀看者"
global RCSH_LIVE_HARDWARE_ENCODER := ""
global RCSH_LIVE_HARDWARE_ENCODER_CHECKED := false
global RCSH_PREVIEW_MARKER := "WUTHERING_RUNTIME_PREVIEW_V1"
global RCSH_HTTP_FAILURE_COUNT := 0
global RCSH_HTTP_RETRY_AFTER := 0
global RCSH_HTTP_IN_PROGRESS := false
global RCSH_LAST_ERROR_LOG_AT := 0
global RCSH_DEFAULT_SERVER_URL := "https://220.135.218.98"

RCSH_Init(cfgPath) {
    global RCSH_CFG_PATH, RCSH_SERVER_URL, RCSH_MODE, RCSH_EPOCH
    global RCSH_FIRESTORE_FALLBACK_UNTIL, RCSH_DEVICE_TOKEN, RCSH_ENROLLED
    global RCSH_DEFAULT_SERVER_URL, RCSH_TRANSPORT

    ; 直連由入口指定，必須在補設定、讀取憑證與連線註冊之前分流。
    if (RCSH_TRANSPORT = "firestore") {
        RCSH_MODE := "disabled"
        RCSH_SERVER_URL := ""
        return
    }
    RCSH_CFG_PATH := cfgPath
    RCSH_TRANSPORT := RCSH_IsSelfHostOnly(cfgPath) ? "selfhost_only" : "migration"
    RCSH_EnsureDefaults(cfgPath)
    RCSH_SERVER_URL := RCSH_NormalizeServerUrl(
        RC_IniReadSafe(cfgPath, "self_hosted", "server_url", RCSH_DEFAULT_SERVER_URL))
    RCSH_MODE := RCSH_NormalizeMode(
        RC_IniReadSafe(cfgPath, "self_hosted", "mode", "shadow"))
    RCSH_EPOCH := Trim(RC_IniReadSafe(cfgPath, "self_hosted", "epoch", ""), " `t`r`n")
    RCSH_FIRESTORE_FALLBACK_UNTIL := RC_ToIntRange(
        RC_IniReadSafe(cfgPath, "self_hosted", "firestore_fallback_until", "0"),
        0, 0, 9999999999999)

    RCSH_LoadStoredCredential(cfgPath)
    RCSH_CleanupOrphanLivePreviews()
    if (RCSH_SERVER_URL != "" && RCSH_MODE != "disabled")
        RCSH_EnsureReady()
}

RCSH_LoadStoredCredential(cfgPath) {
    global RCSH_DEVICE_TOKEN, RCSH_ENROLLED

    ; Init 可能在測試或背景 worker 生命週期內再次執行；先清除舊狀態，
    ; 避免缺少／損壞的設定誤沿用上一個 cfg 的憑證。
    RCSH_DEVICE_TOKEN := ""
    RCSH_ENROLLED := false
    protectedToken := Trim(
        RC_IniReadSafe(cfgPath, "self_hosted", "device_token_dpapi", ""), " `t`r`n")
    if (protectedToken = "")
        return false
    try {
        RCSH_DEVICE_TOKEN := RCSH_DpapiUnprotect(protectedToken)
        ; 已由同一個 Windows 使用者成功解開的既有憑證可直接拿來做
        ; Bearer 驗證，不必讓每個主流程／錄影背景工具重新呼叫 enroll。
        ; 若伺服器端憑證真的遺失或被撤銷，第一個 authenticated 401
        ; 仍會在 RCSH_HttpRequest 內把此旗標清掉，下一輪才重新註冊。
        RCSH_ENROLLED := RCSH_DEVICE_TOKEN != ""
    } catch as e {
        RCSH_DEVICE_TOKEN := ""
        RCSH_ENROLLED := false
        RC_Log("Self-hosted DPAPI token could not be opened for this Windows user: " e.Message, "WARN")
    }
    return RCSH_ENROLLED
}

RCSH_EnsureDefaults(cfgPath) {
    global RCSH_DEFAULT_SERVER_URL
    defaults := Map(
        ; 固定公網 HTTPS 是全新電腦的零設定入口。同網域直播仍由伺服器
        ; 下發內網 SRT 候選；外網電腦會自動輪替到固定公網位址。
        "server_url", RCSH_IsSelfHostOnly(cfgPath) ? "https://ww.sckang.cc" : RCSH_DEFAULT_SERVER_URL,
        "transport", "migration",
        "mode", "shadow",
        "epoch", "",
        "firestore_fallback_until", "0",
        "device_token_dpapi", "",
        "upload_limit_mbps", "8",
        "live_quality_profile", "balanced"
    )
    sentinel := "__RCSH_MISSING__"
    for key, value in defaults {
        if (RC_IniReadSafe(cfgPath, "self_hosted", key, sentinel) = sentinel) {
            try IniWrite(value, cfgPath, "self_hosted", key)
        }
    }
}

RCSH_IsSelfHostOnly(cfgPath := "") {
    global RCSH_TRANSPORT
    if (RCSH_TRANSPORT = "firestore")
        return false
    transport := cfgPath != ""
        ? RC_IniReadSafe(cfgPath, "self_hosted", "transport", "migration") : RCSH_TRANSPORT
    return StrLower(Trim(transport, " `t`r`n")) = "selfhost_only"
}

RCSH_NormalizeMode(value) {
    mode := StrLower(Trim(value, " `t`r`n"))
    return (mode = "shadow" || mode = "primary" || mode = "fallback" || mode = "disabled")
        ? mode : "shadow"
}

RCSH_NormalizeServerUrl(value) {
    url := RTrim(Trim(value, " `t`r`n"), "/")
    if (url = "")
        return ""
    if RegExMatch(url, "i)^https://[a-z0-9.-]+(?::\d+)?$")
        return url
    if RegExMatch(url, "i)^http://(?:localhost|127\.0\.0\.1)(?::\d+)?$")
        return url
    return ""
}

RCSH_ProcessDiscoveryResponse(resp) {
    global RCSH_CFG_PATH, RCSH_SERVER_URL, RCSH_MODE, RCSH_EPOCH
    global RCSH_FIRESTORE_FALLBACK_UNTIL
    ; Explicit local retirement cannot be undone by old discovery or a server
    ; fallback response. Endpoint changes require an explicit local config update.
    if (RCSH_TRANSPORT = "firestore" || RCSH_IsSelfHostOnly() || resp = "" || RCSH_CFG_PATH = "")
        return false

    discoveredUrl := RCSH_NormalizeServerUrl(RC_JsonGetString(resp, "selfHostedServerUrl"))
    discoveredModeRaw := RC_JsonGetString(resp, "selfHostedMode")
    discoveredEpoch := RC_JsonGetString(resp, "selfHostedEpoch")
    fallbackUntil := RC_JsonGetInteger(resp, "selfHostedFirestoreFallbackUntil", 0)
    if (discoveredUrl = "" || discoveredModeRaw = "")
        return false

    discoveredMode := RCSH_NormalizeMode(discoveredModeRaw)
    changed := discoveredUrl != RCSH_SERVER_URL || discoveredMode != RCSH_MODE
        || discoveredEpoch != RCSH_EPOCH || fallbackUntil != RCSH_FIRESTORE_FALLBACK_UNTIL
    RCSH_SERVER_URL := discoveredUrl
    RCSH_MODE := discoveredMode
    RCSH_EPOCH := discoveredEpoch
    RCSH_FIRESTORE_FALLBACK_UNTIL := fallbackUntil
    try IniWrite(RCSH_SERVER_URL, RCSH_CFG_PATH, "self_hosted", "server_url")
    try IniWrite(RCSH_MODE, RCSH_CFG_PATH, "self_hosted", "mode")
    try IniWrite(RCSH_EPOCH, RCSH_CFG_PATH, "self_hosted", "epoch")
    try IniWrite(RCSH_FIRESTORE_FALLBACK_UNTIL, RCSH_CFG_PATH, "self_hosted", "firestore_fallback_until")
    if (RCSH_MODE = "disabled") {
        RCSH_StopLivePreview("server disabled")
        return changed
    }
    if changed
        RC_Log("Self-hosted discovery updated: mode=" RCSH_MODE " server=" RCSH_SERVER_URL)
    RCSH_EnsureEnrolled()
    return changed
}

RCSH_IsAvailable() {
    global RCSH_SERVER_URL, RCSH_MODE
    return RCSH_SERVER_URL != "" && RCSH_MODE != "disabled"
}

RCSH_IsPrimary() {
    global RCSH_MODE
    ; Ownership remains selfhost even when its endpoint is unavailable.
    return RCSH_IsSelfHostOnly() || (RCSH_IsAvailable() && RCSH_MODE = "primary")
}

RCSH_ShouldReadFirestore(forceStartup := false) {
    global RCSH_LAST_FIRESTORE_READ_AT, RCSH_FIRESTORE_FALLBACK_UNTIL
    if RCSH_IsSelfHostOnly()
        return false
    if !RCSH_IsPrimary()
        return true
    nowMs := RC_UnixMs()
    if (RCSH_FIRESTORE_FALLBACK_UNTIL <= nowMs)
        return false
    if (forceStartup || nowMs - RCSH_LAST_FIRESTORE_READ_AT >= 900000) {
        RCSH_LAST_FIRESTORE_READ_AT := nowMs
        return true
    }
    return false
}

RCSH_ShouldWriteFirestore() {
    global RCSH_LAST_FIRESTORE_WRITE_AT, RCSH_FIRESTORE_FALLBACK_UNTIL
    if RCSH_IsSelfHostOnly()
        return false
    if !RCSH_IsPrimary()
        return true
    nowMs := RC_UnixMs()
    if (RCSH_FIRESTORE_FALLBACK_UNTIL <= nowMs)
        return false
    if (nowMs - RCSH_LAST_FIRESTORE_WRITE_AT >= 900000) {
        RCSH_LAST_FIRESTORE_WRITE_AT := nowMs
        return true
    }
    return false
}

RCSH_SelectControlResponse(firestoreResp := "") {
    if !RCSH_IsAvailable() {
        RCSH_ExpireLivePreviewIfNeeded()
        return RCSH_IsSelfHostOnly() ? "" : firestoreResp
    }
    ; A busy AHK thread can delay the 10-second timer beyond the locally cached
    ; deadline. Fetch current control first so a browser renewal extends the
    ; deadline before the fail-safe is evaluated. Only use the stale deadline
    ; when the self-hosted API cannot be reached.
    selfHostedResp := RCSH_GetControl()
    if (selfHostedResp = "")
        RCSH_ExpireLivePreviewIfNeeded()
    if RCSH_IsPrimary()
        return selfHostedResp
    ; Shadow/fallback only consume live leases and mirror status. Commands and
    ; settings stay exclusively on Firestore until the atomic cutover.
    return firestoreResp
}

RCSH_EnsureEnrolled() {
    global RCSH_DEVICE_TOKEN, RCSH_ENROLLED, RCSH_CFG_PATH
    global RC_UID, RC_DISPLAY_NAME, RC_DEVICE_ALIAS, RC_LAST_NONCE
    global RC_LAST_SETTINGS_APPLIED_REVISION
    if !RCSH_IsAvailable()
        return false
    ; 同一 Windows 使用者已成功解開的 token 先直接用於 Bearer 驗證。
    ; 真正失效時 authenticated 401 會清除此旗標，下一輪才重新 enroll。
    if (RCSH_ENROLLED && RCSH_DEVICE_TOKEN != "")
        return true
    if (RCSH_DEVICE_TOKEN = "") {
        RCSH_DEVICE_TOKEN := RCSH_RandomToken(48)
        try IniWrite(RCSH_DpapiProtect(RCSH_DEVICE_TOKEN), RCSH_CFG_PATH,
            "self_hosted", "device_token_dpapi")
        catch as e {
            RCSH_DEVICE_TOKEN := ""
            RC_Log("Self-hosted device credential could not be protected: " e.Message, "ERROR")
            return false
        }
    }
    body := "{"
    body .= '"uid":"' RC_JsonEsc(RC_UID) '",'
    body .= '"displayName":"' RC_JsonEsc(RC_DISPLAY_NAME) '",'
    body .= '"deviceAlias":"' RC_JsonEsc(RC_DEVICE_ALIAS) '",'
    body .= '"lastNonce":' RC_LAST_NONCE ","
    body .= '"settingsRevision":' RC_LAST_SETTINGS_APPLIED_REVISION ","
    body .= '"deviceToken":"' RC_JsonEsc(RCSH_DEVICE_TOKEN) '"'
    body .= "}"
    result := RCSH_HttpRequest("POST", "/api/v1/device/enroll", body, false)
    RCSH_ENROLLED := result.ok
    if !result.ok
        RCSH_SetError("enroll: " result.msg)
    return result.ok
}

RCSH_GetControl() {
    global RCSH_LAST_CONTROL_OK, RCSH_MODE, RCSH_CFG_PATH, RCSH_FIRESTORE_FALLBACK_UNTIL
    if !RCSH_EnsureReady()
        return ""
    result := RCSH_HttpRequest("GET", "/api/v1/device/control?format=firestore")
    if !result.ok {
        RCSH_SetError("control: " result.msg)
        return ""
    }
    RCSH_LAST_CONTROL_OK := RC_UnixMs()
    if RCSH_IsSelfHostOnly() {
        ; Never execute shadow copies of commands before the server's atomic
        ; cutover. Keep local journals/PAUSE and retry; do not consult Firebase.
        if (RC_JsonGetString(result.body, "selfHostedMode") != "primary") {
            RCSH_SetError("control: awaiting self-hosted primary cutover")
            return ""
        }
        RCSH_HandleLiveControl(result.body)
        return result.body
    }
    ; primary 模式已停止 Firestore 輪詢後，API 仍必須能把網址從舊 DDNS
    ; 遷移到固定 IP。此欄位與 Firestore discovery 使用同一格式及驗證。
    RCSH_ProcessDiscoveryResponse(result.body)
    ; 模式切換也由自架 API 自己回報。如此在 7 天緊急期結束、Firestore
    ; 輪詢完全停止後，主機端仍可把裝置切回 fallback，不會失去救援入口。
    serverModeRaw := RC_JsonGetString(result.body, "selfHostedMode")
    if (serverModeRaw != "") {
        serverMode := RCSH_NormalizeMode(serverModeRaw)
        if (serverMode != RCSH_MODE) {
            RCSH_MODE := serverMode
            try IniWrite(RCSH_MODE, RCSH_CFG_PATH, "self_hosted", "mode")
            RC_Log("Self-hosted API changed migration mode to " RCSH_MODE, "WARN")
        }
    }
    fallbackUntil := RC_JsonGetInteger(result.body, "selfHostedFirestoreFallbackUntil", 0)
    if (fallbackUntil != RCSH_FIRESTORE_FALLBACK_UNTIL) {
        RCSH_FIRESTORE_FALLBACK_UNTIL := fallbackUntil
        try IniWrite(fallbackUntil, RCSH_CFG_PATH, "self_hosted", "firestore_fallback_until")
    }
    RCSH_HandleLiveControl(result.body)
    return result.body
}

RCSH_EnsureReady() {
    global RCSH_ENROLLED
    if !RCSH_IsAvailable()
        return false
    if RCSH_ENROLLED
        return true
    return RCSH_EnsureEnrolled()
}

RCSH_SendCommandAckHttp(ack) {
    if !RCSH_EnsureReady()
        return {ok: false, status: 0, body: "", msg: "self-hosted enrollment unavailable"}
    body := "{"
    body .= '"nonce":' ack.nonce ","
    body .= '"state":"' RC_JsonEsc(ack.state) '",'
    body .= '"result":"' RC_JsonEsc(ack.result) '",'
    body .= '"detail":"' RC_JsonEsc(ack.detail) '",'
    body .= '"serverIndex":' ack.serverIndex ","
    body .= '"serverName":"' RC_JsonEsc(ack.serverName) '"'
    body .= "}"
    return RCSH_HttpRequest("POST", "/api/v1/device/commands/ack", body)
}

RCSH_SendSettingsAck(revision, resultCode, resultDetail, applied) {
    if !RCSH_EnsureReady()
        return false
    body := '{"revision":' revision
        . ',"result":"' RC_JsonEsc(resultCode) '"'
        . ',"detail":"' RC_JsonEsc(SubStr(resultDetail, 1, 1600)) '"'
        . ',"applied":' (applied ? "true" : "false") "}"
    result := RCSH_HttpRequest("POST", "/api/v1/device/settings/ack", body)
    if !result.ok
        RCSH_SetError("settings ACK: " result.msg)
    return result.ok
}

RCSH_SendHeartbeat(state, diagnosticLog := "") {
    global RCSH_LAST_HEARTBEAT_OK
    global RC_UID, RC_DISPLAY_NAME, RC_DEVICE_ALIAS, RC_LAST_NONCE
    global RC_LAST_SETTINGS_APPLIED_REVISION, RC_RECENT_EVENTS
    global CURRENT_STEP_NAME, CURRENT_STEP_DETAIL, CURRENT_STEP_LEVEL
    global CURRENT_SERVER_TARGET, SERVER_SCHEDULE_ENABLED, SERVER_SCHEDULE_INDEX, SERVER_SCHEDULE_LIST
    global SCREEN_RECORDING_ENABLED, __SCREEN_RECORDING_ACTIVE, __SCREEN_RECORDING_PID
    global PAYLOAD_BUILD_VERSION
    global RCSH_LIVE_PID, RCSH_LIVE_STATE, RCSH_LIVE_DETAIL, RCSH_LIVE_ROUTE
    global RCSH_LIVE_PROFILE, RCSH_LIVE_ENCODER
    if !RCSH_EnsureReady() {
        RCSH_ExpireLivePreviewIfNeeded()
        return false
    }

    if !IsObject(diagnosticLog)
        diagnosticLog := SupportLog_CurrentSummary()

    currentServer := Trim(CURRENT_SERVER_TARGET, " `t`r`n")
    serverIndex := SERVER_SCHEDULE_ENABLED && SERVER_SCHEDULE_INDEX > 0 ? SERVER_SCHEDULE_INDEX : 0
    serverTotal := SERVER_SCHEDULE_ENABLED ? SERVER_SCHEDULE_LIST.Length : 0
    currentServerLabel := currentServer
    if (serverTotal > 1 && serverIndex > 0 && currentServer != "")
        currentServerLabel := serverIndex "/" serverTotal " | " currentServer
    recording := RC_ReadRecordingStatus()
    selfHealing := RC_ReadSelfHealingStatus()
    serverProgress := RC_ReadServerProgress()
    switchNotify := RC_ReadServerSwitchNotifyStatus()
    eventsJson := RC_BuildRecentEventsJson()
    status := "{"
    status .= '"payloadVersion":"' RC_JsonEsc(PAYLOAD_BUILD_VERSION) '",'
    status .= '"remoteRestartSupported":true,'
    status .= '"remoteRestartVersion":"' RC_JsonEsc(PAYLOAD_BUILD_VERSION) '",'
    status .= '"currentStep":"' RC_JsonEsc(Trim(CURRENT_STEP_NAME, " `t`r`n")) '",'
    status .= '"currentStepDetail":"' RC_JsonEsc(Trim(CURRENT_STEP_DETAIL, " `t`r`n")) '",'
    status .= '"gameMaintenance":' GM_PublicStatusJson() ','
    status .= '"currentStepLevel":"' RC_JsonEsc(Trim(CURRENT_STEP_LEVEL, " `t`r`n")) '",'
    status .= '"currentServer":"' RC_JsonEsc(currentServer) '",'
    status .= '"currentServerLabel":"' RC_JsonEsc(currentServerLabel) '",'
    status .= '"currentServerIndex":' serverIndex ","
    status .= '"currentServerTotal":' serverTotal ","
    status .= '"serverScheduleEnabled":' (SERVER_SCHEDULE_ENABLED ? "true" : "false") ","
    status .= '"serverScheduleList":' RC_BuildStringArrayJson(SERVER_SCHEDULE_LIST) ","
    status .= '"serverCycleKey":"' RC_JsonEsc(serverProgress.cycleKey) '",'
    status .= '"serverCompletedList":' RC_BuildStringArrayJson(serverProgress.completed) ","
    status .= '"serverCompletedCount":' serverProgress.completedCount ","
    status .= '"serverAllCompletedToday":' (serverProgress.allCompleted ? "true" : "false") ","
    status .= '"serverSwitchNotifyPending":' (switchNotify.pending ? "true" : "false") ","
    status .= '"pendingServerSwitchName":"' RC_JsonEsc(switchNotify.pendingTarget) '",'
    status .= '"pendingServerSwitchIndex":' switchNotify.pendingIndex ","
    status .= '"pendingServerSwitchSource":"' RC_JsonEsc(switchNotify.pendingSource) '",'
    status .= '"lastServerSwitchCompletedName":"' RC_JsonEsc(switchNotify.lastTarget) '",'
    status .= '"lastServerSwitchCompletedIndex":' switchNotify.lastIndex ","
    status .= '"lastServerSwitchCompletedAt":' switchNotify.lastCompletedAt ","
    status .= '"lastServerSwitchMailResult":"' RC_JsonEsc(switchNotify.lastMailResult) '",'
    status .= '"lastServerSwitchMailDetail":"' RC_JsonEsc(switchNotify.lastMailDetail) '",'
    status .= '"diagnosticLog":{'
    status .= '"schemaVersion":1,'
    status .= '"available":' (diagnosticLog.available ? "true" : "false") ","
    status .= '"fileName":"' RC_JsonEsc(diagnosticLog.fileName) '",'
    status .= '"excerpt":"' RC_JsonEsc(diagnosticLog.excerpt) '",'
    status .= '"capturedAt":' RC_UnixMs() ","
    status .= '"truncated":' (diagnosticLog.truncated ? "true" : "false") ","
    status .= '"sourceBytes":' diagnosticLog.sourceBytes
    status .= "},"
    status .= '"recording":{'
    status .= '"enabled":' (SCREEN_RECORDING_ENABLED ? "true" : "false") ","
    recordingProcessAlive := __SCREEN_RECORDING_ACTIVE && __SCREEN_RECORDING_PID > 0
        && ProcessExist(__SCREEN_RECORDING_PID)
    status .= '"active":' (recordingProcessAlive ? "true" : "false") ","
    status .= '"state":"' RC_JsonEsc(recording.state) '",'
    status .= '"detail":"' RC_JsonEsc(SubStr(recording.detail, 1, 1000)) '",'
    status .= '"baseName":"' RC_JsonEsc(recording.baseName) '",'
    status .= '"resultPath":"' RC_JsonEsc(recording.resultPath) '",'
    status .= '"failureStorage":"' RC_JsonEsc(recording.failureStorage) '",'
    status .= '"progressCurrent":' recording.progressCurrent ","
    status .= '"progressTotal":' recording.progressTotal ","
    status .= '"progressPercent":' recording.progressPercent ","
    status .= '"progressUnit":"' RC_JsonEsc(recording.progressUnit) '"'
    status .= "},"
    status .= '"selfHealing":{'
    status .= '"state":"' RC_JsonEsc(selfHealing.state) '",'
    status .= '"code":"' RC_JsonEsc(selfHealing.code) '",'
    status .= '"stage":"' RC_JsonEsc(selfHealing.stage) '",'
    status .= '"consecutive":' selfHealing.consecutive ","
    status .= '"category":"' RC_JsonEsc(selfHealing.category) '",'
    status .= '"action":"' RC_JsonEsc(SubStr(selfHealing.action, 1, 500)) '",'
    status .= '"detail":"' RC_JsonEsc(SubStr(selfHealing.detail, 1, 1200)) '",'
    status .= '"nextRetryAt":' selfHealing.nextRetryAt ","
    status .= '"updatedAt":' selfHealing.updatedAt ","
    status .= '"recoveredAt":' selfHealing.recoveredAt ","
    status .= '"recoveryDetail":"' RC_JsonEsc(SubStr(selfHealing.recoveryDetail, 1, 500)) '"'
    status .= "},"
    status .= '"live":{'
    status .= '"active":' (RCSH_LIVE_PID > 0 && ProcessExist(RCSH_LIVE_PID) ? "true" : "false") ","
    status .= '"state":"' RC_JsonEsc(RCSH_LIVE_STATE) '",'
    status .= '"detail":"' RC_JsonEsc(RCSH_LIVE_DETAIL) '",'
    status .= '"route":"' RC_JsonEsc(RCSH_LIVE_ROUTE) '",'
    status .= '"profile":"' RC_JsonEsc(RCSH_LIVE_PROFILE) '",'
    status .= '"encoder":"' RC_JsonEsc(RCSH_LIVE_ENCODER) '"'
    status .= "}}"

    body := "{"
    body .= '"state":"' RC_JsonEsc(state) '",'
    body .= '"displayName":"' RC_JsonEsc(RC_DISPLAY_NAME) '",'
    body .= '"deviceAlias":"' RC_JsonEsc(RC_DEVICE_ALIAS) '",'
    body .= '"lastNonce":' RC_LAST_NONCE ","
    body .= '"settingsRevision":' RC_LAST_SETTINGS_APPLIED_REVISION ","
    body .= '"status":' status ","
    body .= '"events":' eventsJson
    performanceJson := PerformanceTelemetry_ReadHeartbeatJson()
    if (performanceJson != "")
        body .= ',"performance":' performanceJson
    body .= "}"
    result := RCSH_HttpRequest("PUT", "/api/v1/device/heartbeat", body)
    if result.ok {
        RCSH_LAST_HEARTBEAT_OK := RC_UnixMs()
        RCSH_HandleLiveControl(result.body)
        return true
    }
    RCSH_ExpireLivePreviewIfNeeded()
    RCSH_SetError("heartbeat: " result.msg)
    return false
}

RCSH_PublishRuntimeSnapshot(dataUri, capturedAt, reason := "", width := 0, height := 0, level := "INFO") {
    if !RCSH_EnsureReady()
        return false
    if !RegExMatch(dataUri, "i)^data:image/jpeg;base64,(.+)$", &match)
        return false
    try bytes := RCSH_Base64ToVariant(match[1])
    catch as e {
        RCSH_SetError("snapshot decode: " e.Message)
        return false
    }
    path := "/api/v1/device/snapshot?capturedAt=" capturedAt
        . "&width=" width "&height=" height
        . "&level=" RCSH_UrlEncode(StrUpper(level))
        . "&reason=" RCSH_UrlEncode(SubStr(reason, 1, 260))
    result := RCSH_HttpRequest("PUT", path, bytes, true, "image/jpeg")
    if !result.ok
        RCSH_SetError("snapshot: " result.msg)
    return result.ok
}

RCSH_HandleLiveControl(resp) {
    global RCSH_LIVE_EXPIRES_AT, RCSH_LIVE_STATE, RCSH_LIVE_DETAIL
    ; Heartbeat/control responses from older servers did not always contain
    ; the flattened live fields.  Missing fields mean "no live update", not
    ; "lease expired"; otherwise every heartbeat can stop a healthy preview.
    if (resp = "" || !InStr(resp, '"selfHostedLiveEnabled"'))
        return false
    enabled := RC_JsonGetBoolean(resp, "selfHostedLiveEnabled", false)
    publishUrl := RC_JsonGetString(resp, "selfHostedLivePublishUrl")
    publishUrls := RC_JsonGetString(resp, "selfHostedLivePublishUrls")
    RCSH_LIVE_EXPIRES_AT := RC_JsonGetInteger(resp, "selfHostedLiveExpiresAt", 0)
    if (enabled && publishUrl != "") {
        if (RCSH_LIVE_STATE = "idle") {
            RCSH_LIVE_STATE := "requested"
            RCSH_LIVE_DETAIL := "網站已要求觀看，正在建立推流"
        }
        RCSH_StartLivePreview(publishUrl, publishUrls)
    } else
        RCSH_StopLivePreview("lease expired")
    return true
}

RCSH_ExpireLivePreviewIfNeeded() {
    global RCSH_LIVE_PID, RCSH_LIVE_EXPIRES_AT
    if (RCSH_LIVE_PID > 0 && RCSH_LIVE_EXPIRES_AT > 0
        && RC_UnixMs() >= RCSH_LIVE_EXPIRES_AT) {
        RCSH_LIVE_EXPIRES_AT := 0
        RCSH_StopLivePreview("local lease deadline reached")
        return true
    }
    return false
}

RCSH_StartLivePreview(publishUrl, publishUrls := "") {
    global RCSH_LIVE_PID, RCSH_LIVE_URL, RCSH_LIVE_SOURCE_URL
    global RCSH_LIVE_STARTED_AT, RCSH_LIVE_ROUTE, RCSH_PREVIEW_MARKER
    global RCSH_LIVE_CANDIDATES, RCSH_LIVE_CANDIDATE_INDEX
    global RCSH_LIVE_PROFILE, RCSH_LIVE_ENCODER
    global RCSH_LIVE_STATE, RCSH_LIVE_DETAIL
    publishUrl := Trim(publishUrl, " `t`r`n")
    if (publishUrl = "")
        return false

    nowMs := RC_UnixMs()
    profile := RCSH_ReadLiveQualityProfile()
    sameLease := RCSH_LIVE_SOURCE_URL = publishUrl
    if (RCSH_LIVE_PID > 0 && ProcessExist(RCSH_LIVE_PID)) {
        if (sameLease && RCSH_LIVE_PROFILE = profile)
            return true
        RCSH_StopLivePreview(sameLease ? "quality profile changed" : "lease changed")
        sameLease := false
    } else if (sameLease && RCSH_LIVE_PID > 0) {
        elapsedMs := RCSH_LIVE_STARTED_AT > 0 ? Max(0, nowMs - RCSH_LIVE_STARTED_AT) : 0
        previousRoute := RCSH_LIVE_ROUTE
        ; The preferred LAN route can fail when a device is outside the home
        ; network. Rotate through the server-provided LAN/public candidates;
        ; localhost remains the final same-host compatibility fallback.
        if (elapsedMs <= 30000 && RCSH_LIVE_CANDIDATES.Length > 1)
            RCSH_LIVE_CANDIDATE_INDEX := Mod(RCSH_LIVE_CANDIDATE_INDEX,
                RCSH_LIVE_CANDIDATES.Length) + 1
        else
            RCSH_LIVE_CANDIDATE_INDEX := 1
        RC_Log("Self-hosted live preview exited early. route=" previousRoute
            " elapsedMs=" elapsedMs " retryCandidate=" RCSH_LIVE_CANDIDATE_INDEX
            "/" RCSH_LIVE_CANDIDATES.Length, "WARN")
        RCSH_LIVE_STATE := "retrying"
        RCSH_LIVE_DETAIL := InStr(previousRoute, "fallback")
            ? "公網 UDP 8890 推流未建立，正在重試；該外部網路可能封鎖 UDP"
            : "內網推流未建立，正在改試公網路徑"
        RCSH_LIVE_PID := 0
        RCSH_LIVE_URL := ""
        RCSH_LIVE_STARTED_AT := 0
    }

    if !sameLease {
        RCSH_LIVE_SOURCE_URL := publishUrl
        RCSH_LIVE_CANDIDATES := RCSH_BuildLiveCandidates(publishUrl, publishUrls)
        RCSH_LIVE_CANDIDATE_INDEX := 1
    }

    if (RCSH_LIVE_CANDIDATES.Length = 0)
        RCSH_LIVE_CANDIDATES := RCSH_BuildLiveCandidates(publishUrl, publishUrls)
    if (RCSH_LIVE_CANDIDATE_INDEX < 1
        || RCSH_LIVE_CANDIDATE_INDEX > RCSH_LIVE_CANDIDATES.Length)
        RCSH_LIVE_CANDIDATE_INDEX := 1
    effectiveUrl := RCSH_LIVE_CANDIDATES[RCSH_LIVE_CANDIDATE_INDEX]
    RCSH_LIVE_ROUTE := RCSH_DescribeLiveRoute(effectiveUrl,
        RCSH_LIVE_CANDIDATE_INDEX, RCSH_LIVE_CANDIDATES.Length)
    RCSH_LIVE_STATE := "connecting"
    RCSH_LIVE_DETAIL := "正在透過 " RCSH_LIVE_ROUTE " 建立 720p 推流"
    ffmpegExe := ""
    try ffmpegExe := ResolveScreenRecordingFfmpegExePath("")
    if (ffmpegExe = "" || !FileExist(ffmpegExe)) {
        RCSH_SetError("live preview: ffmpeg.exe not found")
        return false
    }
    quality := RCSH_LiveQualityConfig(profile)
    encoder := RCSH_LiveEncoderConfig(ffmpegExe, profile)
    cmd := '"' ffmpegExe '" -hide_banner -loglevel warning -f gdigrab -framerate ' quality.fps ' -i desktop '
        . '-vf "scale=-2:720" -an -c:v ' encoder.name ' ' encoder.arguments
        . '-pix_fmt yuv420p -b:v ' quality.bitrateKbps 'k -maxrate ' quality.bitrateKbps
        . 'k -bufsize ' quality.bufferKbps 'k -g ' quality.gop ' -bf 0 '
        . PerformanceTelemetry_FfmpegProgressArgs("live")
        . ' -metadata comment=' RCSH_PREVIEW_MARKER ' -f mpegts "' effectiveUrl '"'
    try {
        pid := 0
        Run(cmd, , "Hide", &pid)
        if (pid <= 0) {
            RCSH_LIVE_STATE := "error"
            RCSH_LIVE_DETAIL := "FFmpeg 未能啟動直播程序"
            RCSH_SetError("live preview: FFmpeg returned no PID")
            return false
        }
        RCSH_LIVE_PID := pid
        RCSH_LIVE_URL := effectiveUrl
        RCSH_LIVE_STARTED_AT := nowMs
        RCSH_LIVE_PROFILE := profile
        RCSH_LIVE_ENCODER := encoder.name
        RC_Log("Self-hosted live preview started. pid=" pid " route=" RCSH_LIVE_ROUTE
            " profile=" profile " format=720p/" quality.fps "fps/" quality.bitrateKbps
            "kbps encoder=" encoder.name)
        ; Re-check independently from the 10-second control poll so localhost
        ; fallback starts promptly without blocking the farming workflow.
        SetTimer(RCSH_LiveStartupWatchdog.Bind(publishUrl, pid), -12000)
        return true
    } catch as e {
        RCSH_LIVE_STATE := "error"
        RCSH_LIVE_DETAIL := "直播啟動失敗: " SubStr(e.Message, 1, 500)
        RCSH_SetError("live preview start: " e.Message)
        return false
    }
}

RCSH_NormalizeLiveQualityProfile(value) {
    profile := StrLower(Trim(value, " `t`r`n"))
    return (profile = "economy" || profile = "balanced" || profile = "smooth")
        ? profile : "balanced"
}

RCSH_ReadLiveQualityProfile() {
    global RCSH_CFG_PATH
    if (RCSH_CFG_PATH = "")
        return "balanced"
    return RCSH_NormalizeLiveQualityProfile(
        RC_IniReadSafe(RCSH_CFG_PATH, "self_hosted", "live_quality_profile", "balanced"))
}

RCSH_LiveQualityConfig(profile) {
    profile := RCSH_NormalizeLiveQualityProfile(profile)
    if (profile = "economy")
        return { name: profile, fps: 12, bitrateKbps: 1500, bufferKbps: 3000, gop: 24 }
    if (profile = "smooth")
        return { name: profile, fps: 60, bitrateKbps: 6000, bufferKbps: 12000, gop: 120 }
    return { name: "balanced", fps: 30, bitrateKbps: 3500, bufferKbps: 7000, gop: 60 }
}

RCSH_LiveEncoderConfig(ffmpegExe, profile) {
    profile := RCSH_NormalizeLiveQualityProfile(profile)
    ; 所有直播畫質都優先使用硬體編碼，不再只有 60fps 才使用 GPU。
    encoder := RCSH_DetectLiveHardwareEncoder(ffmpegExe)
    if (encoder = "h264_nvenc")
        return { name: encoder, arguments: '-preset p1 -tune ll -rc cbr ' }
    if (encoder = "h264_qsv")
        return { name: encoder, arguments: '-preset veryfast -look_ahead 0 ' }
    if (encoder = "h264_amf")
        return { name: encoder, arguments: '-usage lowlatency -quality speed -rc cbr ' }
    return { name: "libx264", arguments: '-preset ultrafast -tune zerolatency ' }
}

RCSH_DetectLiveHardwareEncoder(ffmpegExe) {
    global RCSH_LIVE_HARDWARE_ENCODER, RCSH_LIVE_HARDWARE_ENCODER_CHECKED
    if RCSH_LIVE_HARDWARE_ENCODER_CHECKED
        return RCSH_LIVE_HARDWARE_ENCODER

    RCSH_LIVE_HARDWARE_ENCODER_CHECKED := true
    for encoder in ["h264_nvenc", "h264_qsv", "h264_amf"] {
        if RCSH_TestLiveHardwareEncoder(ffmpegExe, encoder) {
            RCSH_LIVE_HARDWARE_ENCODER := encoder
            return encoder
        }
    }
    RCSH_LIVE_HARDWARE_ENCODER := "libx264"
    RC_Log("Self-hosted live hardware encoder unavailable; using libx264 fallback", "WARN")
    return RCSH_LIVE_HARDWARE_ENCODER
}

RCSH_TestLiveHardwareEncoder(ffmpegExe, encoder) {
    testCmd := '"' ffmpegExe '" -hide_banner -loglevel error -f lavfi '
        . '-i "color=c=black:s=640x360:r=1" -frames:v 1 -an -c:v ' encoder
        . ' -pix_fmt yuv420p -f null NUL'
    try return RunWait(testCmd, , "Hide") = 0
    catch
        return false
}

RCSH_LiveStartupWatchdog(publishUrl, expectedPid) {
    global RCSH_LIVE_PID, RCSH_LIVE_SOURCE_URL, RCSH_LIVE_EXPIRES_AT
    global RCSH_LIVE_STATE, RCSH_LIVE_DETAIL, RCSH_LIVE_ROUTE
    if (RCSH_LIVE_PID != expectedPid || RCSH_LIVE_SOURCE_URL != publishUrl)
        return
    if (RCSH_LIVE_EXPIRES_AT > 0 && RC_UnixMs() >= RCSH_LIVE_EXPIRES_AT) {
        RCSH_StopLivePreview("startup watchdog found expired lease")
        return
    }
    if !ProcessExist(expectedPid)
        RCSH_StartLivePreview(publishUrl)
    else {
        RCSH_LIVE_STATE := "streaming"
        RCSH_LIVE_DETAIL := "即時影像已透過 " RCSH_LIVE_ROUTE " 穩定推送"
    }
}

RCSH_LoopbackSrtUrl(publishUrl) {
    loopbackUrl := RegExReplace(publishUrl,
        "i)^srt://(?:\[[^\]]+\]|[^:/?]+):", "srt://127.0.0.1:", &replaceCount, 1)
    return replaceCount = 1 ? loopbackUrl : ""
}

RCSH_BuildLiveCandidates(primaryUrl, publishUrls := "") {
    candidates := []
    seen := Map()
    for rawUrl in StrSplit(publishUrls, "|")
        RCSH_AddLiveCandidate(candidates, seen, rawUrl)
    RCSH_AddLiveCandidate(candidates, seen, primaryUrl)
    RCSH_AddLiveCandidate(candidates, seen, RCSH_LoopbackSrtUrl(primaryUrl))
    return candidates
}

RCSH_AddLiveCandidate(candidates, seen, candidateUrl) {
    candidateUrl := Trim(candidateUrl, " `t`r`n")
    if (candidateUrl = "" || !RegExMatch(candidateUrl, "i)^srt://"))
        return false
    key := StrLower(candidateUrl)
    if seen.Has(key)
        return false
    seen[key] := true
    candidates.Push(candidateUrl)
    return true
}

RCSH_DescribeLiveRoute(candidateUrl, index, total) {
    if RegExMatch(candidateUrl, "i)^srt://(?:127\.0\.0\.1|localhost):")
        return "loopback"
    return index = 1 ? "preferred" : "fallback-" index "/" total
}

RCSH_StopLivePreview(reason := "") {
    global RCSH_LIVE_PID, RCSH_LIVE_URL, RCSH_LIVE_SOURCE_URL
    global RCSH_LIVE_STARTED_AT, RCSH_LIVE_ROUTE, RCSH_LIVE_PROFILE, RCSH_LIVE_ENCODER
    global RCSH_LIVE_CANDIDATES, RCSH_LIVE_CANDIDATE_INDEX
    global RCSH_LIVE_STATE, RCSH_LIVE_DETAIL
    pid := RCSH_LIVE_PID
    RCSH_LIVE_PID := 0
    RCSH_LIVE_URL := ""
    RCSH_LIVE_SOURCE_URL := ""
    RCSH_LIVE_STARTED_AT := 0
    RCSH_LIVE_ROUTE := "public"
    RCSH_LIVE_PROFILE := ""
    RCSH_LIVE_ENCODER := ""
    RCSH_LIVE_CANDIDATES := []
    RCSH_LIVE_CANDIDATE_INDEX := 0
    RCSH_LIVE_STATE := "idle"
    RCSH_LIVE_DETAIL := reason != "" ? reason : "尚無觀看者"
    if (pid <= 0)
        return true
    try {
        if ProcessExist(pid)
            ProcessClose(pid)
        RC_Log("Self-hosted live preview stopped. pid=" pid " reason=" reason)
        return true
    } catch as e {
        RC_Log("Self-hosted live preview stop failed for pid=" pid ": " e.Message, "WARN")
        return false
    }
}

RCSH_CleanupOrphanLivePreviews() {
    global RCSH_PREVIEW_MARKER
    marker := StrLower(RCSH_PREVIEW_MARKER)
    stopped := 0
    try {
        for process in ComObjGet("winmgmts:").ExecQuery(
            "Select ProcessId,CommandLine from Win32_Process where Name='ffmpeg.exe'") {
            commandLine := ""
            try commandLine := StrLower(process.CommandLine "")
            if (commandLine = "" || !InStr(commandLine, marker))
                continue
            pid := process.ProcessId + 0
            if (pid > 0 && ProcessExist(pid)) {
                ProcessClose(pid)
                stopped += 1
            }
        }
    } catch as e {
        RC_Log("Self-hosted orphan preview scan failed: " e.Message, "WARN")
    }
    if (stopped > 0)
        RC_Log("Self-hosted startup removed orphan preview FFmpeg count=" stopped, "WARN")
    return stopped
}

RCSH_Shutdown() {
    if RCSH_IsAvailable()
        try RCSH_SendHeartbeat("OFFLINE")
    RCSH_StopLivePreview("script shutdown")
}

RCSH_HttpRequest(method, apiPath, body := "", authenticated := true,
    contentType := "application/json; charset=utf-8") {
    global RCSH_SERVER_URL, RCSH_DEVICE_TOKEN, RC_TIMEOUT_MS, RCSH_ENROLLED
    global RCSH_HTTP_FAILURE_COUNT, RCSH_HTTP_RETRY_AFTER, RCSH_HTTP_IN_PROGRESS
    result := {ok: false, status: 0, body: "", msg: ""}
    if (RCSH_SERVER_URL = "") {
        result.msg := "self-hosted server URL is empty"
        return result
    }
    nowMs := RC_UnixMs()
    if (RCSH_HTTP_RETRY_AFTER > nowMs) {
        result.msg := "self-hosted retry backoff until " RCSH_HTTP_RETRY_AFTER
        return result
    }
    acquired := false
    previousCritical := Critical("On")
    try {
        if !RCSH_HTTP_IN_PROGRESS {
            RCSH_HTTP_IN_PROGRESS := true
            acquired := true
        }
    } finally {
        Critical(previousCritical)
    }
    if !acquired {
        result.msg := "self-hosted request already in progress"
        return result
    }
    try {
        http := ComObject("WinHttp.WinHttpRequest.5.1")
        ; 控制傳輸不可長時間佔住 AHK 主執行緒；大型影片另由背景 PowerShell 上傳。
        timeout := Max(1500, Min(5000, RC_TIMEOUT_MS))
        http.SetTimeouts(timeout, timeout, timeout, timeout)
        boundedWait := RCSH_IsSelfHostOnly()
        http.Open(method, RCSH_SERVER_URL apiPath, boundedWait)
        http.SetRequestHeader("Content-Type", contentType)
        http.SetRequestHeader("Accept", "application/json")
        http.SetRequestHeader("Cache-Control", "no-cache")
        if (authenticated && RCSH_DEVICE_TOKEN != "")
            http.SetRequestHeader("Authorization", "Bearer " RCSH_DEVICE_TOKEN)
        if IsObject(body)
            http.Send(body)
        else if (body != "")
            http.Send(body)
        else
            http.Send()
        ; SetTimeouts bounds individual phases, not the complete response.
        ; WaitForResponse does not abort automatically on timeout (WinHTTP).
        if (boundedWait && !http.WaitForResponse(timeout / 1000)) {
            throw Error("self-hosted response deadline exceeded")
        }
        result.status := http.Status + 0
        try result.body := http.ResponseText
        result.ok := result.status >= 200 && result.status < 300
        if result.ok {
            RCSH_HTTP_FAILURE_COUNT := 0
            RCSH_HTTP_RETRY_AFTER := 0
        } else {
            result.msg := "HTTP " result.status " " SubStr(result.body, 1, 1200)
            if (result.status = 401 && authenticated)
                RCSH_ENROLLED := false
            RCSH_MarkHttpFailure()
        }
        return result
    } catch as e {
        if IsSet(http)
            try http.Abort()
        result.msg := e.Message
        RCSH_MarkHttpFailure()
        return result
    } finally {
        previousCritical := Critical("On")
        try RCSH_HTTP_IN_PROGRESS := false
        finally Critical(previousCritical)
    }
}

RCSH_MarkHttpFailure() {
    global RCSH_HTTP_FAILURE_COUNT, RCSH_HTTP_RETRY_AFTER
    RCSH_HTTP_FAILURE_COUNT += 1
    ; 30、60、120、240、300 秒，之後維持最多 5 分鐘；成功一次立即歸零。
    exponent := Min(4, RCSH_HTTP_FAILURE_COUNT - 1)
    delaySec := Min(300, 30 * (2 ** exponent))
    RCSH_HTTP_RETRY_AFTER := RC_UnixMs() + delaySec * 1000
}

RCSH_SetError(message) {
    global RCSH_LAST_ERROR, RCSH_LAST_ERROR_LOG_AT
    normalized := SubStr(message, 1, 1200)
    nowMs := RC_UnixMs()
    shouldLog := normalized != RCSH_LAST_ERROR || nowMs - RCSH_LAST_ERROR_LOG_AT >= 300000
    RCSH_LAST_ERROR := normalized
    if !shouldLog
        return
    RCSH_LAST_ERROR_LOG_AT := nowMs
    RC_Log("Self-hosted " RCSH_LAST_ERROR, "WARN")
}

RCSH_UrlEncode(text) {
    byteCount := StrPut(text, "UTF-8") - 1
    if (byteCount <= 0)
        return ""
    utf8Buffer := Buffer(byteCount + 1, 0)
    StrPut(text, utf8Buffer, "UTF-8")
    out := ""
    Loop byteCount {
        value := NumGet(utf8Buffer, A_Index - 1, "UChar")
        if ((value >= 0x30 && value <= 0x39) || (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A) || value = 0x2D || value = 0x2E
            || value = 0x5F || value = 0x7E)
            out .= Chr(value)
        else
            out .= "%" Format("{:02X}", value)
    }
    return out
}

RCSH_Base64ToVariant(base64Text) {
    document := ComObject("Msxml2.DOMDocument.6.0")
    node := document.createElement("base64")
    node.dataType := "bin.base64"
    node.text := base64Text
    return node.nodeTypedValue
}

RCSH_RandomToken(byteCount := 48) {
    randomBuffer := Buffer(byteCount, 0)
    status := DllCall("bcrypt\BCryptGenRandom", "ptr", 0, "ptr", randomBuffer.Ptr,
        "uint", byteCount, "uint", 0x00000002, "uint")
    if (status != 0)
        throw Error("BCryptGenRandom failed: " status)
    return StrReplace(StrReplace(RTrim(RCSH_Base64Encode(randomBuffer), "=`r`n"), "+", "-"), "/", "_")
}

RCSH_DpapiProtect(text, forceMachineScope := false) {
    byteCount := StrPut(text, "UTF-8") - 1
    input := Buffer(byteCount + 1, 0)
    StrPut(text, input, "UTF-8")
    if !forceMachineScope {
        try {
            protected := RCSH_DpapiTransform(input, byteCount, true, false)
            return "cu:" RCSH_Base64Encode(protected)
        } catch as currentUserError {
            ; 部分 Windows 登入狀態（例如 DPAPI master key 暫時不可用）會讓
            ; CurrentUser 回傳 ERROR_ACCESS_DENIED／NTE_BAD_KEY_STATE。裝置憑證
            ; 本來就綁定這台執行端，因此改用 LocalMachine DPAPI 作為可復原的
            ; 次級範圍；仍不會把明文權杖寫進設定檔或 Log。
            RC_Log("CurrentUser DPAPI 無法使用，改以本機 DPAPI 保護裝置憑證: "
                currentUserError.Message, "WARN")
        }
    }
    protected := RCSH_DpapiTransform(input, byteCount, true, true)
    return "lm:" RCSH_Base64Encode(protected)
}

RCSH_DpapiUnprotect(base64Text) {
    stored := Trim(base64Text)
    if (SubStr(stored, 1, 3) = "cu:" || SubStr(stored, 1, 3) = "lm:")
        stored := SubStr(stored, 4)
    encrypted := RCSH_Base64Decode(stored)
    plain := RCSH_DpapiTransform(encrypted, encrypted.Size, false)
    return StrGet(plain.Ptr, plain.Size, "UTF-8")
}

RCSH_DpapiTransform(input, inputSize, protect, machineScope := false) {
    pointerOffset := A_PtrSize = 8 ? 8 : 4
    blobSize := A_PtrSize = 8 ? 16 : 8
    inputBlob := Buffer(blobSize, 0)
    outputBlob := Buffer(blobSize, 0)
    NumPut("UInt", inputSize, inputBlob, 0)
    NumPut("Ptr", input.Ptr, inputBlob, pointerOffset)
    description := 0
    flags := 0x1 ; CRYPTPROTECT_UI_FORBIDDEN
    if (protect && machineScope)
        flags |= 0x4 ; CRYPTPROTECT_LOCAL_MACHINE
    if protect {
        ok := DllCall("crypt32\CryptProtectData", "ptr", inputBlob.Ptr,
            "wstr", "Wuthering self-hosted device", "ptr", 0, "ptr", 0,
            "ptr", 0, "uint", flags, "ptr", outputBlob.Ptr, "int")
    } else {
        ok := DllCall("crypt32\CryptUnprotectData", "ptr", inputBlob.Ptr,
            "ptr*", &description, "ptr", 0, "ptr", 0, "ptr", 0,
            "uint", flags, "ptr", outputBlob.Ptr, "int")
    }
    if !ok
        throw OSError(A_LastError, protect ? "CryptProtectData" : "CryptUnprotectData")
    outputSize := NumGet(outputBlob, 0, "UInt")
    outputPointer := NumGet(outputBlob, pointerOffset, "Ptr")
    output := Buffer(outputSize, 0)
    if (outputSize > 0)
        DllCall("kernel32\RtlMoveMemory", "ptr", output.Ptr, "ptr", outputPointer, "uptr", outputSize)
    if outputPointer
        DllCall("kernel32\LocalFree", "ptr", outputPointer, "ptr")
    if description
        DllCall("kernel32\LocalFree", "ptr", description, "ptr")
    return output
}

RCSH_Base64Encode(inputBuffer) {
    chars := 0
    flags := 0x40000001 ; CRYPT_STRING_BASE64 | NOCRLF
    if !DllCall("crypt32\CryptBinaryToStringW", "ptr", inputBuffer.Ptr, "uint", inputBuffer.Size,
        "uint", flags, "ptr", 0, "uint*", &chars)
        throw OSError(A_LastError, "CryptBinaryToStringW(size)")
    output := Buffer(chars * 2, 0)
    if !DllCall("crypt32\CryptBinaryToStringW", "ptr", inputBuffer.Ptr, "uint", inputBuffer.Size,
        "uint", flags, "ptr", output.Ptr, "uint*", &chars)
        throw OSError(A_LastError, "CryptBinaryToStringW")
    return StrGet(output, "UTF-16")
}

RCSH_Base64Decode(text) {
    bytes := 0
    if !DllCall("crypt32\CryptStringToBinaryW", "wstr", text, "uint", 0,
        "uint", 0x1, "ptr", 0, "uint*", &bytes, "ptr", 0, "ptr", 0)
        throw OSError(A_LastError, "CryptStringToBinaryW(size)")
    output := Buffer(bytes, 0)
    if !DllCall("crypt32\CryptStringToBinaryW", "wstr", text, "uint", 0,
        "uint", 0x1, "ptr", output.Ptr, "uint*", &bytes, "ptr", 0, "ptr", 0)
        throw OSError(A_LastError, "CryptStringToBinaryW")
    return output
}
