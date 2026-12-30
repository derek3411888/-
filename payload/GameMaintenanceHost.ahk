#Requires AutoHotkey v2.0
#Include GameMaintenance.ahk
#Include GameUpdateAdapters.ahk
#Include GameStableLaunch.ahk

; Host glue only. This file is included by 全自動.ahk; no auto-run game action.
global GM_CONTROLLER := 0
global GM_GAME_MAINTENANCE_HIT := false

GMHost_ReadExplicitResumeIntent() {
    global RC_LAST_NONCE,RC_REMOTE_DESIRED_STATE,RC_CFG_PATH
    global RC_STARTUP_PENDING_COMMAND,RC_PENDING_COMMAND_CLAIM,RC_ACTIVE_STOP_ACK
    global REMOTE_STOP_IN_PROGRESS,__CLEAN_FINAL_EXIT_REQUESTED
    ; STOP completion advances the command cursor without rewriting the RUN/PAUSE
    ; journal. A stale RUN sidecar alone must never reopen that newer STOP.
    try {
        desired := RC_LoadPersistedDesiredState()
        diskCursor := Integer(IniReadSafe(RC_CFG_PATH,"remote_control","last_nonce","-1"))
        if !IsObject(desired) || desired.state != "RUN" || RC_REMOTE_DESIRED_STATE != "RUN"
            || diskCursor < 0 || desired.nonce < Max(RC_LAST_NONCE,diskCursor)
            || REMOTE_STOP_IN_PROGRESS || __CLEAN_FINAL_EXIT_REQUESTED
            return ""
        for pending in [RC_STARTUP_PENDING_COMMAND,RC_PENDING_COMMAND_CLAIM,RC_ACTIVE_STOP_ACK] {
            if IsObject(pending)
                return ""
        }
        return desired
    }
    return ""
}

GM_ResumeStoppedTaskAtStartup(cfgPath,launchEntry,flowContext) {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    if !GM_Value(flowContext,"explicitResume",false) || !IsObject(c)
        || !c.state.cancelled || c.state.phase != "STOPPED" || c.loadError != "" || IsObject(c.worker)
        return false
    previousCritical := Critical("On")
    try {
        intent := GMHost_ReadExplicitResumeIntent()
        if !IsObject(intent)
            return false
        context := flowContext.Clone()
        context.resumeDesiredState := intent.state, context.resumeRemoteGeneration := intent.nonce
        resumed := GM_Init(cfgPath,launchEntry,context)
        return resumed.explicitStopResumed
    } finally Critical(previousCritical)
}

GM_Init(cfgPath,launchEntry,flowContext) {
    global GM_CONTROLLER
    flowContext.runCycle := GetCurrentServerCycleKey()
    flowContext.nowUtcMs := RC_UnixMs()
    flowContext.newTask := !flowContext.isRestart && !flowContext.isNextServerCycle
    hooks := {ReadInput:GMHost_ReadInput,WorkerStart:GMHost_StartWorker,WorkerAlive:GMHost_WorkerAlive,
        WorkerStop:GMHost_StopWorker,ApplyEffect:GMHost_ApplyEffect,Publish:GMHost_Publish,
        StopRecording:GMHost_StopRecording,ReconcileSchedule:GMHost_ReconcileSchedule}
    GM_CONTROLLER := GM_CreateController(RuntimeFiles_GameMaintenanceDir() "\state.ini",flowContext,hooks)
    c := GM_CONTROLLER
    c.cfgPath := cfgPath, c.launchEntry := launchEntry, c.snapshot := 0, c.sequence := 0
    c.maintenancePolicy := GM_Value(flowContext,"maintenancePolicy","legacy_wait_open")
    c.tick := MonotonicTickMs(), c.lastUtcMs := RC_UnixMs(), c.activeElapsed := c.state.elapsedMs
    c.noProgressMs := 0, c.actionElapsedMs := 0, c.lastProgressToken := "", c.lastObserveTick := 0
    c.observation := 0, c.maintenanceEvidence := 0, c.lastGameCaptureTick := 0, c.forceRevision := 0
    c.clockUnstableAt := 0, c.lastSettingsRefresh := "", c.install := {provider:"unknown",updateAdapterReady:false}
    c.lastInput := 0, c.lastRequestKey := "", c.ocrEngine := 0
    c.gameIdentity := 0, c.loginScheduleKey := ""
    c.requireLauncher := c.state.eventId = "" && GM_HasActiveContinuation(c.state,flowContext.nowUtcMs)
    if c.requireLauncher
        c.managed := true
    if GM_HasActiveContinuation(c.state,flowContext.nowUtcMs)
        GMHost_RestoreScheduledTarget(c.state.targetServer)
    return c
}

GM_IsGateActive() {
    global GM_CONTROLLER
    return IsObject(GM_CONTROLLER) && GM_CONTROLLER.active
}

GM_IsManagedUpdateDay() {
    global GM_CONTROLLER
    ; Identity binding survives removal of automatic updater orchestration.
    return IsObject(GM_CONTROLLER) && (GM_CONTROLLER.managed
        || (GM_Value(GM_CONTROLLER,"maintenancePolicy","") = "skip_update_day"
            && GM_Value(GM_CONTROLLER.install,"identityVerified",false)))
}

GM_IsMaintenanceStopped() {
    global GM_CONTROLLER
    return IsObject(GM_CONTROLLER) && GM_CONTROLLER.state.cancelled
}

GM_WaitForStartupGate() {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    loop {
        decision := GM_ControllerTick(c)
        if decision.phase = "STOPPED"
            return {mode:"stop",detail:decision.detail}
        if decision.phase = "SKIPPED_UPDATE_DAY" {
            c.active := false
            GM_Shutdown("skipped-update-day")
            return {mode:"skip",detail:decision.detail}
        }
        if decision.phase = "NEEDS_ATTENTION" && decision.overlay = "" && c.maintenancePolicy = "skip_update_day" {
            GM_StopForManualUpdate(decision.detail)
            return {mode:"stop",detail:decision.detail}
        }
        if (decision.phase = "NORMAL" && decision.overlay = "") {
            c.active := false, c.managed := false
            GM_Shutdown("normal-gate-released")
            return {mode:"normal",detail:decision.detail}
        }
        if (decision.overlay = "" && (decision.effect.type = "start_update" || decision.phase = "UPDATING" || decision.phase = "CHECKING_LOGIN" || decision.phase = "READY"))
            return {mode:"managed_update",detail:decision.detail}
        DllCall("Sleep","UInt",100)
    }
}

GM_RunManagedUpdate() {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    loop {
        decision := GM_ControllerTick(c,true)
        if decision.phase = "STOPPED"
            return {ok:false,readyForLogin:false,errorCode:"STOPPED",detail:"已取消"}
        if (decision.overlay = "" && (decision.phase = "CHECKING_LOGIN" || decision.phase = "READY"))
            return {ok:true,readyForLogin:true,errorCode:"",detail:decision.detail}
        DllCall("Sleep","UInt",100)
    }
}

GM_StartLauncherFlow() {
    global GM_CONTROLLER, WUTHERING_STARTUP_WAIT_SEC
    c := GM_CONTROLLER
    if !IsObject(c)
        return {ok:false,errorCode:"LAUNCHER_CONTROLLER_MISSING",detail:"啟動器控制器未初始化"}
    if GM_Value(c,"maintenancePolicy","") = "skip_update_day" {
        c.active := false, c.managed := false, c.gameIdentity := 0
        c.stableGateDay := Floor((GM_Value(c.lastInput,"nowUtcMs",0)+28800000)/86400000)
        hooks := {Exists:FileExist,Intent:(*) => GMHost_StableIntent(c),
            Ready:GMHost_GetManagedGameHwnd,Now:MonotonicTickMs,Wait:(ms) => DllCall("Sleep","UInt",ms),
            BeforeLaunch:(*) => GMHost_RecheckStableDay(c),
            ReadKuro:GMHost_ReadKuroObservation, Play:(observed) => GMHost_PlayStableEntry(c,observed),
            ReportProgress:(kind,percent) => WriteStep("啟動器更新",
                (kind = "downloading" ? "下載中" : kind = "installing" ? "安裝中" : "驗證中")
                (IsNumber(percent) ? " " Round(percent,2) "%" : "") "，等待完成"),
            StartupAlive:(*) => GMHost_StableStartupAlive(c),
            ReportWaiting:(*) => WriteStep("遊戲啟動等待","同一啟動程序仍存活；追加最多 120 秒等待遊戲／小更新畫面，不重開遊戲"),
            Launch:(path,command) => GMHost_RunStableEntry(c,path,command)}
        result := GM_StableLaunch(c.install,hooks,WUTHERING_STARTUP_WAIT_SEC*1000)
        if !result.ok && result.errorCode != "STOPPED" && result.errorCode != "SKIPPED_UPDATE_DAY"
            GM_StopForManualUpdate(result.detail)
        if !result.ok && result.errorCode = "SKIPPED_UPDATE_DAY"
            try RC_ReportRuntimeState()
        return result
    }
    ; The normal-day gate decides only whether cleanup is allowed. The actual
    ; launch always returns to the same verified Steam/Kuro adapter as update day.
    c.requireLauncher := true, c.active := true, c.managed := true
    c.observation := 0, c.snapshot := 0, c.gameIdentity := 0
    WriteStep("啟動器啟動", "依原設定路徑辨識 Steam／官方啟動器；禁止直開遊戲本體")
    return GM_RunManagedUpdate()
}

GMHost_RecheckStableDay(c) {
    today := Floor((RC_UnixMs()+28800000)/86400000)
    if today = c.stableGateDay
        return {ok:true}
    ; A pause may span midnight. Re-enter the real notice gate, not yesterday's permit.
    c.active := true, c.activeElapsed := 0, c.tick := MonotonicTickMs(), c.lastUtcMs := RC_UnixMs()
    gate := GM_WaitForStartupGate()
    c.stableGateDay := Floor((RC_UnixMs()+28800000)/86400000)
    return {ok:gate.mode = "normal",errorCode:gate.mode = "skip" ? "SKIPPED_UPDATE_DAY" : "STOPPED",detail:gate.detail}
}

GMHost_StableIntent(c) {
    global REMOTE_STOP_IN_PROGRESS, __CLEAN_FINAL_EXIT_REQUESTED, EXITING_FROM_TRAY, __RESTART_IN_PROGRESS
    global REMOTE_SERVER_SWITCH_PENDING, REMOTE_UPDATE_RESTART_NONCE
    if c.state.cancelled || c.state.desiredState = "STOP" || REMOTE_STOP_IN_PROGRESS || __CLEAN_FINAL_EXIT_REQUESTED
        || EXITING_FROM_TRAY || __RESTART_IN_PROGRESS || REMOTE_SERVER_SWITCH_PENDING || REMOTE_UPDATE_RESTART_NONCE
        return "STOP"
    return RC_IsPaused() || c.state.desiredState = "PAUSE" ? "PAUSE" : "RUN"
}

GMHost_RunStableEntry(c,path,command) {
    previousCritical := Critical("On")
    try {
        if GMHost_StableIntent(c) != "RUN"
            return false
        ; 解析捷徑與派送之間若安裝已改變，就停止。只接受按已驗證身分重建的固定命令。
        if Floor((RC_UnixMs()+28800000)/86400000) != c.stableGateDay
            || !GMHost_LauncherStartReady(c.install) || path != c.install.launcherPath
            || command !== GMU_BuildLaunchCommand(c.install)
            return false
        pid := GMHost_RunLauncher(path,command)
        c.stableEntryPid := pid, c.stableEntryStarted := pid ? GMHost_ProcessStartMs(pid) : 0
        return true
    } finally Critical(previousCritical)
}

GMHost_PlayStableEntry(c,observed) {
    ; 移動滑鼠後、按下前再核對意圖。跨日、已有遊戲視窗或遠端意圖改變時停止派送。
    label := GM_StableActionLabel(observed.kind)
    if label = "" || !GM_Value(observed,"identityVerified",false)
        return false
    allowed := (*) => GMHost_StableIntent(c) = "RUN" && GMU_HasKuroUi(c.install)
        && Floor((RC_UnixMs()+28800000)/86400000) = c.stableGateDay && !GMHost_GetManagedGameHwnd()
    hooks := {CanAct:allowed,InspectWindow:GMHost_InspectLauncherWindow,
        PrepareWindow:(hwnd,pid) => PrepareVerifiedWindowForInput(hwnd,pid,"官方啟動器" label),
        ClickPoint:(hwnd,x,y,pid) => ClickVerifiedWindowClientPoint(hwnd,x,y,pid,"官方啟動器" label,allowed)}
    ; 只記錄已通過兩次確認的按鈕與送出結果，不把帳號或整頁辨識內容寫入日誌。
    clicked := GMU_ClickLauncherVerified(c.install,observed.target,observed,hooks)
    if clicked && observed.kind = "play" {
        ; Steam 的派送程序常在顯示介面前退出。等待遊戲時以實際接收按鍵的
        ; 啟動器及其建立時間確認是否仍存活，沿用一次性的延長等待。
        c.stableEntryPid := observed.target.pid, c.stableEntryStarted := observed.target.started
    }
    WriteLog(c.install.provider " 庫洛啟動器 " observed.launcherVersion "：兩次確認「" label "」按鈕，位置="
        Round(observed.button.x) "," Round(observed.button.y)
        (clicked ? (observed.kind = "play" ? "，已點擊一次，等待遊戲視窗" : "，已點擊一次，等待更新進度") : "，安全檢查未通過，未確認點擊"))
    return clicked
}

GMHost_StableStartupAlive(c) {
    pid := GM_Value(c,"stableEntryPid",0), started := GM_Value(c,"stableEntryStarted",0)
    return pid > 0 && started > 0 && GMHost_ProcessStartMs(pid) = started
}

GM_PrepareCleanLauncherRestart(&detail := "") {
    global GM_CONTROLLER
    detail := ""
    c := GM_CONTROLLER
    if !IsObject(c)
        return true
    if c.state.cancelled || c.state.desiredState = "STOP" {
        detail := "STOP_OR_CANCELLED"
        return false
    }
    if !GM_Value(c.install,"identityVerified",false) || GM_Value(c.install,"gameRoot","") = "" {
        detail := "INSTALL_IDENTITY_UNVERIFIED"
        return false
    }
    expected := []
    for relative in ["\Wuthering Waves.exe","\Client\Binaries\Win64\Client-Win64-Shipping.exe"] {
        path := GMHost_CanonicalPath(c.install.gameRoot relative)
        if path = "" {
            detail := "EXPECTED_IMAGE_UNRESOLVED | " relative
            return false
        }
        expected.Push(StrLower(path))
    }
    try {
        loop 2 {
            for proc in ComObjGet("winmgmts:").ExecQuery("Select ProcessId, ExecutablePath From Win32_Process Where Name='Wuthering Waves.exe' OR Name='Client-Win64-Shipping.exe'") {
                path := GMHost_CanonicalPath(proc.ExecutablePath)
                if path = "" {
                    detail := "PROCESS_IMAGE_UNREADABLE | pid=" proc.ProcessId
                    return false
                }
                for target in expected {
                    if StrLower(path) = target {
                        detail := "GAME_PROCESS_STILL_ALIVE | pid=" proc.ProcessId " path=" path
                        return false
                    }
                }
            }
            if A_Index = 1
                DllCall("Sleep","UInt",250)
        }
        released := GM_ReleaseLaunchAttemptForRestart(c,true)
        if released
            WriteLog("已確認本輪遊戲退出；保存原任務／開服時間／命令進度，下一輪重新經啟動器啟動")
        else
            detail := "JOURNAL_RELEASE_REJECTED | cancelled=" c.state.cancelled " desired=" c.state.desiredState
                . " recoveryUncertain=" c.state.recoveryUncertain
        return released
    } catch as err {
        detail := "EXIT_VERIFICATION_FAILED | " err.Message
        WriteLog("啟動器重啟交接未完成：" err.Message,"WARN")
        return false
    }
}

GM_HandleRemoteIntent(state,command := 0) {
    global GM_CONTROLLER
    if !IsObject(GM_CONTROLLER)
        return {handled:false}
    return GM_ControllerRemoteIntent(GM_CONTROLLER,state,command)
}

GMHost_ProcessStartMs(pid) {
    processHandle := DllCall("OpenProcess","UInt",0x1000,"Int",false,"UInt",pid,"Ptr")
    if !processHandle
        return 0
    try {
        exitCode := 0
        if !DllCall("GetExitCodeProcess","Ptr",processHandle,"UInt*",&exitCode) || exitCode != 259
            return 0
        creation := Buffer(8), exitTime := Buffer(8), kernel := Buffer(8), user := Buffer(8)
        if !DllCall("GetProcessTimes","Ptr",processHandle,"Ptr",creation,"Ptr",exitTime,"Ptr",kernel,"Ptr",user)
            return 0
        return (NumGet(creation,0,"Int64") // 10000) - 11644473600000
    } finally DllCall("CloseHandle","Ptr",processHandle)
}

GMHost_JsonQuote(value) {
    value := StrReplace(value,"\","\\"), value := StrReplace(value,'"','\"')
    value := StrReplace(value,"`r","\r"), value := StrReplace(value,"`n","\n"), value := StrReplace(value,"`t","\t")
    return '"' value '"'
}

GMHost_WriteRequest(c,force := false) {
    if !IsObject(c.worker)
        return
    pinnedEvent := c.state.eventId
    if GM_Value(c,"maintenancePolicy","") = "skip_update_day" && Floor((c.state.expectedOpenAt+28800000-1)/86400000) < Floor((RC_UnixMs()+28800000)/86400000)
        pinnedEvent := ""
    key := c.state.remoteGeneration "|" c.launchEntry "|" c.forceRevision "|" pinnedEvent
    if !force && key = c.lastRequestKey
        return
    c.worker.generation += 1
    mode := GM_Value(c,"workerMode","observe")
    GM_RequireEnum(mode,"notice,install,observe")
    json := '{"schemaVersion":1,"requestId":' GMHost_JsonQuote(c.worker.requestId)
        . ',"generation":' c.worker.generation ',"launchEntry":' GMHost_JsonQuote(c.launchEntry)
        . ',"mode":' GMHost_JsonQuote(mode) ',"createdAtUtc":' GMHost_JsonQuote(FormatTime(A_NowUTC,"yyyy-MM-dd") "T" FormatTime(A_NowUTC,"HH:mm:ss") "Z")
        . ',"pinnedEventId":' GMHost_JsonQuote(pinnedEvent) ',"refreshRequestId":' GMHost_JsonQuote(String(c.forceRevision)) '}'
    GM_AtomicText(c.worker.requestPath,json)
    c.lastRequestKey := key
}

GMHost_StartWorker(c) {
    idBuffer := Buffer(16), textBuffer := Buffer(80)
    if DllCall("ole32\CoCreateGuid","Ptr",idBuffer,"Int") != 0
        throw Error("Cannot create maintenance request identity")
    DllCall("ole32\StringFromGUID2","Ptr",idBuffer,"Ptr",textBuffer,"Int",40)
    requestId := RegExReplace(StrGet(textBuffer),"[^A-Za-z0-9_-]","")
    session := RuntimeFiles_RuntimeDir("遊戲更新") "\" requestId
    DirCreate(session)
    ownerPid := DllCall("GetCurrentProcessId"), ownerStarted := GMHost_ProcessStartMs(ownerPid)
    if !ownerStarted
        throw Error("Cannot verify maintenance worker parent")
    worker := {requestId:requestId,session:session,requestPath:session "\request.json",outputPath:session "\snapshot.ini",
        stopPath:session "\stop",pid:0,started:0,generation:0,lastSeenTick:MonotonicTickMs()}
    c.worker := worker, c.sequence := 0, c.snapshot := 0, c.lastRequestKey := ""
    GMHost_WriteRequest(c,true)
    workerPath := A_ScriptDir "\GameMaintenanceWorker.exe"
    if !FileExist(workerPath)
        throw Error("Missing maintenance worker package")
    command := '"' workerPath
        . '" -RequestPath "' worker.requestPath '" -OutputPath "' worker.outputPath '" -StopPath "' worker.stopPath
        . '" -StateDirectory "' RuntimeFiles_GameMaintenanceDir() '" -ParentPid ' ownerPid ' -ParentStartUtc "' ownerStarted '"'
    Run(command,session,"Hide",&workerPid)
    worker.pid := workerPid, worker.started := GMHost_ProcessStartMs(workerPid)
    if !worker.started
        throw Error("Maintenance worker creation identity unavailable")
    WriteLog("版本更新背景查詢啟動 | pid=" worker.pid " request=" requestId)
    return worker
}

GMHost_WorkerAlive(worker) {
    if worker.pid <= 0 || worker.started <= 0 || GMHost_ProcessStartMs(worker.pid) != worker.started
        return false
    tick := MonotonicTickMs()
    if tick - worker.lastSeenTick <= 65000
        return true
    ; Foreground OCR can keep the parent away from ReadInput for over a minute.
    ; Check the producer's current, session-bound snapshot before declaring it
    ; dead. A cached consumer timestamp alone is not evidence the child stopped.
    try {
        now := RC_UnixMs()
        snapshot := GM_ReadWorkerSnapshot(worker.outputPath,worker.requestId,0,now,worker.session)
        generation := snapshot["meta"]["generation"]
        if generation <= 0 || generation > worker.generation
            return false
        worker.lastSeenTick := tick - Max(0,now-snapshot["meta"]["observedAtUtcMs"])
        return true
    } catch {
        return false
    }
}

GMHost_StopWorker(worker) {
    if !IsObject(worker)
        return
    ; Only signal our per-request path. Never taskkill all PowerShell/Steam.
    GM_ContainedPath(worker.stopPath,worker.session)
    GM_AtomicText(worker.stopPath,worker.requestId)
}

GMHost_ReadInput(c) {
    global RC_LAST_NONCE
    now := RC_UnixMs(), tick := MonotonicTickMs(), delta := Max(0,tick-c.tick)
    if Abs((now-c.lastUtcMs)-delta) > 120000
        c.clockUnstableAt := now, c.forceRevision += 1
    c.lastUtcMs := now, c.tick := tick
    desired := c.state.cancelled ? "STOP" : (RC_IsPaused() ? "PAUSE" : "RUN")
    desktopAvailable := GetInteractiveDesktopState().ok
    if desired = "RUN" && desktopAvailable {
        c.activeElapsed += delta, c.noProgressMs += delta
        if c.state.actionId != ""
            c.actionElapsedMs += delta
    }
    generation := Max(c.state.remoteGeneration,RC_LAST_NONCE)
    c.state.remoteGeneration := generation
    refreshId := IniReadSafe(c.cfgPath,"game_maintenance","refresh_request_id","")
    if refreshId != c.lastSettingsRefresh
        c.lastSettingsRefresh := refreshId, c.forceRevision += 1
    GMHost_WriteRequest(c)
    if IsObject(c.worker) && FileExist(c.worker.outputPath) {
        try {
            snapshot := GM_ReadWorkerSnapshot(c.worker.outputPath,c.worker.requestId,c.sequence,now,c.worker.session)
            c.snapshot := snapshot, c.sequence := snapshot["meta"]["sequence"], c.worker.lastSeenTick := tick
        }
    }
    notice := 0, upcomingNotice := 0, sourceState := "pending", noticeError := "", observation := {phase:"unknown",observedAt:0}
    if IsObject(c.snapshot) && now - c.snapshot["meta"]["observedAtUtcMs"] <= 60000 {
        snapshot := c.snapshot, n := snapshot["notice"], i := snapshot["install"], o := snapshot["observation"]
        sourceState := n["outcome"] = "ok" ? "valid" : n["outcome"], noticeError := n["errorCode"]
        upcomingNotice := GM_UpcomingFromSnapshot(n)
        if n["present"] = "1"
            notice := {eventId:n["eventId"],revision:n["revision"],startsAt:Number(n["startsAtUtcMs"]),expectedOpenAt:Number(n["expectedOpenAtUtcMs"]),
                checkedAt:n["checkedAtUtcMs"] = "" ? 0 : Number(n["checkedAtUtcMs"]),freshForRelease:n["freshForRelease"] = "1",sourceUrl:n["sourceUrl"],gameVersion:n["gameVersion"]}
        c.install := {provider:i["provider"],appId:i["appId"] = "" ? 0 : Integer(i["appId"]),gameRoot:i["gameRoot"],launcherPath:i["launcherPath"],
            fingerprint:i["fingerprint"],identityVerified:InStr(i["evidence"],"installation-files-verified") > 0,
            steamKuro:InStr(i["evidence"],"steam-kuro-launcher") > 0,
            kuroGames:InStr(i["evidence"],"kuro-games-aki") > 0,launchAdapterReady:false,updateAdapterReady:false}
        c.install.launchAdapterReady := GMHost_LauncherStartReady(c.install)
        ; 目前的自動化能力包含：精確啟動已驗證的 Steam／官方啟動器，
        ; 以及對官方啟動器受限右下角 ROI 的 OCR／實體滑鼠操作。
        c.install.updateAdapterReady := c.install.launchAdapterReady
        observation := {phase:o["phase"],observedAt:snapshot["meta"]["observedAtUtcMs"],progressPercent:o["progressPercent"],
            bytesDone:o["bytesDone"],bytesTotal:o["bytesTotal"],errorCode:o["errorCode"],detail:o["detail"],
            identityVerified:o["phase"] = "game_running" && o["gamePid"] != "",gamePid:o["gamePid"],gamePath:o["gamePath"]}
        progressToken := o["lastProgressAtUtcMs"] "|" o["phase"] "|" o["bytesDone"]
        if progressToken != c.lastProgressToken
            c.noProgressMs := 0, c.lastProgressToken := progressToken
        if c.clockUnstableAt && n["checkedAtUtcMs"] != "" && Number(n["checkedAtUtcMs"]) >= c.clockUnstableAt
            c.clockUnstableAt := 0
    }
    observation := GM_MergeObservations(observation,c.observation,now)
    input := {nowUtcMs:now,elapsedMs:c.activeElapsed,clockStable:c.clockUnstableAt = 0,desiredState:desired,remoteGeneration:generation,
        desktopAvailable:desktopAvailable,noticeState:sourceState,noticeErrorCode:noticeError,notice:notice,upcomingNotice:upcomingNotice,install:c.install,observation:observation,
        noProgressMs:c.noProgressMs,actionElapsedMs:c.actionElapsedMs,runCycle:GetCurrentServerCycleKey(),
        noticeCheckedAt:IsObject(c.snapshot) && c.snapshot["notice"]["checkedAtUtcMs"] != "" ? Number(c.snapshot["notice"]["checkedAtUtcMs"]) : 0,
        enabled:IniReadSafe(c.cfgPath,"game_maintenance","enabled","1") = "1",maintenancePolicy:GM_Value(c,"maintenancePolicy","legacy_wait_open"),requireLauncher:GM_Value(c,"requireLauncher",false),
        skipEventId:IniReadSafe(c.cfgPath,"game_maintenance","skip_event_id",""),delayEventId:IniReadSafe(c.cfgPath,"game_maintenance","override_event_id",""),
        delayUntilUtc:0}
    rawDelay := IniReadSafe(c.cfgPath,"game_maintenance","delay_until_utc","0")
    if RegExMatch(rawDelay,"^\d{1,15}$")
        input.delayUntilUtc := Integer(rawDelay)
    c.lastInput := input
    return input
}

GMHost_AdapterAccepted(install) {
    ; This acceptance file is created only after an authorized real provider test.
    ; Detection by itself, a mock launcher, or an old installed ACF never enables it.
    path := RuntimeFiles_GameMaintenanceDir() "\adapter-acceptance.ini"
    if !FileExist(path) || !install.identityVerified || install.launcherPath = ""
        return false
    section := install.provider
    if (IniReadSafe(path,section,"adapter_version","0") != "1" || IniReadSafe(path,section,"launch_verified","0") != "1"
        || StrLower(IniReadSafe(path,section,"launcher_path","")) != StrLower(install.launcherPath))
        return false
    try stamp := FileGetSize(install.launcherPath) "|" FileGetTime(install.launcherPath,"M")
    catch
        return false
    if stamp != IniReadSafe(path,section,"launcher_stamp","")
        return false
    if install.provider = "kuro" && IniReadSafe(path,section,"layout_verified","0") != "1"
        return false
    return true
}

GMHost_LauncherStartReady(install) {
    if !IsObject(install) || !GM_Value(install,"identityVerified",false)
        || GM_Value(install,"launcherPath","") = "" || !FileExist(install.launcherPath)
        return false
    canonical := GMHost_CanonicalPath(install.launcherPath)
    if canonical = "" || StrLower(canonical) != StrLower(install.launcherPath)
        return false
    SplitPath(canonical,&name)
    if install.provider = "steam"
        return StrLower(name) = "steam.exe" && GM_Value(install,"appId",0) = 3513350
    if install.provider = "kuro"
        return StrLower(name) = "launcher.exe"
    return false
}

GMHost_CanAct(action) {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    input := GMHost_ReadInput(c)
    if (input.desiredState != "RUN" || !input.desktopAvailable || !input.clockStable || input.remoteGeneration != action.expectedRemoteGeneration)
        return false
    decision := GM_Evaluate(c.state,input)
    return decision.overlay = "" && !InStr(",WAIT_OPEN,WAIT_NOTICE,WAIT_SERVER,STOPPED,NEEDS_ATTENTION,","," decision.phase ",",true)
        && decision.state.revision = action.expectedRevision
}

GMHost_ApplyEffect(action) {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    if action.type = "check_notice" {
        c.forceRevision += 1
        GMHost_WriteRequest(c)
    } else if action.type = "start_update" {
        action.expectedFingerprint := c.install.fingerprint
        hooks := {CanAct:GMHost_CanAct,ValidateInstall:GMHost_LauncherStartReady,
            PersistIntent:(*) => GM_LoadJournal(c.journalPath).actionStage = "intent",
            LaunchSteam:(path,appId,command) => GMHost_RunLauncher(path,command),LaunchKuro:(path,command) => GMHost_RunLauncher(path,command),
            ReadObservation:(*) => c.lastInput.observation}
        result := GMU_Start(c.install,action,hooks)
        if !result.ok
            throw Error(result.errorCode " " result.detail)
        c.actionElapsedMs := 0
        return result
    } else if action.type = "observe" {
        if MonotonicTickMs() - c.lastObserveTick >= 5000 {
            c.lastObserveTick := MonotonicTickMs()
            if c.state.phase = "WAIT_SERVER"
                GMHost_ObserveWaitingGame()
            else if GMU_HasKuroUi(c.install) && c.install.launchAdapterReady && !GMHost_GetManagedGameHwnd()
                GMHost_ObserveKuroLauncher()
        }
    } else if action.type = "stop"
        GM_Shutdown("stopped")
    return {ok:true}
}

GMHost_RunLauncher(path,command) {
    SplitPath(path,,&workingDirectory)
    WriteLog("啟動已驗證的原廠入口（尚未驗證遊戲就緒） | entry=" path)
    Run(command,workingDirectory,,&pid)
    return pid
}

GMHost_StopRecording() {
    ForceStopManagedScreenRecording("版本維護等待；正常封口，與直播程序隔離")
}

GMHost_RestoreScheduledTarget(target) {
    global CFG_FILE, SERVER_SCHEDULE_LIST, SERVER_SCHEDULE_INDEX, CURRENT_SERVER_TARGET
    if target = ""
        return false
    for index, name in SERVER_SCHEDULE_LIST {
        if name = target && !IsServerCompletedInCurrentCycle(name) {
            SERVER_SCHEDULE_INDEX := index, CURRENT_SERVER_TARGET := name
            IniWrite(index,CFG_FILE,"server_schedule","current_index")
            return true
        }
    }
    return false
}

GMHost_ReconcileSchedule(state) {
    global CURRENT_SERVER_TARGET, SERVER_SCHEDULE_ENABLED, SERVER_SCHEDULE_LIST
    if state.runCycle != GetCurrentServerCycleKey() {
        ClearRewardMonitorRuntimeState()
        LoadServerScheduleContext(true,false)
    }
    RefreshServerScheduleAfterStartupCommands()
    return {runCycle:GetCurrentServerCycleKey(),targetServer:CURRENT_SERVER_TARGET,
        allCompleted:SERVER_SCHEDULE_ENABLED && SERVER_SCHEDULE_LIST.Length > 0 && CURRENT_SERVER_TARGET = ""}
}

GMHost_Publish(decision) {
    global GM_CONTROLLER, MAIL_NOTIFY_ENABLED
    WriteStep("遊戲版本維護",decision.phase (decision.overlay != "" ? "／" decision.overlay : "") "｜" decision.detail,
        decision.errorCode != "" ? "WARN" : "INFO")
    if MAIL_NOTIFY_ENABLED && IsObject(GM_CONTROLLER) {
        try GM_NotifyStage(GM_CONTROLLER.state,GM_CONTROLLER.journalPath,decision,SendGameMaintenanceNotifyMail)
        catch as err
            WriteLog("版本維護通知未完成：" err.Message,"WARN")
    }
}

GM_PublicStatusJson() {
    global GM_CONTROLLER
    if !IsObject(GM_CONTROLLER)
        return "null"
    c := GM_CONTROLLER
    GMHost_RefreshPublicNotice(c)
    return GM_BuildPublicJson(c.state,c.lastDecision,c.lastInput,RC_UnixMs())
}

GM_RequestNoticeRefresh() {
    global GM_CONTROLLER
    if IsObject(GM_CONTROLLER)
        GMHost_RefreshPublicNotice(GM_CONTROLLER)
}

GMHost_RefreshPublicNotice(c) {
    ; Passive refresh after the normal/ready gate has released. Never tick the
    ; effect-producing controller, pin a task, or start an updater/game here.
    if !GMHost_OwnsNoticePreview(c) || !IsObject(c.lastInput) || IsObject(GM_Value(c,"noticePreview",0))
        return
    refreshId := IniReadSafe(c.cfgPath,"game_maintenance","refresh_request_id","")
    tick := MonotonicTickMs()
    probe := {state:GM_DefaultState(),worker:0,forceRevision:1,launchEntry:c.launchEntry,lastRequestKey:"",workerMode:"notice",startedTick:tick}
    previousCritical := Critical("On")
    try {
        if !GMHost_OwnsNoticePreview(c) || IsObject(GM_Value(c,"noticePreview",0))
            || refreshId = GM_Value(c,"lastSettingsRefresh","") || tick-GM_Value(c,"lastPreviewAttempt",-60000) < 60000
            return
        c.lastSettingsRefresh := refreshId, c.lastPreviewAttempt := tick
        c.noticePreview := probe
        c.lastInput.noticeState := "pending", c.lastInput.noticeErrorCode := ""
    } finally Critical(previousCritical)
    try {
        probe.worker := GMHost_StartWorker(probe)
        previousCritical := Critical("On")
        try {
            armed := GMHost_OwnsNoticePreview(c,probe)
            if armed {
                probe.timer := (*) => GMHost_PollNoticePreview(c,probe)
                SetTimer(probe.timer,500)
            }
        } finally Critical(previousCritical)
        if !armed
            GMHost_StopNoticePreview(c,probe)
    } catch as err {
        previousCritical := Critical("On")
        try {
            if GMHost_OwnsNoticePreview(c,probe)
                c.lastInput.noticeState := "unavailable", c.lastInput.noticeErrorCode := "NOTICE_REFRESH_START_FAILED"
        } finally Critical(previousCritical)
        GMHost_StopNoticePreview(c,probe)
        WriteLog("公告只讀重查啟動失敗：" err.Message,"WARN")
    }
}

GMHost_OwnsNoticePreview(c,probe := 0) {
    global GM_CONTROLLER
    return GM_CONTROLLER = c && !c.active && !c.state.cancelled
        && (!IsObject(probe) || GM_Value(c,"noticePreview",0) = probe)
}

GMHost_PollNoticePreview(c,probe) {
    if !GMHost_OwnsNoticePreview(c,probe) {
        GMHost_StopNoticePreview(c,probe)
        return
    }
    try {
        snapshot := GM_ReadWorkerSnapshot(probe.worker.outputPath,probe.worker.requestId,0,RC_UnixMs(),probe.worker.session)
        n := snapshot["notice"]
        if n["outcome"] != "pending" {
            upcoming := GM_UpcomingFromSnapshot(n)
            ; If today became a maintenance day while farming was running,
            ; report the announcement without retroactively taking over it.
            if n["present"] = "1"
                upcoming := {eventId:n["eventId"],gameVersion:n["gameVersion"],startsAt:Number(n["startsAtUtcMs"]),
                    expectedOpenAt:Number(n["expectedOpenAtUtcMs"]),sourceUrl:n["sourceUrl"]}
            previousCritical := Critical("On")
            try {
                committed := GMHost_OwnsNoticePreview(c,probe)
                if committed {
                    c.lastInput.noticeState := n["outcome"] = "ok" ? "valid" : n["outcome"]
                    c.lastInput.noticeErrorCode := n["errorCode"]
                    ; A failed query with no cache must not erase known evidence.
                    if n["outcome"] = "ok" || IsObject(upcoming) {
                        c.lastInput.noticeCheckedAt := n["checkedAtUtcMs"] = "" ? 0 : Number(n["checkedAtUtcMs"])
                        c.lastInput.upcomingNotice := upcoming
                    }
                }
            } finally Critical(previousCritical)
            GMHost_StopNoticePreview(c,probe)
            if committed
                WriteLog("公告只讀重查完成：" n["outcome"] "；結果隨既有心跳回報，未更動執行流程")
            return
        }
    }
    if MonotonicTickMs()-probe.startedTick >= 30000 || !GMHost_WorkerAlive(probe.worker) {
        previousCritical := Critical("On")
        try {
            if GMHost_OwnsNoticePreview(c,probe)
                c.lastInput.noticeState := "unavailable", c.lastInput.noticeErrorCode := "NOTICE_REFRESH_TIMEOUT"
        } finally Critical(previousCritical)
        GMHost_StopNoticePreview(c,probe)
    }
}

GMHost_StopNoticePreview(c,probe := 0) {
    worker := 0
    previousCritical := Critical("On")
    try {
        if !IsObject(probe)
            probe := GM_Value(c,"noticePreview",0)
        if !IsObject(probe)
            return
        if GM_Value(c,"noticePreview",0) = probe
            c.noticePreview := 0
        if IsObject(GM_Value(probe,"timer",0)) {
            SetTimer(probe.timer,0)
            probe.timer := 0
        }
        if IsObject(probe.worker) && !GM_Value(probe.worker,"previewStopSent",false) {
            worker := probe.worker
            worker.previewStopSent := true
        }
    } finally Critical(previousCritical)
    if IsObject(worker)
        try GMHost_StopWorker(worker)
}

GM_ValidateRemoteSettings(settings) {
    global GM_CONTROLLER, CFG_FILE
    state := IsObject(GM_CONTROLLER) ? GM_CONTROLLER.state : GM_DefaultState()
    return GM_ValidateMaintenanceSettings(settings,GM_ReadMaintenanceSettings(CFG_FILE),state,RC_UnixMs())
}

GM_StartInstallProbe(guiState) {
    global GM_CONTROLLER
    GM_StopInstallProbe(guiState)
    entry := Trim(guiState.edWu.Value)
    if !GM_IsValidGameLaunchEntry(entry) {
        guiState.maintenanceProvider.Text := "請先選擇有效 .exe、.lnk、Steam .url 或 steam://run/3513350"
        return
    }
    if IsObject(GM_CONTROLLER) && IsObject(GM_CONTROLLER.worker) && GMHost_WorkerAlive(GM_CONTROLLER.worker) {
        if entry != GM_CONTROLLER.launchEntry {
            guiState.maintenanceProvider.Text := "流程正在使用既有入口；請停止後再偵測不同入口，避免影響正在更新的遊戲。"
            return
        }
        GM_CONTROLLER.forceRevision += 1
        GMHost_WriteRequest(GM_CONTROLLER)
        guiState.maintenanceProbe := GM_CONTROLLER
        guiState.maintenanceProbeOwned := false
    } else {
        c := {state:GM_DefaultState(),worker:0,forceRevision:0,launchEntry:entry,lastRequestKey:"",workerMode:"install"}
        try c.worker := GMHost_StartWorker(c)
        catch as err {
            guiState.maintenanceProvider.Text := "只讀偵測未完成：" err.Message
            return
        }
        guiState.maintenanceProbe := c, guiState.maintenanceProbeOwned := true
    }
    guiState.maintenanceProbeStarted := MonotonicTickMs()
    guiState.maintenanceProvider.Text := "只讀辨識中…不會啟動 Steam、遊戲或下載更新。"
    guiState.maintenanceProbeTimer := (*) => GM_PollInstallProbe(guiState)
    SetTimer(guiState.maintenanceProbeTimer,500)
}

GM_PollInstallProbe(guiState) {
    if GM_Value(guiState,"done",false) {
        GM_StopInstallProbe(guiState)
        return
    }
    worker := guiState.maintenanceProbe.worker
    try {
        snapshot := GM_ReadWorkerSnapshot(worker.outputPath,worker.requestId,0,RC_UnixMs(),worker.session)
        guiState.maintenanceProvider.Text := GM_InstallSummary(snapshot["install"])
        GM_StopInstallProbe(guiState)
        return
    }
    if MonotonicTickMs() - guiState.maintenanceProbeStarted > 15000 {
        guiState.maintenanceProvider.Text := "只讀辨識逾時，來源仍未確認；未啟動任何遊戲。"
        GM_StopInstallProbe(guiState)
    }
}

GM_StopInstallProbe(guiState) {
    if IsObject(GM_Value(guiState,"maintenanceProbeTimer",0))
        SetTimer(guiState.maintenanceProbeTimer,0)
    if GM_Value(guiState,"maintenanceProbeOwned",false) && IsObject(GM_Value(guiState,"maintenanceProbe",0))
        try GMHost_StopWorker(guiState.maintenanceProbe.worker)
    guiState.maintenanceProbe := 0, guiState.maintenanceProbeOwned := false
}

; 只在送出連接點擊的最後一道守門呼叫。平日由登入流程限制同一畫面只點一次，
; 維護接續則沿用舊日誌欄位，讓已記錄過輸入的舊工作階段也不會重送。
GM_MarkConnectAttempt(hwnd) {
    global GM_CONTROLLER
    global REMOTE_SERVER_SWITCH_PENDING, REMOTE_UPDATE_RESTART_NONCE, __RESTART_IN_PROGRESS, EXITING_FROM_TRAY
    if !IsObject(GM_CONTROLLER)
        return false
    c := GM_CONTROLLER
    previousCritical := Critical("On")
    try {
        ; 網頁命令可能已受理，但切服／更新計時器尚未執行，這時舊區服的 OCR 已失效。
        if REMOTE_SERVER_SWITCH_PENDING || REMOTE_UPDATE_RESTART_NONCE || __RESTART_IN_PROGRESS || EXITING_FROM_TRAY
            return false
        if !hwnd || GMHost_StableIntent(c) != "RUN" || !GetInteractiveDesktopState().ok
            || c.state.phase = "SKIPPED_UPDATE_DAY" || GMHost_GetManagedGameHwnd() != hwnd
            return false
        if !c.managed {
            ; 跨日查公告可能耗時，不能在最後輸入區段做；回到前置流程重新確認。
            if Floor((RC_UnixMs()+28800000)/86400000) != GM_Value(c,"stableGateDay",-1)
                return false
            return true
        }
        decision := GM_Evaluate(c.state,GMHost_ReadInput(c))
        if !GM_LoginActionAllowed(decision) || c.loginScheduleKey != GMHost_ScheduleKey(c)
            || c.state.f11InputAttempted
            return false
        identity := GMHost_GameIdentityKey(hwnd)
        if identity = ""
            return false
        c.state := decision.state
        c.state.f11OkwwIdentity := identity
        c.state.f11InputAttempted := true
        try GM_ControllerSave(c,true)
        catch
            return false
        return true
    } finally Critical(previousCritical)
}

GM_BeforeConnect() {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    if !IsObject(c) || GMHost_StableIntent(c) != "RUN" || c.state.phase = "SKIPPED_UPDATE_DAY"
        return false
    ; 公告門檻或維護畫面有變動時，放棄舊畫面，不能憑先前截圖繼續點。
    if !c.managed && !GMHost_RecheckStableDay(c).ok
        return false
    if c.managed && c.state.f11InputAttempted
        return false
    if !GM_WaitForLoginGate(true) || GM_GameMaintenanceProbe(GetWutheringGameHwnd(),true)
        return false
    return GMHost_StableIntent(c) = "RUN" && (!c.managed || !c.state.f11InputAttempted)
}

GMHost_ScheduleKey(c) {
    return c.state.runCycle "|" c.state.targetServer
}

GM_LoginScheduleToken() {
    global GM_CONTROLLER
    return IsObject(GM_CONTROLLER) ? GM_CONTROLLER.intentRevision "|" GMHost_ScheduleKey(GM_CONTROLLER) : ""
}

GM_ConfirmLoginSchedule(token) {
    global GM_CONTROLLER
    if IsObject(GM_CONTROLLER) && token = GM_LoginScheduleToken()
        GM_CONTROLLER.loginScheduleKey := GMHost_ScheduleKey(GM_CONTROLLER)
}

GM_WaitForLoginGate(checkSchedule := false, updateUi := false) {
    global GM_CONTROLLER
    if !IsObject(GM_CONTROLLER) || !GM_CONTROLLER.managed
        return true
    c := GM_CONTROLLER
    loop {
        decision := GM_ControllerTick(c)
        if decision.phase = "STOPPED"
            return false
        if GM_LoginActionAllowed(decision,updateUi) && GMHost_GetManagedGameHwnd() {
            if !checkSchedule || c.loginScheduleKey = GMHost_ScheduleKey(c)
                return true
            ; 連接前若收到新的切服命令，必須重新確認目標，不能沿用早先的 OCR 結果。
            hwnd := GMHost_GetManagedGameHwnd()
            revision := c.intentRevision, scheduleKey := GMHost_ScheduleKey(c)
            if hwnd && IsLoginScreenByOcr(hwnd) && TrySelectScheduledServer(hwnd) {
                if c.intentRevision = revision && GMHost_ScheduleKey(c) = scheduleKey {
                    c.loginScheduleKey := scheduleKey
                    continue ; recheck fresh notice/time after slow OCR
                }
            } else if c.loginScheduleKey = "" && hwnd && WaitEscMenuOCR(hwnd,2) {
                ; First entry was already at the main screen; preserve its initial schedule.
                if c.intentRevision = revision && GMHost_ScheduleKey(c) = scheduleKey
                    c.loginScheduleKey := scheduleKey
            } else
                GMHost_Publish(GM_Decision(GM_CopyState(c.state),"NEEDS_ATTENTION","none","LOGIN_SCHEDULE_UNCONFIRMED","排程已變更；尚未驗證目標伺服器，不點擊連接"))
        }
        DllCall("Sleep","UInt",1000)
    }
}

GMHost_ReadGameCandidate(hwnd) {
    result := {hwnd:hwnd,pid:0,started:0,path:"",valid:false}
    try {
        result.pid := WinGetPID("ahk_id " hwnd), result.started := GMHost_ProcessStartMs(result.pid)
        result.path := GMHost_CanonicalPath(WinGetProcessPath("ahk_id " hwnd))
        root := DllCall("user32\GetAncestor","Ptr",hwnd,"UInt",2,"Ptr")
        WinGetPos(,,&width,&height,"ahk_id " hwnd)
        result.valid := root = hwnd && WinGetClass("ahk_id " hwnd) = "UnrealWindow"
            && (WinGetMinMax("ahk_id " hwnd) = -1 || (width >= 500 && height >= 280))
    }
    return result
}

GMHost_GetManagedGameHwnd() {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    if !IsObject(c) || !GM_Value(c.install,"identityVerified",false) || GM_Value(c.install,"gameRoot","") = ""
        return 0
    expected := GMHost_CanonicalPath(c.install.gameRoot "\Client\Binaries\Win64\Client-Win64-Shipping.exe")
    ; 首次下載時遊戲本體可以尚未存在。下載完成後仍須是原先選定的實體路徑。
    if expected = "" || (GM_Value(c.install,"steamKuro",false)
        && expected != c.install.gameRoot "\Client\Binaries\Win64\Client-Win64-Shipping.exe")
        return 0
    candidates := []
    for hwnd in WinGetList("ahk_exe Client-Win64-Shipping.exe ahk_class UnrealWindow")
        candidates.Push(GMHost_ReadGameCandidate(hwnd))
    identity := GM_SelectGameIdentity(candidates,expected,c.gameIdentity)
    if !IsObject(identity)
        return 0
    c.gameIdentity := identity
    return identity.hwnd
}

GMHost_GameIdentityKey(hwnd) {
    global GM_CONTROLLER
    if !GM_IsManagedUpdateDay()
        return String(hwnd)
    if GMHost_GetManagedGameHwnd() != hwnd
        return ""
    identity := GM_CONTROLLER.gameIdentity
    return identity.pid "|" identity.started "|" identity.hwnd "|" StrLower(identity.path)
}

GMHost_CanonicalPath(path) {
    handle := DllCall("CreateFileW","Str",path,"UInt",0,"UInt",7,"Ptr",0,"UInt",3,"UInt",0x02000000,"Ptr",0,"Ptr")
    if handle = -1 || !handle
        return ""
    try {
        resultBuffer := Buffer(65536)
        count := DllCall("GetFinalPathNameByHandleW","Ptr",handle,"Ptr",resultBuffer,"UInt",32768,"UInt",0,"UInt")
        if !count || count >= 32768
            return ""
        value := StrGet(resultBuffer)
        if SubStr(value,1,8) = "\\?\UNC\"
            return "\\" SubStr(value,9)
        return SubStr(value,1,4) = "\\?\" ? SubStr(value,5) : value
    } finally DllCall("CloseHandle","Ptr",handle)
}

GMHost_InspectLauncherWindow(hwnd) {
    global GM_CONTROLLER
    result := {pid:0,hwnd:hwnd,started:0,path:"",identityVerified:false,foregroundVerified:false,desktopAvailable:false,
        visible:false,enabled:false,owner:0}
    try {
        result.pid := WinGetPID("ahk_id " hwnd), result.path := GMHost_CanonicalPath(WinGetProcessPath("ahk_id " hwnd))
        result.started := GMHost_ProcessStartMs(result.pid)
        result.identityVerified := result.started > 0 && GMU_IsLauncherProcessPath(GM_CONTROLLER.install,result.path)
        result.visible := !!DllCall("IsWindowVisible","Ptr",hwnd)
        result.enabled := !!DllCall("IsWindowEnabled","Ptr",hwnd)
        result.owner := DllCall("GetWindow","Ptr",hwnd,"UInt",4,"Ptr")
        result.desktopAvailable := GetInteractiveDesktopState().ok
        result.foregroundVerified := GetForegroundRelationToTarget(hwnd) = "exact"
    }
    return result
}

; 只列出這套安裝的可見啟動器；若多個主窗或模態視窗並存，交給選擇器拒絕。
GMHost_VisibleLaunchers() {
    candidates := []
    for exe in ["launcher.exe","launcher_main.exe"] {
        for hwnd in WinGetList("ahk_exe " exe) {
            info := GMHost_InspectLauncherWindow(hwnd)
            if info.visible && info.identityVerified
                candidates.Push(info)
        }
    }
    return candidates
}

GMHost_CloseReturnedWindow(target) {
    ; 只對目前仍屬於原 PID 的視窗要求關閉，不變更焦點、不關閉背景的其他遊戲。
    selector := "ahk_id " target.hwnd " ahk_pid " target.pid
    if !WinExist(selector)
        return false
    WinClose(selector)
    return true
}

GMHost_DismissAfterGameExit() {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    if !IsObject(c) || !IsObject(GM_Value(c,"gameIdentity",0))
        return
    try {
        ops := {Now:MonotonicTickMs,Wait:RawSleep,GameClosed:(*)=>!ProcessExist("Client-Win64-Shipping.exe"),
            List:GMHost_VisibleLaunchers,Inspect:GMHost_InspectLauncherWindow,Close:GMHost_CloseReturnedWindow}
        result := GMU_DismissReturnedLauncher(c.install,ops)
        WriteLog("遊戲退出後收起庫洛啟動器：" result, (result = "blocked" || result = "still_visible") ? "WARN" : "INFO")
    } catch as err
        WriteLog("無法安全關閉庫洛啟動器，保留視窗：" err.Message,"WARN")
}

GMHost_KuroLayout(install,uiPath := "") {
    filePath := RuntimeFiles_GameMaintenanceDir() "\adapter-acceptance.ini"
    version := FileGetVersion(uiPath != "" ? uiPath : install.launcherPath)
    if FileExist(filePath) && version = IniReadSafe(filePath,"kuro","launcher_version","") {
        layout := {verified:true,launcherVersion:version,source:"accepted-device-layout",button:{},status:{}}
        valid := true
        for region in ["button","status"] {
            for coord in ["left","top","right","bottom"] {
                raw := IniReadSafe(filePath,"kuro",region "_" coord,"")
                if !RegExMatch(raw,"^(?:0(?:\.\d+)?|1(?:\.0+)?)$") {
                    valid := false
                    break
                }
                layout.%region%.%coord% := Number(raw)
            }
            if !valid || layout.%region%.left >= layout.%region%.right || layout.%region%.top >= layout.%region%.bottom {
                valid := false
                break
            }
        }
        if valid
            return layout
    }
    return GMU_DefaultKuroLayout(version)
}

; 使用同一張已驗證的畫面重讀右下角，不重抓螢幕，也不建立額外圖檔。
; 裁切僅改變 OCR 的輸入範圍；座標加回偏移，再用原客戶區比例及唯一按鈕規則判定。
GMHost_ReadKuroPlayRegion(frame,engine,identity) {
    roi := identity.layout.button
    left := Ceil(frame.width*roi.left), top := Ceil(frame.height*roi.top)
    width := Floor(frame.width*roi.right)-left, height := Floor(frame.height*roi.bottom)-top
    ; Steam 3.2.0.3 的細字以兩倍尺寸補讀，算回原客戶區的點擊位置。
    zoom := identity.launcherVersion = "3.2.0.3" ? 2 : 1
    image := ImagePutEncodedBuffer({Buffer:frame,crop:[left,top,width,height],scale:zoom},"png")
    raw := engine.ocr_from_binary(image,image.Size,0,true)
    blocks := []
    for block in raw {
        if block.HasOwnProp("boxPoint") && block.boxPoint.Length >= 3
            blocks.Push({text:block.text,left:left+block.boxPoint[1].x/zoom,top:top+block.boxPoint[1].y/zoom,
                right:left+block.boxPoint[3].x/zoom,bottom:top+block.boxPoint[3].y/zoom})
    }
    return GMU_ClassifyLauncher(blocks,identity)
}

GMHost_ReadKuroObservation() {
    global GM_CONTROLLER, TOOLTIP_UNTIL_TICK
    c := GM_CONTROLLER, install := c.install, unknown := {phase:"unknown",observedAt:RC_UnixMs()}
    if !GMU_HasKuroUi(install) || !GMHost_LauncherStartReady(install)
        return unknown
    target := GMU_SelectLauncherWindow(GMHost_VisibleLaunchers())
    if !IsObject(target)
        return unknown
    try {
        layout := GMHost_KuroLayout(install,target.path)
        if !IsObject(layout)
            return unknown
        captureReason := ""
        if !PrepareVerifiedWindowForInput(target.hwnd,target.pid,"版本更新器畫面辨識",&captureReason) {
            unknown.detail := "官方更新器無法取得可見前景畫面：" captureReason
            return unknown
        }
        prepared := GMHost_InspectLauncherWindow(target.hwnd)
        if (prepared.pid != target.pid || prepared.started != target.started || !prepared.identityVerified || !prepared.foregroundVerified) {
            unknown.detail := "官方更新器前景身分在擷取前已改變"
            return unknown
        }
        WinGetClientPos(&captureX,&captureY,&captureW,&captureH,"ahk_id " target.hwnd)
        if (captureW < 300 || captureH < 160) {
            unknown.detail := "官方更新器客戶區尺寸無效：" captureW "x" captureH
            return unknown
        }
        ; 官方啟動器內容由 GPU/WebView 繪製，背景 Window/PrintWindow 擷取可能只得到
        ; 空殼。僅在精確 PID/路徑/前景驗證通過後擷取實際螢幕客戶區，OCR 與後續
        ; 實體滑鼠點擊才能看見同一個使用者畫面。
        ; 收起腳本自身的提示，避免游標停在按鈕旁時遮擋文字。長時間下載期間
        ; 每個樣本直接使用記憶體 PNG，不必反覆寫入及刪除暫存截圖。
        if TOOLTIP_UNTIL_TICK
            ClearTipIfMatched(TOOLTIP_UNTIL_TICK)
        frame := ImagePutBuffer({Screenshot:[captureX,captureY,captureW,captureH]})
        image := ImagePutEncodedBuffer({Buffer:frame},"png"), blocks := []
        if !IsObject(c.ocrEngine)
            c.ocrEngine := RapidOcr()
        ocrStart := MonotonicTickMs()
        rawBlocks := c.ocrEngine.ocr_from_binary(image,image.Size,0,true)
        for block in rawBlocks {
            if block.HasOwnProp("boxPoint") && block.boxPoint.Length >= 3
                blocks.Push({text:block.text,left:block.boxPoint[1].x,top:block.boxPoint[1].y,right:block.boxPoint[3].x,bottom:block.boxPoint[3].y})
        }
        ; provider 描述眼前的庫洛介面，派送途徑仍由 install.provider 決定。
        identity := {key:target.pid ":" target.started ":" target.hwnd,provider:"kuro",verified:true,clientWidth:frame.width,clientHeight:frame.height,
            steamKuro:install.provider = "steam" && GM_Value(install,"steamKuro",false),
            launcherVersion:layout.launcherVersion,layout:layout}
        classified := GMU_ClassifyLauncher(blocks,identity)
        if GM_Value(classified,"retryPlayRegion",false) {
            retry := GMHost_ReadKuroPlayRegion(frame,c.ocrEngine,identity)
            ; 裁切畫面只補讀右下角，不可單憑局部文字確認彈窗或重啟啟動器。
            if InStr(",play,update,download,resume,downloading,installing,verifying,","," retry.kind ",",true)
                classified := retry
        }
        ; 保留完整 Medium。只扣除當次實際推論時間，視窗失焦及其他等待不算推論。
        elapsed := MonotonicTickMs() - ocrStart
        ; 任一辨識階段若換了程序、失焦或客戶區尺寸改變，捨棄整次樣本。
        after := GMHost_InspectLauncherWindow(target.hwnd)
        if !GMU_TargetMatchesLauncher(install,target,after) || !after.foregroundVerified
            return unknown
        WinGetClientPos(&currentX,&currentY,&currentW,&currentH,"ahk_id " target.hwnd)
        if currentW != captureW || currentH != captureH || currentX != captureX || currentY != captureY
            return unknown
        ; 慢速結果不可直接觸發點擊。現場重取同一按鈕，逾時或文字變動就丟棄樣本。
        if IsObject(classified.button) && elapsed >= 4000 {
            if elapsed > 90000 || !GM_OcrButtonUnchanged(frame,
                ImagePutBuffer({Screenshot:[captureX,captureY,captureW,captureH]}),classified.button)
                || !WinActive("ahk_id " target.hwnd)
                return unknown
            WriteLog("庫洛啟動器 Medium OCR 耗時 " elapsed " ms，已重新擷取並核對按鈕")
        }
        phase := InStr(",update,download,resume,play,confirm,launcher_update,launcher_restart,","," classified.kind ",",true) ? "unknown" : classified.kind
        if classified.kind = "play"
            phase := "update_ready"
        return {phase:phase,progressPercent:classified.percent,observedAt:RC_UnixMs(),identityVerified:true,
            detail:classified.evidence,errorCode:classified.kind = "error" ? "KURO_UPDATE_ERROR" : "",target:target,button:classified.button,kind:classified.kind,
            launcherVersion:layout.launcherVersion,identityKey:identity.key,ocrMs:elapsed}
    } catch as err {
        unknown.detail := "官方更新器觀察失敗：" err.Message
        return unknown
    }
}

GMHost_PersistUpdaterUi(action) {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    if c.state.updaterUiActionId = action.actionId
        return false
    c.state.updaterUiActionId := action.actionId, c.state.updaterUiActionStage := "intent"
    try GM_ControllerSave(c,true)
    catch
        return false
    return true
}

GMHost_ObserveKuroLauncher() {
    global GM_CONTROLLER
    c := GM_CONTROLLER, observed := GMHost_ReadKuroObservation()
    if GM_Value(observed,"kind","") = "" {
        c.lastKuroButton := 0
        c.observation := observed
        return
    }
    token := observed.phase "|" GM_Value(observed,"progressPercent","")
    if token != GM_Value(c,"lastKuroProgress","")
        c.noProgressMs := 0, c.lastKuroProgress := token
    c.observation := observed
    if !IsObject(observed.button) || GM_StableActionLabel(observed.kind) = "" {
        c.lastKuroButton := 0
        return
    }
    tick := MonotonicTickMs()
    candidate := GM_StableButtonSample(observed)
    c.lastKuroButton := GMU_ConfirmMaintenance(GM_Value(c,"lastKuroButton",0),candidate,tick,String(tick))
    if !c.lastKuroButton.confirmed
        return
    id := c.state.eventId ":kuro:" observed.identityKey ":" observed.launcherVersion ":" observed.kind
    if id = c.state.updaterUiActionId
        return
    action := {type:"click_" observed.kind,actionId:id,button:observed.button,expectedRevision:c.state.revision,
        expectedRemoteGeneration:c.state.remoteGeneration}
    safeInput := {CanAct:GMHost_CanAct,InspectWindow:GMHost_InspectLauncherWindow,
        PrepareWindow:(hwnd,pid) => PrepareVerifiedWindowForInput(hwnd,pid,"版本更新器安全操作"),
        ClickPoint:(hwnd,x,y,pid) => ClickVerifiedWindowClientPoint(hwnd,x,y,pid,"版本更新器安全操作")}
    target := observed.target
    if !GMHost_CanAct(action) || !GMHost_PersistUpdaterUi(action)
        return
    clicked := GMU_ClickLauncherVerified(c.install,target,action,safeInput)
    c.state.updaterUiActionStage := "observed"
    GM_ControllerSave(c,true)
    if !clicked
        c.observation := {phase:"error",observedAt:RC_UnixMs(),errorCode:"KURO_INPUT_UNVERIFIED",detail:"官方更新器未能安全接收輸入；不重複點擊"}
    else {
        ; A click is an attempt only. The next independent capture proves a stage change.
        c.observation := {phase:"queued",observedAt:RC_UnixMs(),detail:"已嘗試更新器按鈕，等待後置畫面確認",identityVerified:true}
        WriteLog("官方更新器按鈕已嘗試；尚未宣告下載／登入成功 | action=" id)
    }
}

GM_GameMaintenanceProbe(hwnd,force := false,attempt := 0) {
    global GM_CONTROLLER, GM_GAME_MAINTENANCE_HIT
    if !IsObject(GM_CONTROLLER) || !hwnd
        return false
    c := GM_CONTROLLER, tick := MonotonicTickMs(), probeRevision := c.intentRevision
    if !force && tick - c.lastGameCaptureTick < 3000
        return GM_GAME_MAINTENANCE_HIT
    c.lastGameCaptureTick := tick
    if !GetInteractiveDesktopState().ok
        return false
    try {
        pid := 0, class := "", reason := ""
        if !GetWutheringWindowIdentity(hwnd,&pid,&class,&reason)
            return false
        identityKey := GMHost_GameIdentityKey(hwnd)
        if identityKey = ""
            return false
        frame := ImagePutBuffer("ahk_id " hwnd)
        temp := RuntimeFiles_NewImagePath("game_maintenance")
        try {
            ImagePutFile(frame,temp)
            if !IsObject(c.ocrEngine)
                c.ocrEngine := RapidOcr()
            blocks := c.ocrEngine.ocr_from_file(temp,,true), normalized := []
        } finally {
            if FileExist(temp)
                FileDelete(temp)
        }
        if !(blocks is Array)
            return false
        for block in blocks {
            if block.HasOwnProp("boxPoint") && block.boxPoint.Length >= 3
                normalized.Push({text:block.text,left:block.boxPoint[1].x,top:block.boxPoint[1].y,right:block.boxPoint[3].x,bottom:block.boxPoint[3].y})
        }
        actualPid := 0, actualClass := "", reason := ""
        if !GetWutheringWindowIdentity(hwnd,&actualPid,&actualClass,&reason) || actualPid != pid
            || GMHost_GameIdentityKey(hwnd) != identityKey || c.intentRevision != probeRevision
            return false
        identity := {key:identityKey ":" class,provider:c.install.provider,clientWidth:frame.width,clientHeight:frame.height,verified:true}
        candidate := GMU_ClassifyMaintenance(normalized,identity)
        c.maintenanceEvidence := GMU_ConfirmMaintenance(c.maintenanceEvidence,candidate,tick,String(tick))
        if candidate.confirmed && !c.maintenanceEvidence.confirmed && attempt = 0 {
            DllCall("Sleep","UInt",300)
            return GM_GameMaintenanceProbe(hwnd,true,1)
        }
        if c.maintenanceEvidence.confirmed {
            GM_GAME_MAINTENANCE_HIT := true
            c.active := true, c.managed := true
            c.observation := {phase:"maintenance",confirmed:true,identityVerified:true,observedAt:RC_UnixMs()}
            c.state.phase := "WAIT_SERVER", c.state.lastObserveElapsedMs := c.activeElapsed
            GM_ControllerSave(c,true)
            return true
        }
        GM_GAME_MAINTENANCE_HIT := false
    } catch as err {
        c.maintenanceEvidence := 0
        WriteLog("維護畫面查詢失敗；未視為維護或成功：" err.Message,"WARN")
    }
    return false
}

GMHost_ObserveWaitingGame() {
    global GM_CONTROLLER
    revision := GM_CONTROLLER.intentRevision
    hwnd := GetWutheringGameHwnd()
    if !hwnd
        return
    identityKey := GMHost_GameIdentityKey(hwnd)
    if identityKey = ""
        return
    if GM_GameMaintenanceProbe(hwnd,true)
        return
    if WaitEscMenuOCR(hwnd,2) && GMHost_GameIdentityKey(hwnd) = identityKey && GM_CONTROLLER.intentRevision = revision {
        GM_CONTROLLER.observation := {phase:"game_ready",identityVerified:true,stable:true,observedAt:RC_UnixMs()}
    } else if IsLoginScreenByOcr(hwnd) && GMHost_GameIdentityKey(hwnd) = identityKey && GM_CONTROLLER.intentRevision = revision
        GM_CONTROLLER.observation := {phase:"login_ready",identityVerified:true,observedAt:RC_UnixMs()}
}

GM_WaitForMaintenanceRecovery() {
    global GM_CONTROLLER, GM_GAME_MAINTENANCE_HIT
    c := GM_CONTROLLER
    if GM_Value(c,"maintenancePolicy","") = "skip_update_day" {
        GM_StopForManualUpdate("遊戲明確顯示維護；本次停止，不自動等待開服或更新")
        return {ok:false,phase:"stopped",centerClicked:false}
    }
    c.active := true, c.managed := true
    loop {
        decision := GM_ControllerTick(c,true)
        if decision.phase = "STOPPED"
            return {ok:false,phase:"stopped",centerClicked:false}
        if (decision.overlay = "" && (decision.phase = "READY" || decision.phase = "CHECKING_LOGIN")) {
            GM_GAME_MAINTENANCE_HIT := false
            return {ok:decision.phase = "READY",phase:decision.phase = "READY" ? "maintenance_recovered_ready" : "maintenance_login_ready",centerClicked:false}
        }
        DllCall("Sleep","UInt",100)
    }
}

GM_StopForManualUpdate(detail) {
    global GM_CONTROLLER
    c := GM_CONTROLLER
    c.state.phase := "NEEDS_ATTENTION", c.active := false
    c.lastDecision := GM_Decision(c.state,"NEEDS_ATTENTION","none","MANUAL_GAME_UPDATE_REQUIRED",detail)
    GM_ControllerSave(c,true)
    WriteStep("遊戲需人工更新／登入",detail "；保留任務，不自動重啟","WARN")
    try SendGameMaintenanceNotifyMail("manual_update",detail)
    try ForceStopManagedScreenRecording("遊戲需要更新／登入；本次停止")
    try RC_ReportRuntimeState()
    GM_Shutdown("manual-update-required")
}

GM_MarkReady() {
    global GM_CONTROLLER
    if !IsObject(GM_CONTROLLER)
        return
    c := GM_CONTROLLER
    c.observation := {phase:"game_ready",identityVerified:true,stable:true,observedAt:RC_UnixMs()}
    c.state.phase := "READY", c.state.overlay := "", c.active := false
    c.lastInput := IsObject(c.lastInput) ? c.lastInput : {}
    c.lastInput.nowUtcMs := RC_UnixMs(), c.lastInput.observation := c.observation
    c.lastDecision := GM_Decision(c.state,"READY","none","","遊戲主畫面已驗證，可接續鋤地流程")
    c.ocrEngine := 0
    GM_ControllerSave(c,true)
    if c.state.eventId != ""
        GMHost_Publish(c.lastDecision)
    GM_Shutdown("ready")
}

GM_Shutdown(reason := "exit") {
    global GM_CONTROLLER
    if !IsObject(GM_CONTROLLER)
        return
    c := GM_CONTROLLER
    GMHost_StopNoticePreview(c)
    if IsObject(c.worker) {
        try GMHost_StopWorker(c.worker)
        c.worker := 0
    }
    ; Completed/normal flow may start a fresh task. Interrupted active intent is retained.
    try GM_ControllerSave(c,true)
}

GM_CancelForStop(reason) {
    global GM_CONTROLLER
    if !IsObject(GM_CONTROLLER)
        return
    c := GM_CONTROLLER
    previousCritical := Critical("On")
    try {
        c.intentRevision += 1
        c.state.cancelled := true, c.state.phase := "STOPPED", c.state.desiredState := "STOP", c.state.actionStage := "cancelled"
        try GM_ControllerSave(c,true)
    } finally Critical(previousCritical)
    try IniDelete(c.cfgPath,"game_maintenance","skip_event_id")
    GM_Shutdown(reason)
}
