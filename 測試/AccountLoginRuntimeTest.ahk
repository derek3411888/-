#Requires AutoHotkey v2.0
#Include GameMaintenanceFixtures.ahk
#Include ..\payload\GameAccountLoginRuntime.ahk
#Include ..\payload\GameHotfixRecovery.ahk
global GM_CONTROLLER := {state:{phase:"NORMAL"},stableGateDay:1}, testState := "RUN"
global testPid := 42, testHwnd := 12, testWidth := 1280, testDay := 1, testClicks := 0
global afterActivate := "", beforeClick := "", allowDayRefresh := false, diagnosticLogs := [], diagnosticLevels := []
global testElapsed := 0, foregroundMode := "exact", requestReturn := true
global testOverlay := false
global testActivity := {held:false,capture:0,flags:0}, activityAfterMove := 0
global testMoves := 0
GMTest_Run(TestRuntime)
class RuntimeFixture extends GameAccountLoginIo {
    __New() {
        this.hwnd := 12, this.pid := 42, this.tick := 10000, this.aliveFlag := true
        this.fresh := {candidate:{x:640,y:430,label:"登录"},width:1280,height:720,capturedAt:10000,
            originX:100,originY:50,targetHwnd:24,targetX:340,targetY:230,
            targetOriginX:400,targetOriginY:250,targetWidth:600,targetHeight:400,accountDialog:true}
    }
    __Delete() => 0
    Now() {
        global testElapsed
        return this.tick+testElapsed
    }
    Alive() => this.aliveFlag
    Observe() => this.fresh
    Rect(hwnd) {
        global testWidth
        return hwnd = 12 ? {x:100,y:50,w:testWidth,h:720} : {x:400,y:250,w:600,h:400}
    }
    RootAt(x,y) => 24
    SurfaceAllowed(hwnd) => hwnd = 24
    HasVisibleOwnedDialog() => true
    RequestForeground(hwnd) => TestActivate(hwnd)
    VisibleStack() {
        global testOverlay
        stack := [{hwnd:12,rect:this.Rect(12)}]
        if testOverlay
            stack.InsertAt(1,{hwnd:99,rect:{x:200,y:100,w:10,h:10}})
        return stack
    }
    ReadInputActivity() => testActivity
    MoveMouse(x,y) {
        global activityAfterMove,testActivity,testMoves
        GMTest_Assert(x = 740 && y = 480,"physical pointer goes to verified screen point")
        testMoves++
        if IsObject(activityAfterMove)
            testActivity := activityAfterMove.value
    }
    ClickMouse(x,y) {
        global testClicks
        GMTest_Assert(x = 740 && y = 480,"physical click uses same verified screen point")
        testClicks++
    }
}
ResetFixture() {
    global testState,testPid,testHwnd,testWidth,testDay,testClicks,afterActivate,beforeClick,allowDayRefresh,GM_CONTROLLER,diagnosticLogs,diagnosticLevels
    global testElapsed,foregroundMode,requestReturn,testOverlay,testActivity,activityAfterMove,testMoves
    testState := "RUN", testPid := 42, testHwnd := 12, testWidth := 1280, testDay := 1, testClicks := 0
    afterActivate := "", beforeClick := "", allowDayRefresh := false, GM_CONTROLLER.stableGateDay := 1
    diagnosticLogs := [], diagnosticLevels := []
    testElapsed := 0, foregroundMode := "exact", requestReturn := true
    testOverlay := false
    testActivity := {held:false,capture:0,flags:0}, activityAfterMove := 0
    testMoves := 0
}
; 所有輸入包裝皆以計數器替代；不啟動遊戲、不移動實體指標。
global CURRENT_SERVER_TARGET := "", correctServer := true
GM_LoginScheduleToken() => "固定排程"
GM_BeforeConnect() => true
GM_MarkConnectAttempt(hwnd) => hwnd = 12
VerifyLoginServerTarget(args*) => {ok:correctServer}
IsRemoteHookGenerationCurrent(args*) => false
AcquireRemoteHookGenerationGuard(args*) => false
ReleaseRemoteHookGenerationGuard(args*) => 0
class ConnectFixture extends GameConnectIo {
    __New() {
        this.hwnd := 12, this.pid := 42, this.token := "固定排程", this.active := 12
        this.fresh := {candidate:{x:640,y:430,label:"点击连接"},width:1280,height:720,capturedAt:10000,
            originX:100,originY:50,targetHwnd:12,targetX:640,targetY:430,
            targetOriginX:100,targetOriginY:50,targetWidth:1280,targetHeight:720}
    }
    __Delete() => 0
    Foreground() => this.active
    Now() => 10000+testElapsed
    Alive() => true
    Observe(args*) => this.fresh
    Rect(hwnd) => {x:100,y:50,w:1280,h:720}
    RootAt(x,y) => 12
    SurfaceAllowed(hwnd) => hwnd = 12
    VisibleStack() => [{hwnd:12,rect:this.Rect(12)}]
    busy := false
    InputQuiescent() => !this.busy
    MoveMouse(x,y) => 0
    requests := 0
    RequestForeground() {
        ; 刻意不改 active，確保 API 接受請求也不能當成已取得前景。
        this.requests++
        return true
    }
    ClickMouse(x,y) {
        global testClicks
        testClicks++
    }
}
TestRuntime() {
    global CURRENT_SERVER_TARGET,correctServer,GM_CONTROLLER
    GM_CONTROLLER.managed := false
    ; 測試正式請求守門，所有視窗、程序及實際切換都以替身代替。
    for issue in ["正常","已在前景","失效排程","遠端恢復","暫停","停止","已送出","不同視窗","不同程序","輸入忙碌"] {
        ResetFixture(), io := ConnectFixture(), io.active := 99
        switch issue {
            case "已在前景": io.active := 12
            case "失效排程": io.token := "失效排程"
            case "遠端恢復": io.generation := 7
            case "暫停": testState := "PAUSE"
            case "停止": testState := "STOP"
            case "已送出": io.sent := true
            case "不同視窗": testHwnd := 13
            case "不同程序": testPid := 43
            case "輸入忙碌": io.busy := true
        }
        io.TryRequestForeground(io.token), io.TryRequestForeground(io.token)
        GMTest_Assert(io.requests = (issue = "正常" ? 1 : 0) && testClicks = 0,"切前景安全限制：" issue)
    }
    for fault in ["失焦","過期","暫停","停止","錯服","命令","排程","正常"] {
        ResetFixture(), io := ConnectFixture(), correctServer := true
        switch fault {
            case "失焦": io.active := 13
            case "過期": io.fresh.capturedAt := 1
            case "暫停": testState := "PAUSE"
            case "停止": testState := "STOP"
            case "錯服": CURRENT_SERVER_TARGET := "Asia", correctServer := false
            case "命令": io.generation := 42
            case "排程": io.token := "變更"
        }
        io.Confirm(io.fresh), io.Confirm(io.fresh)
        GMTest_Assert(testClicks = (fault = "正常" ? 1 : 0),"連接守門：" fault)
        CURRENT_SERVER_TARGET := ""
    }
    global testState,testPid,testHwnd,testWidth,testDay,testClicks,afterActivate,beforeClick,allowDayRefresh,diagnosticLogs,diagnosticLevels
    global testElapsed,foregroundMode,requestReturn,testOverlay,testActivity,activityAfterMove,testMoves
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone()
    GMTest_Assert(io.Confirm(obs) && testClicks = 1,"actual Confirm reaches physical-click wrapper only after fresh verification")
    GMTest_Assert(io.HasOwnProp("lastFailure") && io.lastFailure = "","successful click leaves no failure diagnosis")
    for field in ["pause","stop","pid","hwnd","size","day","exit","stale","future"] {
        ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone()
        switch field {
            case "pause": testState := "PAUSE"
            case "stop": testState := "STOP"
            case "pid": testPid := 99
            case "hwnd": testHwnd := 13
            case "size": testWidth := 1300
            case "day": testDay := 2
            case "exit": io.aliveFlag := false
            case "stale": obs.capturedAt := 4999
            case "future": obs.capturedAt := 10001
        }
        GMTest_Assert(!io.Confirm(obs) && testClicks = 0,"actual runtime guard rejects " field)
        expectedStage := field = "pause" || field = "stop" ? "intent" : (field = "exit" ? "process" : (field = "day" ? "day_gate" : "initial_guard"))
        GMTest_Assert(io.lastFailure = expectedStage,"failed Confirm identifies first rejected stage: " field)
        GMTest_Assert(diagnosticLogs.Length = 1 && InStr(diagnosticLogs[1],"stage=" expectedStage),"rejection reaches production diagnostic log")
        GMTest_Assert(diagnosticLevels[1] = "INFO","diagnostic metadata must not trigger WARN error screenshot capture/publication")
    }
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), io.fresh.candidate := 0
    GMTest_Assert(!io.Confirm(obs) && testClicks = 0,"button disappears after activation: no click")
    GMTest_Assert(io.lastFailure = "fresh_candidate","missing fresh candidate is diagnosed separately from activation")
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), io.fresh.candidate := {x:800,y:430,label:"登录"}
    GMTest_Assert(!io.Confirm(obs) && testClicks = 0,"changed button location after activation: no click")
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), beforeClick := "PAUSE"
    GMTest_Assert(!io.Confirm(obs) && testClicks = 0,"PAUSE after physical movement is honored")
    GMTest_Assert(io.lastFailure = "click_guard","final input rejection preserves its diagnosis")
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), foregroundMode := "", requestReturn := false
    GMTest_Assert(io.Confirm(obs) && testClicks = 1,"visible verified login physically activates itself even when programmatic foreground is denied")
    GMTest_Assert(testElapsed = 80,"no foreground polling or repeated caption/Alt input is required")
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), testOverlay := true
    GMTest_Assert(!io.Confirm(obs) && testClicks = 0,"foreign overlay anywhere in login capture blocks dedicated physical input")
    for activity in [0,{held:true,capture:0,flags:0},{held:false,capture:99,flags:0},
        {held:false,capture:0,flags:2},{held:false,capture:0,flags:4},{held:false,capture:0,flags:16}] {
        ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), testActivity := activity
        GMTest_Assert(!io.Confirm(obs) && testClicks = 0 && testMoves = 0,"query failure, held button/modifier, capture/menu/move-size blocks movement")
        ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), activityAfterMove := {value:activity}
        GMTest_Assert(!io.Confirm(obs) && testClicks = 0 && testMoves = 1,"new capture or held input after movement blocks click")
    }
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), requestReturn := false
    GMTest_Assert(io.Confirm(obs) && testClicks = 1,"native return alone does not reject an already verified foreground")
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), beforeClick := "STOP"
    GMTest_Assert(!io.Confirm(obs) && testClicks = 0,"final physical-input guard honors STOP arriving after OCR")
    GMTest_Assert(io.lastFailure = "click_guard","click-wrapper failure cannot be reported as successful input")
    ResetFixture(), io := RuntimeFixture(), obs := io.fresh.Clone(), testDay := 2, allowDayRefresh := true
    GMTest_Assert(io.Confirm(obs) && testClicks = 1,"cross-day login rechecks new normal day before final input guard")
    ResetFixture(), io := RuntimeFixture(), io.fresh.candidate := 0
    blocks := [{text:"KURO GAMES"},{text:"帳號"},{text:"驗證碼"}]
    GMTest_Assert(HandleWutheringAccountLogin(12,blocks,1280,720,10000,&io),"non-actionable account modal must not fall through to normal account/server keywords")
}
WinGetClientPos(&x?,&y?,&w?,&h?,args*) {
    global testWidth
    w := testWidth, h := 720
}
WinGetPID(args*) {
    global testPid
    return testPid
}
GetWutheringGameHwnd() {
    global testHwnd
    return testHwnd
}
GMHost_StableIntent(args*) {
    global testState
    return testState
}
GetInteractiveDesktopState() => {ok:true}
RC_UnixMs() {
    global testDay
    return testDay*86400000
}
GMHost_RecheckStableDay(c) {
    global testDay,allowDayRefresh
    if testDay != c.stableGateDay {
        if !allowDayRefresh
            return {ok:false}
        c.stableGateDay := testDay
    }
    return {ok:true}
}
TestActivate(args*) {
    global afterActivate,testState,requestReturn
    if afterActivate != ""
        testState := afterActivate
    return requestReturn
}
ClickVerifiedWindowClientPoint(hwnd,x,y,pid,context,guard,prepare) {
    global testClicks,beforeClick,testState
    GMTest_Assert(hwnd = 24 && pid = 42 && x = 340 && y = 230,"exact owned-dialog client coordinates and physical-click action")
    if !prepare.Call()
        return false
    if beforeClick != ""
        testState := beforeClick
    if !guard.Call()
        return false
    testClicks++
    return true
}
; External I/O dependencies are not used by the isolated fixture constructor.
GetWutheringWindowIdentity(args*) => false
MPG_ReadHandleRecord(args*) => 0
ResolveManagedTargetExePath(args*) => ""
MonotonicTickMs() => 10000
WutheringUpdateProcessAlive(args*) => false
RuntimeFiles_NewImagePath(args*) => ""
ImagePutBuffer(args*) => 0
ImagePutFile(args*) => 0
GetWindowAtScreenPoint(args*) => 0
GetWindowRelationToTarget(args*) => "unrelated"
GetForegroundRelationToTarget(hwnd,&foreground) {
    global foregroundMode
    foreground := foregroundMode = "exact" ? hwnd : 99
    return foregroundMode
}
IsSafeInputWindowRelation(relation,policy) => relation = "exact" && policy = "root"
RawSleep(ms) {
    global testElapsed,beforeClick,testState
    testElapsed += ms
    if beforeClick != ""
        testState := beforeClick
}
class RapidOcr {
}
WriteStep(args*) => 0
WriteLog(message,level := "INFO",args*) {
    global diagnosticLogs,diagnosticLevels
    diagnosticLogs.Push(message)
    diagnosticLevels.Push(level)
}
