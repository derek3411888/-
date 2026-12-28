$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GameMaintenanceTestHelpers.ps1')
$root = Split-Path $PSScriptRoot -Parent
$context = Initialize-ProjectDevelopmentPaths -ProjectRoot $root -RunName 'account-login-host'
try {
    $source = [IO.File]::ReadAllText((Join-Path $root 'payload\全自動.ahk'))
    $fn = [regex]::Match($source,'(?ms)^DetectWutheringAndExit\(&loginDetected := false\) \{.*?(?=^WutheringUpdateProcessAlive\()').Value
    if (-not $fn) { throw 'Missing production detection loop' }
    # 直接測試發行腳本的選服與交接分支。替換所有外部副作用，不讀寫遊戲設定。
    $route=[regex]::Match($source,'(?ms)^; 排程只在確認登入頁.*?(?=^ShowTip\("🟢 已啟動 LRMC)').Value
    if(!$route.Contains('Run(lrmcCmd)')){throw '找不到正式交接程式'}
    $route=$route.Replace('Run(lrmcCmd)','TestDispatch()').Replace('ExitApp','return')
    $checks=foreach($name in @('ScheduledLoginMatches','RejectScheduledLogin','RewardMonitorFinish')){
        $part=[regex]::Match($source,'(?ms)^'+$name+'\([^\r\n]*\) \{.*?^\}').Value
        if(!$part){throw "缺少驗證函式 $name"}
        $part.Replace('ExitApp','return')
    }
    $fixture = @"
#Requires AutoHotkey v2.0
#Include $root\測試\GameMaintenanceFixtures.ahk
#Include $root\payload\GameAccountLogin.ahk
global CURRENT_SERVER_TARGET := "", SERVER_LOGIN_PROOF := 0, GM_CONTROLLER := {managed:false}
global REMOTE_STOP_IN_PROGRESS := false, EXITING_FROM_TRAY := false, __RESTART_IN_PROGRESS := false
global __NEXTSERVER_RESTART := false, __CLEAN_FINAL_EXIT_REQUESTED := false, REMOTE_CONTROL_ACTIVE := false
global REMOTE_SERVER_SWITCH_PENDING := false, REMOTE_UPDATE_RESTART_NONCE := 0, CRASH_RESTART_MODE := false
global AhkExe := "fixture", MAIL_NOTIFY_ENABLED := false, isRestart := false, prevCode := ""
global dispatched := 0, retries := 0, selected := 0, stage := 0, completions := 0
global WUTHERING_NO_WINDOW_TOLERANCE := 3, tick := 100000, captures := 0, accountCalls := 0, scenario := "owned"
; 預設尚未在主畫面，另以就緒情境驗證不需等到未知狀態逾時。
global GM_GAME_MAINTENANCE_HIT := false
WaitEscMenuOCR(args*) => scenario = "single"
GMTest_Run(TestAccountLoginRoute)
TestAccountLoginRoute() {
    global accountCalls,captures,scenario,CURRENT_SERVER_TARGET
    for mode in ["owned","embedded"] {
        accountCalls := 0, captures := 0, scenario := mode
        result := DetectWutheringAndExit(&detected)
        GMTest_Assert(accountCalls = 1, "KURO account login must be handled before returning normal login UI: " mode)
        GMTest_Assert(result = "login" && detected, "click attempt still requires a subsequent real login-screen observation")
        GMTest_Assert(captures >= (mode = "owned" ? 1 : 2), "subsequent normal login observations still run")
    }
    scenario := "ready", captures := 0
    GMTest_Assert(DetectWutheringAndExit(&detected) = "ready" && !detected,"未排程可用既有主畫面")
    CURRENT_SERVER_TARGET := "Asia", scenario := "early", captures := 0
    GMTest_Assert(DetectWutheringAndExit(&detected) = "login" && detected && captures = 1,"完整連接按鈕出現就開始選服")
    ; MYTUF 兩次在約 30 秒因相似圖示提前結束，實際連接按鈕可在 43 秒後才出現。
    ; 排程必須等真實登入證據，不得在選服前用主畫面模板取代登入判斷。
    global tick, readyProbes
    for mode in ["late","missing","dialogDelay","updateDelay"] {
        scenario := mode, captures := 0, tick := 100000, readyProbes := 0
        result := DetectWutheringAndExit(&detected)
        GMTest_Assert(!readyProbes,"待驗服時不得以主畫面模板提早判定 ready")
        if mode = "missing"
            GMTest_Assert(result = "unknown" && !detected && tick >= 220000 && tick < 270000,"無登入證據時應有界等待並拒絕交接")
        else
            GMTest_Assert(result = "login" && detected && tick >= 143000,"載入較慢仍須進入選服流程")
    }
    TestScheduledRoutes()
}

TestScheduledRoutes() {
    global scenario,dispatched,retries,selected,stage,completions,SERVER_LOGIN_PROOF,CURRENT_SERVER_TARGET,isRestart,prevCode
    ; 重播第二服沿用第一服主畫面，以及錄影期間遊戲或排程被換掉的情境。
    for mode in ["ready","unknown","repeat","wrong","no_click","changed","replaced","next_day","recording","normal","grace","single"] {
        scenario := mode, dispatched := 0, retries := 0, selected := 0, stage := 0, SERVER_LOGIN_PROOF := 0
        CURRENT_SERVER_TARGET := mode = "single" ? "" : "Asia"
        isRestart := mode = "repeat", prevCode := isRestart ? "SERVER_SWITCH_UNVERIFIED" : ""
        TestActualRoute()
        permitted := mode = "normal" || mode = "grace" || mode = "single"
        GMTest_Assert(dispatched = (permitted ? 1 : 0),"不允許未驗服派送：" mode)
        GMTest_Assert(retries = (permitted || mode = "repeat" ? 0 : 1),"連續未驗服不得反覆重啟：" mode)
        if mode = "single"
            continue
        completions := 0
        pending := {key:"20261227|Asia|test",pendingAt:"2026-12-27 19:00:00",pendingReason:"fixture"}
        result := RewardMonitorFinish(pending)
        GMTest_Assert(result = (permitted ? "completed" : "failed") && completions = (permitted ? 1 : 0),"未確認不可記完成：" mode)
        pending.key := "20261227|HMT(HK,MO,TW)|test"
        GMTest_Assert(RewardMonitorFinish(pending) = "failed","第一服收尾不可記到第二服")
    }
}
TestActualRoute() {
    global SERVER_LOGIN_PROOF
    loginDetected := !InStr(",ready,unknown,repeat,single,","," scenario ",")
    detectState := loginDetected ? "login" : (scenario = "unknown" ? "unknown" : "ready")
    gate := {mode:"normal"}, deferredRecording := scenario = "recording"
$route
}
TrySelectScheduledServer(*) {
    global selected
    selected++
    return scenario != "wrong"
}
WaitGameReadyAfterConnect(*) {
    global stage
    stage := 1
    return {ok:true,phase:scenario = "no_click" ? "initial" : scenario = "grace" ? "loading_grace_ready" : "connected_ready"}
}
TestDispatch() {
    global dispatched
    GMTest_Assert(CURRENT_SERVER_TARGET = "" || selected = 1,"必須真正呼叫選服流程")
    dispatched++
}
RequestRestart(*) {
    global retries
    retries++
}
TryStartScreenRecording(*) {
    global stage
    stage := 2
}
HandleCycleFinishAndShutdown(*) {
    global completions
    completions++
    return true
}
SaveRewardMonitorRuntimeState(*) => true
RewardMonitorPendingMatchesDisk(*) => true
GMHost_GameIdentityKey(*) => (scenario = "replaced" && stage) || stage = 2 ? "other" : "original"
GM_LoginScheduleToken() => scenario = "changed" && stage ? "changed" : "original"
GMHost_StableIntent(*) => "RUN"
GetCurrentServerCycleKey() => scenario = "next_day" && stage ? "20261228" : "20261227"
GM_ConfirmLoginSchedule(*) => 0
GM_WaitForLoginGate(*) => true
GM_WaitForMaintenanceRecovery(*) => {ok:false,phase:"stopped"}
GM_MarkReady(*) => 0
RC_IsPaused(*) => false
ResetForegroundInputFailureStreak(*) => 0
TryStopScreenRecording(*) => 0
SendStartNotifyMail(*) => {ok:true}
$($checks -join [char]10)
MonotonicTickMs() {
    global tick
    tick += 1000
    return tick
}
Sleep(ms) {
    global tick
    tick += ms
}
WaitForWutheringGameWindow(args*) => 12
GetWutheringGameHwnd() => 12
GetWutheringWindowIdentity(hwnd,&pid,&class,&reason) {
    pid := 42, class := "UnrealWindow", reason := ""
    return true
}
PositionWutheringWindowTopRight(args*) => true
GM_GameMaintenanceProbe(args*) {
    global scenario,accountCalls
    GMTest_Assert(scenario != "owned" || accountCalls = 1,"owned login must run before maintenance probe can block in main PrintWindow")
    return false
}
TryAssistLoginTemplateBeforeOcr() => 0
ClickTemplateIfFound(args*) => false
RuntimeFiles_NewImagePath(args*) => "$($context.RunRoot)\absent.png"
ImagePutBuffer(args*) {
    global scenario,accountCalls
    GMTest_Assert(scenario != "owned" || accountCalls = 1,"main PrintWindow is never called while the owned login is unresolved")
    return {width:1280,height:720,Crop:(*) => {ImageSearch:(*)=>1}}
}
IsValidImagePutSearchHit(*) {
    global readyProbes
    if scenario = "late" || scenario = "missing" || scenario = "dialogDelay" {
        readyProbes++
        return true
    }
    return scenario = "ready"
}
ImagePutFile(args*) => 0
class RapidOcr {
    ocr_from_file(args*) {
        global captures,scenario
        global tick
        captures++
        if scenario = "updateDelay" && tick < 255000
            return [{text:"更新測試"},{text:""}]
        if scenario = "missing" || (scenario = "late" && tick < 143000) || (scenario = "dialogDelay" && tick < 260000)
            return [{text:""},{text:""}]
        if scenario = "embedded" && captures = 1
            return [{text:"KURO GAMES"},{text:"登录"},{text:"其他登录方式"}]
        if scenario = "ready"
            return [{text:"遊戲內"},{text:"主畫面"}]
        if scenario = "early"
            return [{text:"點擊連接",boxPoint:[{x:560,y:600},{x:720,y:600},{x:720,y:645}]},{text:"伺服器 HMT"}]
        return [{text:"點擊連接"},{text:"伺服器 Asia"}]
    }
}
HandleWutheringAccountLogin(hwnd,blocks,width,height,capturedAt,&io) {
    global accountCalls,scenario,tick
    if scenario = "dialogDelay" && tick < 242000
        return true
    if blocks.Length = 0 {
        if scenario = "owned" && accountCalls = 0 {
            accountCalls++
            return true
        }
        return false
    }
    if blocks[2].text != "登录"
        return false
    GMTest_Assert(hwnd = 12 && width = 1280 && height = 720 && capturedAt > 0,"route carries exact captured client and timestamp")
    accountCalls++
    return true
}
GH_IsCompletionText(text) => text = "更新測試"
HandleWutheringHotfix(args*) => "retry"
ShowTip(args*) => 0
WriteStep(args*) => 0
WriteStepResult(args*) => 0
WriteLog(args*) => 0
MuteWutheringAudioAtStartup(args*) => 0
TryMuteWutheringAudio(args*) => 0
$fn
"@
    $path = Join-Path $context.RunRoot 'account-login-route.ahk'
    [IO.File]::WriteAllText($path,$fixture,[Text.UTF8Encoding]::new($true))
    $r = Invoke-GMTestProcess $path $context 20
    if ($r.Stdout) { $r.Stdout }
    if ($r.Stderr) { $r.Stderr }
    Assert-GMEqual $r.ExitCode 0 'production account-login route'
} finally { Complete-ProjectDevelopmentPaths -Context $context }
