$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'GameMaintenanceTestHelpers.ps1')
$root=Split-Path $PSScriptRoot -Parent
$context=Initialize-ProjectDevelopmentPaths -ProjectRoot $root -RunName 'remote-startup-hooks'
try {
    $source=[IO.File]::ReadAllText((Join-Path $root 'payload\全自動.ahk'))
    $actual=[regex]::Match($source,'(?ms)^RemotePauseHookTick\(.*?(?=^TrySendRunCtrlF1ToLrmc\()').Value
    if(-not $actual){throw 'Missing remote UI hooks'}
    $actual=$actual.Replace('WaitGameReadyAfterConnect(','HookConnectBackup(').Replace('WaitEscMenuOCR(','HookReady(').Replace('FileExist(','HookFileExist(')
    # 使用正式地圖判定、送鍵前複核及任務日誌判讀。只替代取得視窗、時鐘與送鍵的邊界。
    $resumeParts=foreach($name in @('RemoteMapVisible','CloseMapOnRemoteResume','RemoteResumeHasActivity','WaitRemoteResumeActivity','ExtractLogTimestampToA_NowFormat')){
        $block=[regex]::Match($source,'(?ms)^'+$name+'\([^\r\n]*\) \{.*?^\}').Value
        if(!$block){throw "缺少恢復函式 $name"}
        $block.Replace('WinGetPID(','HookWinGetPID(').Replace('SendEvent(','HookSendEsc(').Replace('GetKeyState(','HookGetKeyState(').Replace('GameReadyInterval(','HookMapWait(')
    }
    $resumeCode=$resumeParts -join [Environment]::NewLine
    # 擷取實際等待程式；畫面、命令及時鐘均由記憶體替身提供，不碰遊戲。
    $waitCode=[regex]::Match($source,'(?ms)^GameReadyGenerationValid\(.*?^WaitEscMenuOCR\(.*?^\}').Value
    $waitCode=$waitCode.Replace('FileExist(','HookFileExist(').Replace('WinExist(','HookWinExist(')
    $connectCode=[regex]::Match($source,'(?ms)^WaitGameReadyAfterConnect\(.*?^\}').Value
    $failure=[regex]::Match($source,'(?ms)^if !gameReadyResult.ok && InStr\(gameReadyResult.phase.*?^\}').Value
    if(!$waitCode -or !$connectCode){throw '缺少連接等待區段'}
    $testPath=Join-Path $context.RunRoot 'remote-startup-hooks.ahk'
    $harness=@"
#Requires AutoHotkey v2.0
#Include $root\測試\GameMaintenanceFixtures.ahk
global RC_COMMAND_APPLY_IN_PROGRESS := false, __WAITING_FOR_INTERACTIVE_DESKTOP := false
global __REMOTE_PAUSE_HOTKEY_BUSY := false, __REMOTE_PAUSE_HOOK_NONCE := -1
global __REMOTE_RESUME_SYNC_BUSY := false, __REMOTE_RESUME_HOOK_NONCE := -1
global __REWARD_MONITOR_ACTIVE := false, __REWARD_MONITOR_COMPLETION_PENDING := false
global HOOK_FIXTURE := {aux:0,ui:0,current:true,f9:0,readiness:0,resume:0,ready:false,sendOk:true,replaceOnSend:false,published:""}, TIMERS := [], LRMC_PRESENT := false
global GM_GAME_MAINTENANCE_HIT := false, fakeTime := 0, captures := 0, cancelMode := "", localWaits := 0
global confirmCalls := 0, graceEntered := false, GM_CONTROLLER := {state:{phase:"READY"}}
global RC_LRMC_RESUME_STATE := "", mapReads := 0, escCount := 0, mapMode := "", progressSeen := false
global TOOLTIP_UNTIL_TICK := 0
global REMOTE_STOP_IN_PROGRESS := false, EXITING_FROM_TRAY := false, __RESTART_IN_PROGRESS := false
global REMOTE_SERVER_SWITCH_PENDING := false, REMOTE_UPDATE_RESTART_NONCE := 0, pauseAt := -1
global __NEXTSERVER_RESTART := false, __CLEAN_FINAL_EXIT_REQUESTED := false, __SOFT_PAUSE_TOTAL_MS := 0
GMTest_Run(TestHooks)
TestHooks() {
    global RC_COMMAND_APPLY_IN_PROGRESS, HOOK_FIXTURE, TIMERS, LRMC_PRESENT
    for hook in [RemotePauseHookTick,RemoteRunResumeHookTick] {
        RC_COMMAND_APPLY_IN_PROGRESS := true, HOOK_FIXTURE.aux := 0, HOOK_FIXTURE.ui := 0, TIMERS := [], HOOK_FIXTURE.current := true
        hook.Call(119)
        GMTest_Assert(HOOK_FIXTURE.aux = 0 && HOOK_FIXTURE.ui = 0,"UI hooks cannot interrupt durable command/ACK processing")
        GMTest_Assert(TIMERS.Length = 1,"busy command defers rather than loses its hook")
        RC_COMMAND_APPLY_IN_PROGRESS := false
        TIMERS[1].Call()
        GMTest_Assert(HOOK_FIXTURE.aux = 1,"deferred current-generation hook resumes auxiliary scripts once")
        GMTest_Assert(HOOK_FIXTURE.ui = 0,"startup without LRMCAI must not wait for or operate game UI")
        HOOK_FIXTURE.current := false, HOOK_FIXTURE.aux := 0, TIMERS := []
        hook.Call(118)
        GMTest_Assert(HOOK_FIXTURE.aux = 0 && TIMERS.Length = 0,"superseded generation cannot reschedule or act")
    }
    HOOK_FIXTURE.current := true, LRMC_PRESENT := true, HOOK_FIXTURE.ui := 0
    RemotePauseHookTick(120)
    GMTest_Assert(HOOK_FIXTURE.f9 = 1,"active LRMCAI pause sends exactly one F9")
    GMTest_Assert(HOOK_FIXTURE.readiness = 0 && HOOK_FIXTURE.resume = 0,"pause does not run readiness or Ctrl+F1")
    RemoteRunResumeHookTick(121)
    GMTest_Assert(HOOK_FIXTURE.readiness = 1,"active LRMCAI resume verifies game readiness")
    GMTest_Assert(HOOK_FIXTURE.resume = 0,"unready game must not receive Ctrl+F1")
    HOOK_FIXTURE.ready := true
    RemoteRunResumeHookTick(122)
    GMTest_Assert(HOOK_FIXTURE.readiness = 2,"each resume must independently verify readiness")
    GMTest_Assert(HOOK_FIXTURE.resume = 1,"ready game resumes LRMCAI exactly once")
    ; 模擬收尾期間的真實路徑。確認主畫面會先變更步驟，恢復後就應主動發布，
    ; 不能等暖機結束才刷新，也不能把已送快捷鍵寫成實際遊戲任務完成。
    global __REWARD_MONITOR_ACTIVE, __REWARD_MONITOR_COMPLETION_PENDING, REMOTE_STOP_IN_PROGRESS
    GMTest_Assert(HOOK_FIXTURE.status = "主畫面模板驗證","未進入監測時不得捏造收尾步驟")
    __REWARD_MONITOR_ACTIVE := true
    global mapMode, mapReads, escCount, progressSeen, RC_LRMC_RESUME_STATE
    pct := {text:"探索度",boxPoint:[{x:65,y:60}]}
    GMTest_Assert(RemoteMapVisible([pct]),"只有探索度三字，沒有地區名和數字仍可辨識")
    for label in ["探索度0%","探 索 度 38.5％","探索度100%"]
        GMTest_Assert(RemoteMapVisible([{text:label,boxPoint:[{x:66,y:62}]}]),"不能依賴特定進度或百分比")
    GMTest_Assert(!RemoteMapVisible([pct,{text:"取消"}]),"對話框不可送 Esc")
    GMTest_Assert(!RemoteMapVisible([{text:"探索度",boxPoint:[{x:66,y:400}]}]),"位置不符不可送 Esc")
    GMTest_Assert(!RemoteMapVisible([{text:"任意地名",boxPoint:[{x:64,y:42}]}]),"只有地名不可判定地圖")
    for scenario in ["notMap","changed","inactive","replaced","cancelled","neverLeaves","normal"] {
        mapMode := scenario, mapReads := 0, escCount := 0, HOOK_FIXTURE.current := true
        CloseMapOnRemoteResume(12,120)
        GMTest_Assert(escCount = (scenario = "normal" ? 1 : scenario = "neverLeaves" ? 2 : 0),"不安全或重複退出地圖：" scenario)
    }
    mapMode := "normal", mapReads := 0, escCount := 0
    RemoteRunResumeHookTick(124)
    GMTest_Assert(escCount = 1 && progressSeen && RC_LRMC_RESUME_STATE = "ACTIVE","須先關地圖，再送按鍵並且有新任務日誌")

    GMTest_Assert(HOOK_FIXTURE.published = "收尾監測" && InStr(HOOK_FIXTURE.detail,"已確認任務")
        && HOOK_FIXTURE.level = "INFO","恢復後必須立即回報收尾監測")
    HOOK_FIXTURE.noActivity := true
    RemoteRunResumeHookTick(1241)
    GMTest_Assert(RC_LRMC_RESUME_STATE = "UNCONFIRMED" && HOOK_FIXTURE.level = "WARN","缺少新的任務紀錄不得聲稱已恢復")
    HOOK_FIXTURE.noActivity := false
    GMTest_Assert(!RemoteResumeHasActivity("2026-12-27 20:00:01,120 - LRMCAI - INFO - 执行:路线任务","20261227200002"),"舊時間戳不能當新活動")
    GMTest_Assert(!RemoteResumeHasActivity("2026-12-27 20:00:03,120 - LRMCAI - INFO - 任务包:路线","20261227200002"),"任務包清單不是活動")
    GMTest_Assert(RemoteResumeHasActivity("2026-12-27 20:00:03,120 - LRMCAI - INFO - 在连招中....","20261227200002"),"新連招應可確認活動")
    HOOK_FIXTURE.sendOk := false
    RemoteRunResumeHookTick(125)
    GMTest_Assert(HOOK_FIXTURE.published = "收尾監測" && HOOK_FIXTURE.level = "WARN"
        && InStr(HOOK_FIXTURE.detail,"未送出"),"快捷鍵失敗不可顯示成功")
    HOOK_FIXTURE.sendOk := true, HOOK_FIXTURE.replaceOnSend := true
    RemoteRunResumeHookTick(126)
    GMTest_Assert(HOOK_FIXTURE.published = "較新命令","過時的恢復不可蓋掉較新的狀態")
    HOOK_FIXTURE.current := true, HOOK_FIXTURE.replaceOnSend := false
    REMOTE_STOP_IN_PROGRESS := true, HOOK_FIXTURE.published := "停止"
    ReportRemoteMonitorResume(126,"過期的恢復")
    GMTest_Assert(HOOK_FIXTURE.published = "停止","不能蓋掉停止中的步驟")
    REMOTE_STOP_IN_PROGRESS := false
    __REWARD_MONITOR_COMPLETION_PENDING := true, previousSends := HOOK_FIXTURE.resume
    RemoteRunResumeHookTick(127)
    GMTest_Assert(HOOK_FIXTURE.published = "收尾監測" && InStr(HOOK_FIXTURE.detail,"條件已保存")
        && HOOK_FIXTURE.resume = previousSends,"待收尾不應重跑任務")
    __REWARD_MONITOR_COMPLETION_PENDING := false
    HOOK_FIXTURE.ready := false
    RemoteRunResumeHookTick(128)
    GMTest_Assert(HOOK_FIXTURE.published = "收尾監測" && HOOK_FIXTURE.level = "WARN"
        && HOOK_FIXTURE.resume = previousSends,"未就緒僅可回報警告，不能送鍵")
    __REWARD_MONITOR_ACTIVE := false
    ; 登入備援命中時須傳遞同一命令世代，且未就緒不送快捷鍵。
    HOOK_FIXTURE.backup := true, HOOK_FIXTURE.ready := false
    RemoteRunResumeHookTick(123)
    GMTest_Assert(HOOK_FIXTURE.nonce = 123 && HOOK_FIXTURE.resume = previousSends,"異地備援須等待同世代連接就緒")
    global fakeTime,captures,cancelMode,localWaits,confirmCalls,graceEntered,TOOLTIP_UNTIL_TICK
    ; 實際啟動失敗分支須封口並明示處理方式；禁止落入正常啟動。
    HOOK_FIXTURE.closed := 0, HOOK_FIXTURE.tip := ""
    TestFailure({ok:false,phase:"connect_guard"})
    GMTest_Assert(HOOK_FIXTURE.closed = 1 && InStr(HOOK_FIXTURE.tip,"connect_guard") && InStr(HOOK_FIXTURE.tip,"重新啟動"),"連接失敗未封口或未說明原因")
    global __RESTART_IN_PROGRESS
    __RESTART_IN_PROGRESS := true
    TestFailure({ok:false,phase:"connect_cancelled"})
    GMTest_Assert(HOOK_FIXTURE.closed = 1,"交接期間不可封口")
    __RESTART_IN_PROGRESS := false
    ; 模擬 MYTUF 已確認 HMT，遊戲仍在背景。即使 Windows 先回報成功，也不能跳過前景與重新取樣。
    for mode in ["focus_ok","focus_denied","focus_late","focus_stale"] {
        cancelMode := mode, fakeTime := 0, captures := 0, confirmCalls := 0
        HOOK_FIXTURE.requests := 0, HOOK_FIXTURE.observations := 0
        ; 模擬切服成功後滑鼠旁仍有 STEP 提示，連接送出前禁止啟動主畫面驗證。
        TOOLTIP_UNTIL_TICK := 5000
        result := WaitGameReadyAfterConnect(12,150,-1,mode = "focus_stale" ? "舊輪次" : GM_LoginScheduleToken())
        expected := mode = "focus_ok" || mode = "focus_late"
        GMTest_Assert(captures = (expected ? 2 : 0), "送出連接後才允許兩次主畫面驗證：" mode)
        GMTest_Assert(HOOK_FIXTURE.requests = (mode = "focus_stale" ? 0 : 1),"每輪只可請求一次前景：" mode)
        GMTest_Assert(result.ok = expected && confirmCalls = (expected ? 1 : 0),"只有實際切回且重新辨識後可點擊：" mode)
        GMTest_Assert(HOOK_FIXTURE.observations = (expected ? 1 : 0),"遊戲在背景時不得擷取連接按鈕：" mode)
        if !expected
            GMTest_Assert(result.phase = "connect_background","未取得前景時應保留遊戲")
    }
    ; 重播已確認區服後的等待。失焦時不可擷取，遮擋與按鈕辨識失敗也不可混成同一原因。
    for mode in ["background","occluded","no_button"] {
        cancelMode := mode, fakeTime := 0, captures := 0, confirmCalls := 0, HOOK_FIXTURE.observations := 0
        result := WaitGameReadyAfterConnect(12)
        GMTest_Assert(result.phase = "connect_" mode && !result.ok && confirmCalls = 0, "連接逾時原因：" mode)
        GMTest_Assert((HOOK_FIXTURE.observations > 0) = (mode != "background"), "背景禁止可見畫面取樣")
    }
    ; 模擬第一次覆核途中暫停，恢復後必須重新辨識；已消耗機會或換服不能補點。
    for mode in ["resume","spent","switch"] {
        cancelMode := mode, fakeTime := 0, captures := 0, confirmCalls := 0
        result := WaitGameReadyAfterConnect(12)
        GMTest_Assert(result.ok = (mode = "resume") && confirmCalls = (mode = "resume" ? 2 : 1),"暫停後重新觀察：" mode)
    }
    ; 第二次取樣途中換代不可誤報成功；送出後等待被取消不得進入寬限。
    for mode in ["pause","stop","new_run","second_sample","after_click","grace","local"] {
        cancelMode := mode, fakeTime := 0, captures := 0, localWaits := 0, HOOK_FIXTURE.current := true
        confirmCalls := 0, graceEntered := false
        ; 原已在遊戲主畫面、未出現登入頁時，由獨立的主畫面驗證入口處理。
        result := mode = "local" ? {ok:WaitEscMenuOCR(12,2)} : WaitGameReadyAfterConnect(12,150,123)
        GMTest_Assert(confirmCalls = ((mode = "after_click" || mode = "grace") ? 1 : 0),"確認送出次數：" mode)
        GMTest_Assert(graceEntered = (mode = "grace"),"確認只在寬限案例進入寬限：" mode)
        if mode = "local"
            GMTest_Assert(result.ok && localWaits = 1 && captures = 2,"一般啟動保留軟暫停及雙樣本")
        else {
            GMTest_Assert(!result.ok && result.phase = "superseded","失效的舊世代不可放行：" mode)
            GMTest_Assert(localWaits = 0 && fakeTime <= 52100,"不可卡入本機暫停或多等寬限：" mode)
        }
    }
}
TestFailure(gameReadyResult) {
$failure
    throw Error("停止後不可繼續啟動")
}
TryStopScreenRecording(args*) => HOOK_FIXTURE.closed++
GM_IsGateActive() => false
IsRemoteHookGenerationCurrent(args*) => HOOK_FIXTURE.current
AcquireRemoteHookGenerationGuard(state,nonce,&mutex,context) {
    mutex := 0
    return HOOK_FIXTURE.current
}
ReleaseRemoteHookGenerationGuard(&mutex) => 0
PauseAuxManagedScriptsOnRemotePause() => HOOK_FIXTURE.aux++
ResumeAuxManagedScriptsAfterRemoteRun() => HOOK_FIXTURE.aux++
ProcessExist(args*) => LRMC_PRESENT
SetTimer(callback,period) => TIMERS.Push(callback)
WriteLog(message,args*) {
    if InStr(message,"遠端恢復檢查中斷") || InStr(message,"略過地圖處理")
        throw Error(message)
    global graceEntered
    if InStr(message,"追加載入寬限")
        graceEntered := true
}
HookFileExist(args*) => true
WaitForTemplateVisible(args*) => HOOK_FIXTURE.ui++ && false
ClickTemplateIfFound(args*) => HOOK_FIXTURE.ui++
SendHotkeyToLrmc(key,args*) {
    HOOK_FIXTURE.ui++
    GMTest_Assert(key = "{F9}","pause hotkey is F9")
    HOOK_FIXTURE.f9++
    return true
}
GetWutheringGameHwnd() {
    HOOK_FIXTURE.ui++
    return 12
}
WaitForWutheringGameWindow(args*) => HOOK_FIXTURE.ui++
IsTemplateVisible(args*) => HOOK_FIXTURE.HasOwnProp("backup")
; 異地登入走同一條連接與就緒守門，普通恢復不需要點擊。
HookConnectBackup(hwnd,grace,nonce) {
    HOOK_FIXTURE.nonce := nonce
    return {ok:HookReady()}
}
HookReady(args*) {
    HOOK_FIXTURE.ui++, HOOK_FIXTURE.readiness++
    WriteStep("主畫面模板驗證", "測試樣本")
    return HOOK_FIXTURE.ready
}
ReadRemoteResumeMap(hwnd) {
    global mapReads
    mapReads++
    if mapMode = "cancelled" && mapReads = 2
        HOOK_FIXTURE.current := false
    if mapMode = "changed" && mapReads = 2
        return false
    if mapMode = "notMap" || (mapMode = "normal" && mapReads > 2)
        return false
    ; 兩次觀察的數值可不同，判定只取共同的「探索度」。
    return RemoteMapVisible([{text:mapReads=1 ? "探索度" : "探索度85%",boxPoint:[{x:64,y:60}]}])
}
HookMapWait(ms,nonce) {
    global fakeTime
    fakeTime += ms
}
HookWinGetPID(*) => 333
GMHost_GetManagedGameHwnd() => 12
GMHost_GameIdentityKey(hwnd) => mapMode = "replaced" && mapReads >= 2 ? "different" : "same"
GetInteractiveDesktopState() => {ok:true}
IsUsableWutheringInputWindow(hwnd) => true
GetForegroundRelationToTarget(hwnd) => mapMode = "inactive" ? "other" : "exact"
PrepareVerifiedWindowForInput(*) => false
HookGetKeyState(*) => false
HookSendEsc(key) {
    global escCount
    GMTest_Assert(key = "{Esc}","應僅退出地圖")
    escCount++
}
ResolveRewardLogPath() => A_ScriptDir "\resume-fixture.log"
GetLogFileLength(path) {
    try return FileGetSize(path)
    catch
        return 0
}
TrySendRunCtrlF1ToLrmc(args*) {
    HOOK_FIXTURE.ui++
    GMTest_Assert(HOOK_FIXTURE.ready && HOOK_FIXTURE.readiness > 0,"Ctrl+F1 follows successful readiness verification")
    HOOK_FIXTURE.resume++
    if HOOK_FIXTURE.sendOk && __REWARD_MONITOR_ACTIVE && !(HOOK_FIXTURE.HasOwnProp("noActivity") && HOOK_FIXTURE.noActivity)
        FileAppend(FormatTime(,"yyyy-MM-dd HH:mm:ss") ",150 - LRMCAI - INFO - 执行:路线任务``n",ResolveRewardLogPath(),"CP936")
    if HOOK_FIXTURE.replaceOnSend
        HOOK_FIXTURE.current := false, HOOK_FIXTURE.published := "較新命令"
    return HOOK_FIXTURE.sendOk
}
; 使用虛擬時間：PAUSE 時凍結本機時鐘，遠端檢查仍必須及時返回。
PauseAwareTickMs() => cancelMode = "pause" ? 0 : fakeTime
MonotonicTickMs() => fakeTime
Sleep(ms) {
    global localWaits,fakeTime
    localWaits++, fakeTime += ms
    GMTest_Assert((InStr(",local,resume,spent,switch,background,occluded,no_button,","," cancelMode ",") || InStr(cancelMode,"focus_") = 1)
        && fakeTime < 100000,"不得進入無限軟暫停")
}
RawSleep(ms) {
    global fakeTime
    fakeTime += ms
    if fakeTime >= 100000
        throw Error("舊世代等待未中止")
    if fakeTime >= (cancelMode = "after_click" ? 2100 : cancelMode = "grace" ? 52100 : 100)
        && cancelMode != "second_sample"
        HOOK_FIXTURE.current := false
}
FileExist(args*) => true
GM_GameMaintenanceProbe(args*) => false
RC_IsPaused() => cancelMode = "resume" && confirmCalls = 1 && localWaits = pauseAt
GM_BeforeConnect() => true
GM_LoginScheduleToken() => "1|" GMHost_ScheduleKey(GM_CONTROLLER)
GMHost_ScheduleKey(c) => cancelMode = "switch" && confirmCalls ? "換服" : "原服"
; 先前的背景 OCR 可能取不到畫面。既有區服證據應足以進入前景請求階段。
IsLoginScreenByOcr(args*) => !InStr(",pause,stop,new_run,second_sample,","," cancelMode ",") && InStr(cancelMode,"focus_") != 1
WriteStep(step,detail := "",level := "INFO",reportRuntime := true) {
    HOOK_FIXTURE.status := step, HOOK_FIXTURE.detail := detail, HOOK_FIXTURE.level := level
    if reportRuntime
        SyncRemoteControlRuntimeState()
}
SyncRemoteControlRuntimeState() {
    global progressSeen
    if RC_LRMC_RESUME_STATE = "SENT"
        progressSeen := true
    HOOK_FIXTURE.published := HOOK_FIXTURE.status
}
; 正式模板查找每次結束會顯示 STEP 提示，模擬它正好落在遊戲客戶區。
WriteStepResult(args*) {
    global TOOLTIP_UNTIL_TICK
    TOOLTIP_UNTIL_TICK := fakeTime + 5000
}
ClearTipIfMatched(tick) {
    global TOOLTIP_UNTIL_TICK
    if tick = TOOLTIP_UNTIL_TICK
        TOOLTIP_UNTIL_TICK := 0
}
ShowTip(msg,args*) => HOOK_FIXTURE.tip := msg
HookWinExist(args*) => 12
GetWutheringWindowIdentity(hwnd,&pid,&cls,&note) {
    pid := 42, cls := "UnrealWindow"
    return true
}
class GameConnectIo {
    __New(hwnd) => this.sent := false
    Intent() => RC_IsPaused() ? "PAUSE" : "RUN"
    Alive() => true
    Foreground() {
        if InStr(cancelMode,"focus_") = 1 {
            if cancelMode = "focus_ok" && HOOK_FIXTURE.requests
                return 12
            if cancelMode = "focus_late" && HOOK_FIXTURE.requests && fakeTime >= 10000
                return 12
            return 99
        }
        return cancelMode = "background" ? 99 : 12
    }
    foregroundRequested := false
    TryRequestForeground(token) {
        if token != GM_LoginScheduleToken() || this.generation >= 0
            return false
        this.foregroundRequested := true
        HOOK_FIXTURE.requests++
        return true
    }
    Observe(args*) {
        GMTest_Assert(!TOOLTIP_UNTIL_TICK, "連接辨識前必須先移除腳本自己的 STEP 提示")
        HOOK_FIXTURE.observations++
        if cancelMode = "occluded" || cancelMode = "no_button"
            return {candidate:0,reason:cancelMode}
        return {candidate:{}}
    }
    Confirm(args*) {
        global confirmCalls, pauseAt
        GMTest_Assert(captures = 0, "已在連接頁時，送出前不應探測主畫面")
        confirmCalls++
        if confirmCalls = 1 && (cancelMode = "resume" || cancelMode = "spent" || cancelMode = "switch") {
            this.sent := cancelMode = "spent"
            pauseAt := localWaits
            return false
        }
        return this.sent := true
    }
}
class ReadyFrame {
    width := 1280
    height := 720
    Crop(args*) => this
    ImageSearch(args*) => true
}
ImagePutBuffer(args*) {
    global captures
    captures++
    if captures = 2 && cancelMode = "second_sample"
        HOOK_FIXTURE.current := false
    return ReadyFrame()
}
IsValidImagePutSearchHit(args*) => (InStr(cancelMode,"focus_") = 1 && confirmCalls = 1) || cancelMode = "local" || cancelMode = "second_sample" || (cancelMode = "resume" && confirmCalls = 2)
$waitCode
$connectCode
$resumeCode
$actual
"@
    [IO.File]::WriteAllText($testPath,$harness,[Text.UTF8Encoding]::new($true))
    $result=Invoke-GMTestProcess $testPath $context 20
    if($result.Stdout){Write-Output $result.Stdout}
    if($result.Stderr){Write-Output $result.Stderr}
    Assert-GMEqual $result.ExitCode 0 'remote startup UI hooks'
    # Prove the specific assertions reject realistic missing-action regressions.
    # Only isolated test copies are mutated; the production source is untouched.
    $mutations=@(
        @{Name='missing-f9';From='if SendHotkeyToLrmc("{F9}", "遠端PAUSE", "PAUSE", generationNonce)';To='if true';Expected='active LRMCAI pause sends exactly one F9'},
        @{Name='missing-readiness';From='if !ready {';To='if false {';Expected='Ctrl+F1 follows successful readiness verification'},
        @{Name='missing-resume';From='TrySendRunCtrlF1ToLrmc("遠端RUN恢復", generationNonce)';To='true';Expected='ready game resumes LRMCAI exactly once'},
        @{Name='missing-step-sync';From='    SyncRemoteControlRuntimeState()';To='    WriteLog("省略遠端同步")';Expected='須先關地圖，再送按鍵並且有新任務日誌'}
    )
    foreach($mutation in $mutations) {
        Assert-GMTrue ($actual.Contains($mutation.From)) "Mutation target missing: $($mutation.Name)"
        $mutantPath=Join-Path $context.RunRoot "$($mutation.Name).ahk"
        [IO.File]::WriteAllText($mutantPath,$harness.Replace($mutation.From,$mutation.To),[Text.UTF8Encoding]::new($true))
        $mutant=Invoke-GMTestProcess $mutantPath $context 20
        Assert-GMEqual $mutant.ExitCode 1 "Mutation must fail: $($mutation.Name)"
        Assert-GMTrue ($mutant.Stderr.Contains($mutation.Expected)) "Mutation missed intended assertion: $($mutation.Name)"
        Write-Output "PASS: regression rejected $($mutation.Name)"
    }
} finally {Complete-ProjectDevelopmentPaths -Context $context}
