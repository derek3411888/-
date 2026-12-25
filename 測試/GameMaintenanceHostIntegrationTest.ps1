$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'GameMaintenanceTestHelpers.ps1')
$root=Split-Path $PSScriptRoot -Parent
$context=Initialize-ProjectDevelopmentPaths -ProjectRoot $root -RunName 'gm-host-integration'
try {
    . (Join-Path $root 'payload\GameMaintenanceWorker.ps1')
    $session=Join-Path $context.RunRoot 'fixture'
    [IO.Directory]::CreateDirectory($session) | Out-Null
    [IO.File]::WriteAllText((Join-Path $session 'launcher.exe'),'not-executable fixture; launch is mocked')
    $snapshotPath=Join-Path $session 'snapshot.ini'
    $now=[DateTimeOffset]::FromUnixTimeMilliseconds(10000)
    $notice=[pscustomobject]@{outcome='ok';checkedAt=$now.ToString('o');errorCode='';errorDetail='';notice=[pscustomobject]@{
        eventId='fixture-global-1';revisionHash='r1';gameVersion='9.9';startsAtUtc=[DateTimeOffset]::FromUnixTimeMilliseconds(1000).ToString('o');expectedOpenAtUtc=$now.ToString('o');sourceUrl='https://wutheringwaves.kurogames.com/zh-tw/main/news/detail/1';sourceState='verified'}}
    $install=[pscustomobject]@{provider='kuro';appId=0;gameRoot=$session;launcherPath=(Join-Path $session 'launcher.exe');fingerprint='fixture';evidence=@('installation-files-verified','kuro-games-aki');checkedAtUtc=$now.ToString('o')}
    $observation=[pscustomobject]@{phase='game_running';gamePid=44;gamePath=(Join-Path $session 'Client\Binaries\Win64\Client-Win64-Shipping.exe');bytesDone='';bytesTotal='';progressPercent='';detail='';errorCode='';lastProgressAtUtc=''}
    $snapshot=ConvertTo-GMWorkerSnapshot @{requestId='integration';generation=1} 1 $notice $install $observation $now
    Write-GMSnapshot $snapshotPath $snapshot $session
    $source=[IO.File]::ReadAllText((Join-Path $root 'payload\GameMaintenanceHost.ahk'))
    $functions=@()
    foreach($name in @('GM_Init','GM_ResumeStoppedTaskAtStartup','GMHost_ReadExplicitResumeIntent','GMHost_ReadInput','GM_MarkConnectAttempt','GMHost_ScheduleKey','GM_WaitForLoginGate','GM_BeforeConnect','GM_StartLauncherFlow','GMHost_StableIntent','GMHost_RunStableEntry','GMHost_StableStartupAlive','GMHost_RecheckStableDay','GMHost_JsonQuote','GMHost_WriteRequest')) {
        $match=[regex]::Match($source,'(?ms)^'+$name+'\([^\r\n]*\) \{.*?(?=^\w+\([^\r\n]*\) \{|\z)')
        if(-not $match.Success){throw "Missing host function: $name"}
        $functions+= if($name -eq 'GMHost_WriteRequest'){$match.Value.Replace('GMHost_WriteRequest(c,force := false)', 'TestActualWriteRequest(c,force := false)')}else{$match.Value}
    }
    $extracted=$functions -join "`n"
    $testPath=Join-Path $context.RunRoot 'host-integration.ahk'
    $harness=@"
#Requires AutoHotkey v2.0
#Include $root\測試\GameMaintenanceFixtures.ahk
#Include $root\payload\GameMaintenance.ahk
#Include $root\payload\GameStableLaunch.ahk
global GM_CONTROLLER := 0, GM_ROOT := "$session", GM_NOW := 200000000, RC_LAST_NONCE := 1
global REMOTE_STOP_IN_PROGRESS := false, __CLEAN_FINAL_EXIT_REQUESTED := false, WUTHERING_STARTUP_WAIT_SEC := 1, GM_LAUNCH_CALLS := 0, GM_GATE_CALLS := 0
global GM_PAUSE := false, GM_CYCLE := "fixture", GM_GAME_KEY := "44|100|12|fixture", GM_GAME_HWND := 12
global REMOTE_SERVER_SWITCH_PENDING := false, REMOTE_UPDATE_RESTART_NONCE := 0, __RESTART_IN_PROGRESS := false, EXITING_FROM_TRAY := false
global RC_REMOTE_DESIRED_STATE := "RUN", RC_CFG_PATH := "$session\resume-config.ini", GM_RESUME_DISK := 0
global RC_STARTUP_PENDING_COMMAND := "", RC_PENDING_COMMAND_CLAIM := "", RC_ACTIVE_STOP_ACK := ""
GMTest_Run(TestActualHostInput)
TestActualHostInput() {
    global REMOTE_SERVER_SWITCH_PENDING, REMOTE_UPDATE_RESTART_NONCE
    global GM_CONTROLLER, GM_NOW, GM_ROOT, GM_PAUSE, GM_CYCLE, GM_GAME_KEY, GM_GAME_HWND, GM_LAUNCH_CALLS, GM_GATE_CALLS
    cfg := GM_ROOT "\config.ini"
    old := GM_CopyState(GMTest_State()), old.expectedOpenAt := 10000
    GM_SaveJournal(GM_ROOT "\state.ini",old)
    c := GM_Init(cfg,"fixture.exe",{isRestart:false,isNextServerCycle:false,targetServer:"HMT"})
    GMTest_Assert(c.state.eventId = "","actual host startup supplies UTC and expires old no-action event")
    old.actionId := "durable-intent", old.actionStage := "intent"
    GM_SaveJournal(GM_ROOT "\state.ini",old)
    c := GM_Init(cfg,"fixture.exe",{isRestart:true,isNextServerCycle:false,targetServer:"HMT"})
    GMTest_Assert(c.state.actionId = "durable-intent","old action intent remains protected")
    GM_NOW := 10000
    c.snapshot := GM_ReadWorkerSnapshot("$snapshotPath","integration",0,GM_NOW,GM_ROOT)
    c.observation := {phase:"unknown",observedAt:GM_NOW,identityVerified:false}
    c.snapshot["notice"]["upcomingEventId"] := "preview-only", c.snapshot["notice"]["upcomingGameVersion"] := "3.7"
    c.snapshot["notice"]["upcomingStartsAtUtcMs"] := "1790712000000", c.snapshot["notice"]["upcomingExpectedOpenAtUtcMs"] := "1790737200000"
    c.snapshot["notice"]["upcomingSourceUrl"] := "https://wutheringwaves.kurogames.com/zh-tw/main/news/detail/5474"
    hostInput := GMHost_ReadInput(c)
    GMTest_Assert(hostInput.upcomingNotice.gameVersion = "3.7" && hostInput.notice.eventId = "fixture-global-1","actual host retains preview independently from active notice")
    GMTest_Assert(GMHost_ReadInput(c).observation.phase = "game_running","actual host: launcher unknown cannot mask verified worker game")
    c.observation := {phase:"update_ready",observedAt:GM_NOW,identityVerified:true}
    GMTest_Assert(GMHost_ReadInput(c).observation.phase = "game_running","actual host: old play button cannot mask launched game")
    c.observation := {phase:"maintenance",observedAt:GM_NOW,identityVerified:true,confirmed:true}
    GMTest_Assert(GMHost_ReadInput(c).observation.phase = "maintenance","verified in-game maintenance retains priority")
    c.observation := {phase:"game_ready",observedAt:GM_NOW,identityVerified:false,stable:true}
    GMTest_Assert(GMHost_ReadInput(c).observation.phase = "game_running","unverified local main screen cannot replace process evidence")
    c.snapshot["notice"]["checkedAtUtcMs"] := "", c.snapshot["notice"]["present"] := "0", c.snapshot["notice"]["outcome"] := "unavailable"
    GMTest_Assert(GMHost_ReadInput(c).noticeCheckedAt = 0,"source outage with no cached timestamp is valid unknown input")
    c.snapshot := GM_ReadWorkerSnapshot("$snapshotPath","integration",0,GM_NOW,GM_ROOT)
    c.state := GM_CopyState(GMTest_State()), c.state.actionId := "fixture-action", c.state.actionStage := "observed"
    c.clockUnstableAt := 0, c.lastUtcMs := GM_NOW, c.managed := true, c.loginScheduleKey := "fixture|Asia", c.observation := 0
    c.snapshot["notice"]["expectedOpenAtUtcMs"] := "20000", c.snapshot["notice"]["revision"] := "r2"
    GMTest_Assert(!GM_MarkConnectAttempt(12) && !c.state.f11InputAttempted,"actual final input guard blocks extension after handoff before durable key intent")
    c.snapshot := GM_ReadWorkerSnapshot("$snapshotPath","integration",0,GM_NOW,GM_ROOT)
    GM_PAUSE := true
    GMTest_Assert(!GM_MarkConnectAttempt(12) && !c.state.f11InputAttempted,"actual final input guard honors latest PAUSE")
    GM_PAUSE := false, GM_CYCLE := "next-cycle"
    GMTest_Assert(!GM_MarkConnectAttempt(12) && !c.state.f11InputAttempted,"actual final input guard requires cross-day reconciliation")
    GM_CYCLE := "fixture", c.clockUnstableAt := GM_NOW + 1
    GMTest_Assert(!GM_MarkConnectAttempt(12) && !c.state.f11InputAttempted,"actual final input guard honors clock recheck")
    c.clockUnstableAt := 0
    GM_GAME_HWND := 0
    GMTest_Assert(!GM_MarkConnectAttempt(12) && !c.state.f11InputAttempted,"actual final guard rejects vanished selected game despite cached worker process evidence")
    GM_GAME_HWND := 12
    ; 正確遊戲仍在，但輸入目標已換成別的 HWND 時，不得借用原遊戲的授權。
    GMTest_Assert(!GM_MarkConnectAttempt(99) && !c.state.f11InputAttempted,"連接目標必須就是已驗證的遊戲視窗")
    GMTest_Assert(GM_MarkConnectAttempt(12),"actual final input guard durably records permitted attempt")
    saved := GM_LoadJournal(c.journalPath)
    GMTest_Assert(saved.f11InputAttempted && saved.f11OkwwIdentity = GM_GAME_KEY,"已保存的是遊戲身分，不是其他程式視窗")
    GMTest_Assert(!GM_MarkConnectAttempt(12),"actual final input guard cannot duplicate persisted attempt")
    ; 舊版持久化欄位仍須阻止重複輸入；平日和遠端恢復只以目前遊戲與即時意圖為準。
    c.managed := false, c.stableGateDay := 0, c.state.phase := "READY"
    c.state.cancelled := true
    GMTest_Assert(!GM_BeforeConnect() && !GM_MarkConnectAttempt(12),"停止後連接前置與最後一刻都必須拒絕")
    c.state.cancelled := false, GM_PAUSE := true
    GMTest_Assert(!GM_MarkConnectAttempt(12),"平日連接尊重暫停")
    GM_PAUSE := false
    GMTest_Assert(GM_BeforeConnect() && GM_MarkConnectAttempt(12),"已就緒後的獨立重新登入可驗證原遊戲")
    GMTest_Assert(!GM_MarkConnectAttempt(99),"平日也拒絕不同的遊戲視窗")
    ; 命令已受理、交接計時器還沒執行的空檔，也不能再把舊服點進去。
    REMOTE_SERVER_SWITCH_PENDING := true
    GMTest_Assert(!GM_MarkConnectAttempt(12),"已受理的切服先於連接點擊")
    REMOTE_SERVER_SWITCH_PENDING := false, REMOTE_UPDATE_RESTART_NONCE := 88
    GMTest_Assert(!GM_MarkConnectAttempt(12),"等待重啟時不得再登入")
    REMOTE_UPDATE_RESTART_NONCE := 0
    c.worker := {pid:1,outputPath:GM_ROOT "\missing-snapshot.ini"}, c.workerFailure := "", c.loadError := ""
    c.observation := {phase:"game_ready",stable:true,identityVerified:true,observedAt:GM_NOW}
    c.state.cancelled := false, c.state.desiredState := "RUN", c.maintenancePolicy := "skip_update_day"
    GMTest_Assert(c.install.kuroGames,"安裝辨識須保留庫洛共用啟動器標記")
    GM_GAME_HWND := 0
    GMTest_Assert(GM_StartLauncherFlow().ok && GM_LAUNCH_CALLS = 1,"平日只能交給官方啟動器一次，不進入更新模式")
    GMTest_Assert(GM_StartLauncherFlow().ok && GM_LAUNCH_CALLS = 1,"actual host keeps existing matching game")
    GMTest_Assert(!GMHost_RunStableEntry(c,c.install.launcherPath,'"' c.install.launcherPath '" --game Aki -extra')
        && GM_LAUNCH_CALLS = 1,"正式入口不可轉送額外參數")
    GM_PAUSE := true
    GMTest_Assert(GMHost_StableIntent(c) = "PAUSE" && !GMHost_RunStableEntry(c,"unused",""),"actual last-moment PAUSE denies side effect without pretending STOP")
    GM_PAUSE := false, c.state.desiredState := "STOP"
    GMTest_Assert(!GM_StartLauncherFlow().ok && GM_LAUNCH_CALLS = 1,"actual STOP never launches or falls through to updater")
    c.state.desiredState := "RUN", GM_GAME_HWND := 0
    c.lastInput.nowUtcMs := GM_NOW, GM_NOW += 86400000
    result := GM_StartLauncherFlow()
    GMTest_Assert(result.errorCode = "SKIPPED_UPDATE_DAY" && GM_GATE_CALLS = 1 && GM_LAUNCH_CALLS = 1,"actual host re-enters gate across midnight before any launch")
    c.state.eventId := "old-version", c.state.expectedOpenAt := 10000
    c.worker := {generation:1,requestId:"next-version",requestPath:GM_ROOT "\request.json"}
    c.lastRequestKey := ""
    TestActualWriteRequest(c,true)
    GMTest_Assert(InStr(FileRead(c.worker.requestPath), '"pinnedEventId":""'),"actual worker request does not pin expired version even on restart")
    TestExplicitResumeAuthorization()
}
TestExplicitResumeAuthorization() {
    global RC_LAST_NONCE,RC_REMOTE_DESIRED_STATE,RC_CFG_PATH,GM_RESUME_DISK
    global RC_STARTUP_PENDING_COMMAND,RC_PENDING_COMMAND_CLAIM,RC_ACTIVE_STOP_ACK
    global REMOTE_STOP_IN_PROGRESS,__CLEAN_FINAL_EXIT_REQUESTED
    GM_RESUME_DISK := {state:"RUN",nonce:134}, RC_LAST_NONCE := 134
    IniWrite 134,RC_CFG_PATH,"remote_control","last_nonce"
    GMTest_Assert(IsObject(GMHost_ReadExplicitResumeIntent()),"matching current RUN can authorize explicit resume")
    RC_LAST_NONCE := 135
    GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"completed STOP135 cursor defeats stale RUN134 despite maintenance generation134")
    RC_LAST_NONCE := 134
    IniWrite 135,RC_CFG_PATH,"remote_control","last_nonce"
    GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"shared durable cursor defeats stale memory")
    IniWrite 134,RC_CFG_PATH,"remote_control","last_nonce"
    for intent in ["PAUSE","STOP"] {
        RC_REMOTE_DESIRED_STATE := intent
        GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"current memory " intent " defeats a prior disk RUN")
        RC_REMOTE_DESIRED_STATE := "RUN"
        RC_STARTUP_PENDING_COMMAND := {state:intent,nonce:135}
        GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"queued " intent " cannot be ignored")
        RC_STARTUP_PENDING_COMMAND := "", RC_PENDING_COMMAND_CLAIM := {state:intent,nonce:135}
        GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"pending durable " intent " claim cannot be ignored")
        RC_PENDING_COMMAND_CLAIM := "", GM_RESUME_DISK := {state:intent,nonce:135}
        GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"new disk " intent " observed after earlier RUN cannot resume")
        GM_RESUME_DISK := {state:"RUN",nonce:134}
    }
    RC_ACTIVE_STOP_ACK := {state:"STOP",nonce:135}
    GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"in-flight STOP ACK cannot be ignored")
    RC_ACTIVE_STOP_ACK := "", REMOTE_STOP_IN_PROGRESS := true
    GMTest_Assert(!IsObject(GMHost_ReadExplicitResumeIntent()),"shutdown in progress blocks resume")
    REMOTE_STOP_IN_PROGRESS := false
    GMTest_Assert(IsObject(GMHost_ReadExplicitResumeIntent()),"matching RUN remains eligible after safety checks")
    TestQueuedRunContinuation()
}
TestQueuedRunContinuation() {
    global GM_CONTROLLER,GM_ROOT,GM_RESUME_DISK,RC_LAST_NONCE,RC_CFG_PATH,RC_REMOTE_DESIRED_STATE
    global RC_STARTUP_PENDING_COMMAND
    cfg := GM_ROOT "\resume-progress.ini"
    IniWrite 5,cfg,"restart_tracking","auto_restart_count"
    IniWrite 2,cfg,"server_schedule","current_index"
    progressBefore := FileRead(cfg)
    stopped := GM_DefaultState(), stopped.phase := "STOPPED", stopped.cancelled := true
    stopped.desiredState := "STOP", stopped.remoteGeneration := 134, stopped.targetServer := "Asia"
    context := {isRestart:true,isNextServerCycle:false,targetServer:"Asia",explicitResume:true,maintenancePolicy:"skip_update_day"}
    for mode in ["authorized","ordinary","pending","pause","worker","invalid"] {
        GM_SaveJournal(GM_ROOT "\state.ini",stopped)
        c := GM_Init(cfg,"fixture.exe",context.Clone())
        ; Exact runtime shape: STOP135 completed while desired sidecar stayedRUN134;
        ; a newly queuedRUN136 is applied only after controller initialization.
        GM_RESUME_DISK := {state:"RUN",nonce:134}, RC_LAST_NONCE := 135
        IniWrite 135,RC_CFG_PATH,"remote_control","last_nonce"
        GMTest_Assert(!GM_ResumeStoppedTaskAtStartup(cfg,"fixture.exe",context),"old RUN134 cannot cross STOP135 before fresh poll")
        GM_ControllerRemoteIntent(c,"RUN",{remoteNonce:136})
        GM_RESUME_DISK := {state:"RUN",nonce:136}, RC_LAST_NONCE := 136
        IniWrite 136,RC_CFG_PATH,"remote_control","last_nonce"
        attempt := context.Clone()
        switch mode {
            case "ordinary": attempt.explicitResume := false
            case "pending": RC_STARTUP_PENDING_COMMAND := {state:"STOP",nonce:137}
            case "pause": RC_REMOTE_DESIRED_STATE := "PAUSE"
            case "worker": c.worker := {pid:42}
            case "invalid": c.loadError := "invalid journal"
        }
        resumed := GM_ResumeStoppedTaskAtStartup(cfg,"fixture.exe",attempt)
        GMTest_Assert(resumed = (mode = "authorized"),"startup reconciliation accepts only explicit fully current RUN: " mode)
        GMTest_Assert(FileRead(cfg) = progressBefore,"startup resume never rewrites retry/server progress config")
        if resumed
            GMTest_Assert(!GM_CONTROLLER.state.cancelled && GM_CONTROLLER.state.phase = "CHECKING_NOTICE"
                && GM_CONTROLLER.state.targetServer = "Asia" && GM_CONTROLLER.state.remoteGeneration = 136,"fresh RUN resumes through notice gate with same target")
        else
            GMTest_Assert(GM_CONTROLLER.state.cancelled,"rejected reauthorization preserves cancellation")
        RC_STARTUP_PENDING_COMMAND := "", RC_REMOTE_DESIRED_STATE := "RUN"
    }
}
RC_LoadPersistedDesiredState() => GM_RESUME_DISK
GM_WaitForStartupGate() {
    global GM_GATE_CALLS
    GM_GATE_CALLS++
    return {mode:"skip",detail:"new Taiwan day confirmed by gate"}
}
RC_ReportRuntimeState() => 0
GMHost_RunLauncher(path,command) {
    global GM_LAUNCH_CALLS, GM_GAME_HWND, GM_ROOT
    GMTest_Assert(path = GM_ROOT "\launcher.exe","正式入口必須使用庫洛啟動器")
    GMTest_Assert(command == '"' path '" --game Aki',"只允許鳴潮專用參數")
    GM_LAUNCH_CALLS++, GM_GAME_HWND := 12
}
GM_RunManagedUpdate() => GMTest_Assert(false,"retired managed updater must not run")
GMHost_ProcessStartMs(pid) => 100
GM_StopForManualUpdate(args*) => GMTest_Assert(false,"unexpected manual update failure")
WriteStep(args*) => 0
RC_UnixMs() {
    global GM_NOW
    return GM_NOW
}
MonotonicTickMs() => 100
GetCurrentServerCycleKey() {
    global GM_CYCLE
    return GM_CYCLE
}
RuntimeFiles_GameMaintenanceDir() {
    global GM_ROOT
    return GM_ROOT
}
RC_IsPaused() {
    global GM_PAUSE
    return GM_PAUSE
}
GetInteractiveDesktopState() => {ok:true}
IniReadSafe(file,section,key,fallback) => IniRead(file,section,key,fallback)
GMHost_StartWorker(args*) => 0
GMHost_WorkerAlive(args*) => true
GMHost_StopWorker(args*) => 0
GMHost_ApplyEffect(args*) => 0
GMHost_Publish(args*) => 0
GMHost_StopRecording(args*) => 0
GMHost_ReconcileSchedule(args*) => {runCycle:"fixture",targetServer:"Asia",allCompleted:false}
GMHost_RestoreScheduledTarget(args*) => true
GMHost_WriteRequest(args*) => 0
GMHost_AdapterAccepted(args*) => false
GMHost_LauncherStartReady(install) => install.launcherPath = GM_ROOT "\launcher.exe"
GMHost_ReadKuroObservation() => {kind:"unknown"}
GMHost_PlayStableEntry(*) => false
GMHost_GameIdentityKey(hwnd) => hwnd = GM_GAME_HWND ? GM_GAME_KEY : ""
GetWutheringGameHwnd() => GM_GAME_HWND
GM_GameMaintenanceProbe(args*) => false
GMHost_GetManagedGameHwnd() {
    global GM_GAME_HWND
    return GM_GAME_HWND
}
IsLoginScreenByOcr(args*) => false
TrySelectScheduledServer(args*) => false
WaitEscMenuOCR(args*) => false
WriteLog(args*) => 0
$extracted
"@
    [IO.File]::WriteAllText($testPath,$harness,[Text.UTF8Encoding]::new($true))
    $result=Invoke-GMTestProcess $testPath $context 20
    if($result.Stdout){Write-Output $result.Stdout}
    if($result.Stderr){Write-Output $result.Stderr}
    Assert-GMEqual $result.ExitCode 0 'actual snapshot to host, expiry and observation precedence'
} finally {Complete-ProjectDevelopmentPaths -Context $context}
