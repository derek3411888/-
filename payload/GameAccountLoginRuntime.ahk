#Requires AutoHotkey v2.0
#Include GameAccountLogin.ahk
#Include GameMaintenancePolicy.ahk

class GameAccountLoginIo {
    attempts := 0
    lastAttempt := 0
    lastReport := ""
    lastFailure := ""
    handle := 0
    __New(hwnd) {
        this.hwnd := hwnd
        pid := 0, className := "", reason := ""
        if !GetWutheringWindowIdentity(hwnd,&pid,&className,&reason) || className != "UnrealWindow"
            throw Error("登入點擊：遊戲視窗身分未通過")
        this.pid := pid
        this.handle := DllCall("OpenProcess","UInt",0x101000,"Int",false,"UInt",pid,"Ptr")
        if !this.handle
            throw Error("登入點擊：無法持有原遊戲程序")
        record := MPG_ReadHandleRecord(this.handle,pid)
        if !IsObject(record) || record.path != ResolveManagedTargetExePath("Client-Win64-Shipping.exe")
            throw Error("登入點擊：遊戲安裝路徑未通過")
        this.ocr := RapidOcr()
    }
    __Delete() {
        if this.handle
            DllCall("CloseHandle","Ptr",this.handle)
    }
    Now() => MonotonicTickMs()
    Alive() => WutheringUpdateProcessAlive(this.handle)
    Rect(hwnd) {
        WinGetClientPos(&x,&y,&w,&h,"ahk_id " hwnd)
        return {x:x,y:y,w:w,h:h}
    }
    RootAt(x,y) {
        hit := GetWindowAtScreenPoint(x,y)
        return hit ? DllCall("GetAncestor","Ptr",hit,"UInt",2,"Ptr") : 0
    }
    SurfaceAllowed(hwnd) {
        try {
            if !hwnd || WinGetPID("ahk_id " hwnd) != this.pid
                return false
            if hwnd = this.hwnd
                return WinGetClass("ahk_id " hwnd) = "UnrealWindow"
            ; A same-PID window alone is insufficient: it must be an owned dialog.
            return WinGetClass("ahk_id " hwnd) = "#32770"
                && GetWindowRelationToTarget(hwnd,this.hwnd) = "same_root_owner"
        }
        return false
    }
    VisibleStack() {
        stack := []
        ; WinGetList is top-to-bottom Z order. Examine every overlapping window,
        ; not just sample points: a small foreign overlay must never enter OCR.
        for hwnd in WinGetList() {
            if WinGetMinMax("ahk_id " hwnd) = -1
                continue
            cloaked := 0
            if DllCall("dwmapi\DwmGetWindowAttribute","Ptr",hwnd,"UInt",14,"UInt*",&cloaked,"UInt",4) != 0
                throw Error("無法驗證登入擷取的視窗可見性")
            if cloaked
                continue
            WinGetPos(&x,&y,&w,&h,"ahk_id " hwnd)
            stack.Push({hwnd:hwnd,rect:{x:x,y:y,w:w,h:h}})
            if hwnd = this.hwnd
                break
        }
        return stack
    }
    Unoccluded(rect,stack,&blocker := 0) {
        ; 僅記下第一個會擋住客戶區的視窗，不讀取其他程式的標題或畫面。
        blocker := 0
        for entry in stack {
            if entry.hwnd = this.hwnd
                return true
            r := entry.rect
            if r.x < rect.x+rect.w && r.x+r.w > rect.x && r.y < rect.y+rect.h && r.y+r.h > rect.y
                && !this.SurfaceAllowed(entry.hwnd) {
                blocker := entry
                return false
            }
        }
        return false
    }
    Surface(rect) {
        owned := false
        if rect.w < 500 || rect.h < 280
            return {ok:false,owned:false}
        for fx in [0.01,0.5,0.99] {
            for fy in [0.01,0.5,0.99] {
                root := this.RootAt(Round(rect.x+rect.w*fx),Round(rect.y+rect.h*fy))
                if !this.SurfaceAllowed(root)
                    return {ok:false,owned:false}
                owned := owned || root != this.hwnd
            }
        }
        return {ok:true,owned:owned}
    }
    HasVisibleOwnedDialog() {
        for entry in this.VisibleStack() {
            if entry.hwnd != this.hwnd && this.SurfaceAllowed(entry.hwnd)
                return true
        }
        return false
    }
    Capture(rect) => ImagePutBuffer({Screenshot:[rect.x,rect.y,rect.w,rect.h]})
    MoveMouse(x,y) => MouseMove(x,y,0)
    ClickMouse(x,y) => MouseClick("Left",x,y)
    ReadInputActivity() {
        ; Do not move an unrelated app's drag, modifier-click, menu or size loop.
        ; Only boolean activity is retained, never key text or window contents.
        held := false
        for key in [1,2,4,5,6,16,17,18,91,92]
            held := held || (DllCall("GetAsyncKeyState","Int",key,"Short") & 0x8000) != 0
        info := Buffer(8+6*A_PtrSize+16,0)
        NumPut("UInt",info.Size,info)
        if !DllCall("GetGUIThreadInfo","UInt",0,"Ptr",info,"Int")
            return 0
        return {held:held,flags:NumGet(info,4,"UInt"),capture:NumGet(info,8+2*A_PtrSize,"Ptr")}
    }
    InputQuiescent() {
        activity := this.ReadInputActivity()
        return IsObject(activity) && !activity.held && !activity.capture && !(activity.flags & 0x1e)
    }
    Intent() {
        global GM_CONTROLLER
        if !IsObject(GM_CONTROLLER) || GM_CONTROLLER.state.phase = "SKIPPED_UPDATE_DAY"
            return "STOP"
        intent := GMHost_StableIntent(GM_CONTROLLER)
        return intent = "RUN" && !GetInteractiveDesktopState().ok ? "PAUSE" : intent
    }
    FinalGuard(obs,requireDay := true) {
        global GM_CONTROLLER
        try {
            rect := this.Rect(this.hwnd)
            target := this.Rect(obs.targetHwnd)
            age := this.Now()-obs.capturedAt
            return this.Intent() = "RUN" && this.Alive() == true
                && GetWutheringGameHwnd() = this.hwnd && WinGetPID("ahk_id " this.hwnd) = this.pid
                && rect.x = obs.originX && rect.y = obs.originY && rect.w = obs.width && rect.h = obs.height
                && target.x = obs.targetOriginX && target.y = obs.targetOriginY
                && target.w = obs.targetWidth && target.h = obs.targetHeight
                && this.SurfaceAllowed(obs.targetHwnd)
                && this.RootAt(rect.x+obs.candidate.x,rect.y+obs.candidate.y) = obs.targetHwnd
                && age >= 0 && age <= 5000
                && (!requireDay || Floor((RC_UnixMs()+28800000)/86400000) = GM_CONTROLLER.stableGateDay)
        }
        return false
    }
    Observe(connect := false) {
        ; 只保存未通過的階段，不將頁面文字、帳號或畫面內容寫入診斷。
        obs := {candidate:0,accountDialog:false,capturedAt:this.Now(),width:0,height:0,reason:"not_ready"}
        path := RuntimeFiles_NewImagePath("account_login")
        try {
            rect := this.Rect(this.hwnd)
            stack := this.VisibleStack(), beforeTargets := Map()
            for entry in stack {
                if this.SurfaceAllowed(entry.hwnd)
                    beforeTargets[entry.hwnd] := this.Rect(entry.hwnd)
            }
            if this.Intent() != "RUN" || this.Alive() != true
                return obs
            if !this.Unoccluded(rect,stack,&blocker) {
                obs.reason := "occluded"
                obs.detail := IsObject(blocker)
                    ? "上層視窗重疊 hwnd=" blocker.hwnd " 大小=" blocker.rect.w "x" blocker.rect.h
                    : "可見視窗清單找不到原遊戲視窗"
                return obs
            }
            if !this.Surface(rect).ok {
                obs.reason := "occluded"
                obs.detail := "遊戲客戶區尺寸或取樣點的視窗歸屬未通過"
                return obs
            }
            ; PrintWindow(main UnrealWindow) omits the owned KURO login dialog.
            ; Capture only the verified visible client, never PrintWindow the dialog.
            frame := this.Capture(rect)
            obs.width := frame.width, obs.height := frame.height
            obs.originX := rect.x, obs.originY := rect.y
            ImagePutFile({Buffer:frame},path)
            ocrStart := this.Now()
            blocks := this.ocr.ocr_from_file(path,,true)
            elapsed := this.Now()-ocrStart
            obs.accountDialog := GL_IsAccountDialog(blocks)
            obs.candidate := connect ? GL_ConnectCandidate(blocks,frame.width,frame.height)
                : GL_Classify(blocks,frame.width,frame.height)
            obs.reason := "no_button"
            if IsObject(obs.candidate) {
                obs.reason := "changed"
                obs.targetHwnd := this.RootAt(rect.x+obs.candidate.x,rect.y+obs.candidate.y)
                if !beforeTargets.Has(obs.targetHwnd) {
                    obs.candidate := 0
                    return obs
                }
                ; Pin dialog geometry BEFORE capture, not after a potentially slow OCR.
                target := beforeTargets[obs.targetHwnd]
                obs.targetOriginX := target.x, obs.targetOriginY := target.y
                obs.targetWidth := target.w, obs.targetHeight := target.h
                obs.targetX := rect.x+obs.candidate.x-target.x
                obs.targetY := rect.y+obs.candidate.y-target.y
                ; 慢速辨識後須看得到相同筆畫才能以重拍時間計算五秒期限。
                ; 原始座標、程序、前景、遮擋與第二次完整辨識依舊分別驗證。
                if elapsed >= 4000 {
                    refreshedAt := this.Now()
                    if elapsed > 90000 || this.Intent() != "RUN" || !this.Unoccluded(rect,this.VisibleStack())
                        || !this.Surface(rect).ok || !GM_OcrButtonUnchanged(frame,this.Capture(rect),obs.candidate) {
                        obs.candidate := 0
                        return obs
                    }
                    obs.capturedAt := refreshedAt
                }
                if !this.Unoccluded(rect,this.VisibleStack()) || !this.Surface(rect).ok || !this.FinalGuard(obs,false)
                    obs.candidate := 0
                else
                    obs.reason := ""
            }
        } finally {
            try FileDelete(path)
        }
        return obs
    }
    ClickVisibleCandidate(obs) {
        ; A real click naturally activates the visible account dialog. Windows may
        ; deny SetForegroundWindow while another app owns focus; do not make that
        ; programmatic request a prerequisite or weaken the generic input helper.
        oldMode := A_CoordModeMouse
        try {
            if obs.targetX < 0 || obs.targetY < 0 || obs.targetX >= obs.targetWidth || obs.targetY >= obs.targetHeight
                || !this.FinalGuard(obs) || !this.InputQuiescent() || !this.Unoccluded(this.Rect(this.hwnd),this.VisibleStack())
                return this.Reject("click_guard")
            x := Round(obs.originX+obs.candidate.x), y := Round(obs.originY+obs.candidate.y)
            CoordMode("Mouse","Screen")
            this.MoveMouse(x,y)
            RawSleep(80)
            priorCritical := Critical("On")
            try {
                if !this.FinalGuard(obs) || !GetInteractiveDesktopState().ok || !this.InputQuiescent()
                    || !this.Unoccluded(this.Rect(this.hwnd),this.VisibleStack())
                    return this.Reject("click_guard")
                ; 連接流程須在游標移動後、真正送出前再取得命令鎖與保存意圖。
                if !this.CommitClick(obs,x,y)
                    return this.Reject("commit_guard")
            } finally Critical(priorCritical)
            WriteLog("已用實體滑鼠點擊已驗證的按鈕 | hwnd=" obs.targetHwnd " pid=" this.pid
                " screen=" x "," y " | context=" obs.candidate.label,"INFO")
            return true
        } catch {
            return this.Reject("click_exception")
        } finally CoordMode("Mouse",oldMode)
    }
    CommitClick(obs,x,y) {
        this.ClickMouse(x,y)
        return true
    }
    Reject(stage,detail := "") {
        this.lastFailure := stage
        ; Diagnostic metadata only: never record account text, OCR contents or secrets.
        ; WARN invokes desktop error snapshots in the host; keep this text-only.
        try WriteLog("帳號登入未點擊 | stage=" stage " hwnd=" this.hwnd " pid=" this.pid " " detail,"INFO")
        return false
    }
    Confirm(obs) {
        global GM_CONTROLLER
        this.lastFailure := ""
        if this.Intent() != "RUN"
            return this.Reject("intent")
        if this.Alive() != true
            return this.Reject("process")
        if !GMHost_RecheckStableDay(GM_CONTROLLER).ok
            return this.Reject("day_gate")
        if !this.FinalGuard(obs)
            return this.Reject("initial_guard","age_ms=" (this.Now()-obs.capturedAt) " gate_day=" GM_CONTROLLER.stableGateDay
                " current_day=" Floor((RC_UnixMs()+28800000)/86400000))
        ; Re-OCR the verified visible dialog immediately before physical input.
        fresh := this.Observe()
        if fresh.width != obs.width || fresh.height != obs.height
            || !GH_Same(obs.candidate,fresh.candidate) || !this.FinalGuard(fresh)
            || fresh.targetHwnd != obs.targetHwnd
            return this.Reject("fresh_candidate")
        return this.ClickVisibleCandidate(fresh)
    }
}

; 連接只允許遊戲本身，不沿用帳號彈窗允許的同程序對話框。
class GameConnectIo extends GameAccountLoginIo {
    sent := false
    generation := -1
    token := ""
    SurfaceAllowed(hwnd) => hwnd = this.hwnd && super.SurfaceAllowed(hwnd)
    Intent() {
        if this.generation >= 0 && !IsRemoteHookGenerationCurrent("RUN",this.generation)
            return "STOP"
        return super.Intent()
    }
    Foreground() => DllCall("GetForegroundWindow","Ptr")
    foregroundRequested := false
    RequestForeground() => DllCall("user32\SetForegroundWindow","Ptr",this.hwnd,"Int")
    TryRequestForeground(confirmedToken) {
        ; 只對原本的遊戲程序提出一次一般前景請求。不點標題列、不發快捷鍵；
        ; 若 Windows 拒絕，仍可在原等待期限內由使用者自行切回。
        priorCritical := Critical("On")
        try {
            if this.foregroundRequested || this.sent || this.generation >= 0
                || confirmedToken = "" || confirmedToken != this.token || confirmedToken != GM_LoginScheduleToken()
                || this.Intent() != "RUN" || this.Alive() != true || !this.InputQuiescent()
                || GetWutheringGameHwnd() != this.hwnd || WinGetPID("ahk_id " this.hwnd) != this.pid
                || !this.SurfaceAllowed(this.hwnd) || this.Foreground() = this.hwnd
                return false
            this.foregroundRequested := true
            this.RequestForeground()
            return true
        } finally Critical(priorCritical)
    }
    FinalGuard(obs,requireDay := true) {
        global GM_CONTROLLER
        return !this.sent && this.Foreground() = this.hwnd && this.token = GM_LoginScheduleToken()
            && super.FinalGuard(obs,requireDay && !GM_CONTROLLER.managed)
    }
    Confirm(obs) {
        global CURRENT_SERVER_TARGET
        if !IsObject(obs.candidate) || !this.FinalGuard(obs,false)
            return false
        ; 切服完可能被人工變更；遠端恢復只讀，不代替使用者重選區服。
        if CURRENT_SERVER_TARGET != "" && !VerifyLoginServerTarget(this.hwnd,CURRENT_SERVER_TARGET,1800,2,"連接前").ok
            return false
        fresh := this.Observe(true)
        return GH_Same(obs.candidate,fresh.candidate) && this.FinalGuard(fresh)
            && this.ClickVisibleCandidate(fresh)
    }
    CommitClick(obs,x,y) {
        mutex := 0
        if this.generation >= 0 && !AcquireRemoteHookGenerationGuard("RUN",this.generation,&mutex,"連接前")
            return false
        try {
            if !this.FinalGuard(obs) || !this.InputQuiescent() || !GM_MarkConnectAttempt(this.hwnd)
                return false
            ; 持久化後即消耗此輪機會；寫入期間失焦也不補點。
            if !this.FinalGuard(obs) || !this.InputQuiescent() || !this.Unoccluded(this.Rect(this.hwnd),this.VisibleStack()) {
                this.sent := true
                return false
            }
            this.sent := true
            this.ClickMouse(x,y)
            return true
        } finally {
            if mutex
                ReleaseRemoteHookGenerationGuard(&mutex)
        }
    }
}

HandleWutheringAccountLogin(hwnd,blocks,width,height,capturedAt,&io) {
    static lastBlockedReport := 0
    backgroundAccount := GL_IsAccountDialog(blocks)
    try {
        if !IsObject(io) || io.hwnd != hwnd || io.Alive() != true {
            replacement := GameAccountLoginIo(hwnd)
            if IsObject(io) {
                ; A recreated HWND must not reset this detection session's budget.
                replacement.attempts := io.attempts, replacement.lastAttempt := io.lastAttempt
            }
            io := replacement
        }
        if !backgroundAccount && !io.HasVisibleOwnedDialog()
            return false
        obs := io.Observe()
        if !IsObject(obs.candidate) {
            if MonotonicTickMs()-lastBlockedReport >= 30000 {
                lastBlockedReport := MonotonicTickMs()
                WriteStep("帳號登入等待","帳號／所屬彈窗尚未取得唯一可安全點擊的登入按鈕；不輸入密碼、不處理驗證碼", "WARN")
            }
            return true
        }
        result := GL_Attempt(io,obs)
        report := result "|" io.attempts
        if report != io.lastReport {
            io.lastReport := report
            WriteStep("帳號登入",result = "clicked"
                ? "已實體點擊登入；等待帳號視窗消失及後續登入／主畫面驗證，尚未宣告成功"
                : (result = "limit" ? "登入已嘗試 3 次仍未完成；停止重複點擊，保留目前伺服器進度"
                    : "偵測到登入按鈕；等待新鮮畫面及安全輸入條件"))
        }
    } catch as err {
        WriteLog("帳號登入點擊未完成：" err.Message,"WARN")
        ; Unknown account-dialog/capture failures must not become server-ready UI.
        return true
    }
    ; Account dialog must not fall through as a ready server-selection screen.
    return true
}
