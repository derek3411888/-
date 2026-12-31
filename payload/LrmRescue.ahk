#Requires AutoHotkey v2.0
#Include LrmStallPolicy.ahk
#Include LrmScene.ahk

; 監測只讀本機，不逐筆傳送座標、任務名稱或事件。每個腳本會話擁有獨立游標及處置額度。
; API 的時間戳是 Unix 秒，網頁是毫秒；等待和退避都用單調時鐘。
class LrmRescue {
    __New() {
        this.policy := LrmStallPolicy()
        this.session := "", this.target := "", this.token := "", this.cursor := -1
        this.pending := 0, this.busy := false, this.observed := 0, this.sampleAt := 0
        this.lastUserReport := 0, this.receipt := 0
        this.api := 0, this.core := 0, this.hwnd := 0, this.identity := "", this.logPath := ""
        this.outcome := this.policy.Result("unavailable","等待遊戲與 LRMCAI")
        this.summary := "", this.message := "", this.progressAt := 0
        this.lastSample := -5000, this.lastReport := -60000
        this.lastImage := -30000, this.lastRequest := -15000, this.statusDirty := false
        this.catalog := 0, this.catalogAt := -90000, this.nextSample := 0
        this.ResetIncident()
    }

    ResetIncident() {
        this.attempts := 0, this.teleported := false, this.hold := false, this.uiSteps := 0
        this.previousAction := "", this.lastSignature := "", this.lastAction := -30000
        this.scene := 0, this.sceneAt := 0, this.modelText := "", this.check := 0
        this.autoAt := 0, this.manualUntil := 0, this.lastClean := 0
    }

    SetMessage(message) {
        if this.message != message
            this.message := message, this.statusDirty := true
    }

    ; ACCEPTED 僅代表排隊。對應同一命令的執行結果隨心跳帶回，避免後來的
    ; 自動救援或其他任務誤用前一次的成功訊息。
    Finish(nonce,ok) {
        if nonce && this.receipt && this.receipt.nonce=nonce && this.receipt.code="" {
            this.receipt.code := ok ? "APPLIED" : "UNCONFIRMED"
            this.receipt.detail := this.message
            this.statusDirty := true
        }
    }

    ; 不讓命令攜帶路徑、按鍵、座標或任務索引。時間戳、輪次、一次性 nonce 之外，
    ; 本機再以隨機代號綁定程序和任務，避免網頁上舊任務的確認套到新目標。
    Rotate() {
        this.token := Format("{:08X}{:08X}",Random(1,2147483647),Random(1,2147483647))
    }

    static Request(value,token,at,now) {
        if !RegExMatch(value,"^(snapshot|analyze|release|activate|unstick|teleport|retry|navigate|back|next|abandon|confirm):([A-Za-z0-9_-]{1,96}):(\d{13})\z",&m)
            || !(token == m[2]) || Integer(m[3]) != at || now-at < -30000 || now-at > 60000
            return ""
        return m[1]
    }

    Accept(command) {
        global __REWARD_MONITOR_ACTIVE, REMOTE_STOP_IN_PROGRESS, LRM_PREVIEW
        if !IsObject(command) || !command.HasOwnProp("rescue") || !command.HasOwnProp("sentAt")
            || !__REWARD_MONITOR_ACTIVE || REMOTE_STOP_IN_PROGRESS
            return {code:"REJECTED",detail:"裝置尚未確認救援目標"}
        now := MonotonicTickMs()
        action := LrmRescue.Request(command.rescue,this.token,command.sentAt,RC_UnixMs())
        if action = "" || !this.Allowed(action) || now-this.observed > 90000
            return {code:"REJECTED",detail:"救援目標或狀態已變更，請重新確認"}
        if this.busy || this.pending || now-this.lastRequest < 10000
            return {code:"BUSY",detail:"已有操作或仍在觀察，請稍後再試"}
        this.pending := {action:action, nonce:command.remoteNonce, target:this.target, token:this.token, auto:false,
            deadline:now+90000, signature:IsObject(this.scene) ? this.scene.signature : ""}
        this.receipt := {nonce:command.remoteNonce,code:"",detail:""}
        this.lastRequest := now, LRM_PREVIEW := 0
        this.SetMessage("已受理，等待本機重新核對")
        RC_BoostRescuePoll()
        ; 不在 Firestore 的 Critical 交易內跑 OCR、網路或送鍵。STOP 可取代排隊中的工作。
        return {code:"ACCEPTED",detail:"已排入本輪救援，請看裝置回報的實際結果"}
    }

    Cancel() {
        this.pending := 0, this.check := 0, this.scene := 0, this.modelText := ""
        this.policy.Reset()
        this.Rotate()
        this.manualUntil := MonotonicTickMs()+30000
        this.message := "", this.statusDirty := true
    }

    ; 同一份已解析狀態可供監測與網頁使用，避免每次心跳額外打開第二組連線。
    Fields(details,state) {
        global __REWARD_MONITOR_ACTIVE, __REWARD_MONITOR_COMPLETION_PENDING, LRM_BLOCKED
        details["rescueSupported"] := 1
        if !__REWARD_MONITOR_ACTIVE || __REWARD_MONITOR_COMPLETION_PENDING || state="OFFLINE" || state="STOP"
            return
        if this.receipt && this.receipt.code != "" {
            details["rescueResultNonce"] := this.receipt.nonce
            details["rescueResult"] := this.receipt.code
            details["rescueDetail"] := this.receipt.detail
        }
        details["rescueState"] := this.outcome.state
        details["rescueStatus"] := SubStr(this.message,1,140)
        details["rescueModel"] := SubStr(this.modelText,1,110)
        details["rescueSampleAt"] := this.sampleAt
        details["rescueProgressAt"] := this.progressAt
        details["rescueToken"] := this.token
        details["rescueActions"] := this.Actions()
        details["lrmProgress"] := this.summary
        details["lrmBlocked"] := LRM_BLOCKED
    }

    Actions() {
        global __RUNTIME_DIAGNOSTICS_ACTIVE
        if this.token = "" || !this.hwnd || this.pending || this.busy || !IsObject(this.core)
            return ""
        actions := __RUNTIME_DIAGNOSTICS_ACTIVE ? "snapshot|analyze" : "analyze"
        if RC_IsPaused() || !this.CanControl(this.core) || this.outcome.state="unavailable"
            return actions
        actions .= "|release|activate"
        if this.check
            return actions
        if this.SceneCurrent() && this.scene.action != "" && this.UiSafe(this.core,this.scene.action)
            actions .= "|" this.scene.action
        if this.CanMove(this.core) {
            if this.outcome.state="stuck" || this.outcome.state="suspect"
                actions .= "|unstick"
            if this.CanRoute(this.core)
                actions .= "|teleport|navigate"
            if this.HasTask(this.core)
                actions .= "|retry"
        }
        return actions
    }

    Allowed(action) => InStr("|" this.Actions() "|","|" action "|",true) > 0
    SceneCurrent() => IsObject(this.scene) && MonotonicTickMs()-this.sceneAt < 120000

    CanControl(core) {
        try return this.Valid(core) && core["run"]["running"] = 1 && core["run"]["paused"] = 0
            && core["playback"]["paused"] = 0 && core["flags"]["recording"] = 0 && this.HasTask(core)
        return false
    }

    Valid(core) {
        try return this.policy.FlagsValid(core["run"],"running","paused")
            && this.policy.FlagsValid(core["playback"],"playing","paused")
            && this.policy.FlagsValid(core["flags"],"recording","teleporting")
            && this.policy.FlagsValid(core["combat"],"combo_playing")
            && IsInteger(core["combat"]["enemies"]) && core["combat"]["enemies"]>=0
        return false
    }

    UiSafe(core,action) {
        ; 傳送常需打開地圖。此時不能用 Esc 破壞流程；若半分鐘連續為未知介面，
        ; 僅可處理已確認的教學及挑戰提示，不可在傳送中盲按。
        return this.CanControl(core) && !LrmScene.Overlay(core) && !core["playback"]["playing"] && !core["combat"]["combo_playing"]
            && !core["combat"]["enemies"] && (!core["flags"]["teleporting"]
            || (this.hints.unknown && this.hints.span >= 30 && RegExMatch(action,"^(next|confirm|abandon)$")))
    }

    CanMove(core) {
        return this.CanControl(core) && !LrmScene.Overlay(core) && core["flags"]["teleporting"] = 0
            && core["combat"]["combo_playing"] = 0 && core["combat"]["enemies"] = 0
            && core["playback"]["playing"] = 0
    }

    HasTask(core) {
        job := core["run"]["task"]
        return IsInteger(job["index"]) && job["index"] >= 0 && Type(job["name"])="String" && job["name"] != ""
            && Type(core["run"]["pack"])="String" && core["run"]["pack"] != ""
    }

    CanRoute(core) {
        return this.HasTask(core) && core["flags"]["has_route"] = 1
            && (core["run"]["task"]["type"] = "1" || core["run"]["task"]["type"] = "7")
    }

    ; 只有登入主畫面後原程序持有的視窗可作為操作目標。區服切換或任務重開均令舊命令失效。
    SessionKey(api,hwnd,identity) {
        global CURRENT_SERVER_TARGET, SERVER_SCHEDULE_INDEX, RUN_ID
        return RUN_ID "|" CURRENT_SERVER_TARGET "|" SERVER_SCHEDULE_INDEX "|" api.record.started
            . "|" api.record.pid "|" hwnd "|" identity "|" WinGetPID("ahk_id " hwnd)
    }

    TaskKey(core) {
        engine := core["run"], job := engine["task"]
        return engine["pack"] "|" job["index"] "|" job["name"] "|" job["type"] "|" engine["round"]["current"]
    }

    static WindowMatches(win,hwnd) {
        return hwnd && win["hwnd"] = hwnd && win["resolution_ok"] = 1
            && win["client_size"][1] = 1280 && win["client_size"][2] = 720
    }

    Events(api) {
        ; 啟動從最新序號開始；不重播舊事故。短暫 API 失敗仍能用位置及日誌判斷。
        try {
            page := api.Call("events?since=" Max(0,this.cursor) "&limit=64")
            seq := page["last_seq"]
            if !IsInteger(seq) || seq < 0 || !(page["events"] is Array)
                return []
            if this.cursor < 0 || seq < this.cursor {
                this.cursor := seq
                this.policy.Reset()
                return []
            }
            recent := [], now := RC_UnixMs()/1000
            for item in page["events"] {
                if item["seq"] <= this.cursor || item["seq"] > seq || !IsNumber(item["ts"])
                    continue
                if now-item["ts"] >= -2 && now-item["ts"] <= 15
                    recent.Push(item)
            }
            this.cursor := seq
            return recent
        }
        return []
    }

    ; 只在換包、換任務或快取到期時讀 Qt 清單。只公開數字，不公開包名或本機檔名。
    RefreshCatalog(api,core,now) {
        if now-this.catalogAt < 60000
            return
        this.catalogAt := now, this.catalog := 0
        try {
            items := api.Call("tasks"), packs := api.Call("packs")["packs"]
            job := core["run"]["task"], count := 0, ordinal := 0, packIdx := 0, current := ""
            for i,pack in packs {
                if pack["active"]
                    packIdx := i, current := pack["path"]
            }
            for item in items["tasks"] {
                if item["checked"]
                    count++
                if item["index"] = job["index"] && item["name"] == job["name"] && item["checked"]
                    ordinal := count
            }
            if current != "" && items["pack"] = current && ordinal && count
                this.catalog := {pack:packIdx, packs:packs.Length, pos:ordinal, total:count, path:current}
        }
    }

    static Summary(core,catalog) {
        engine := core["run"], nav := core["nav"], fight := core["combat"], replay := core["playback"]
        phase := engine["paused"] ? "已暫停" : !engine["running"] ? "未執行"
            : core["flags"]["teleporting"] ? "傳送中" : fight["combo_playing"] ? "戰鬥中"
            : replay["playing"] ? "回放中" : nav["active"] ? "尋路中" : "執行中"
        info := phase
        if IsObject(catalog)
            info .= " · 包 " catalog.pack "/" catalog.packs " · 已勾選任務 " catalog.pos "/" catalog.total
        else if IsInteger(engine["task"]["index"]) && engine["task"]["index"] >= 0
            info .= " · 任務 " (engine["task"]["index"]+1)
        roundData := engine["round"]
        if roundData["total"] > 0 && roundData["current"] > 0
            info .= " · 輪次 " Integer(roundData["current"]) "/" Integer(roundData["total"])
        if nav["total"] > 0 && core["flags"]["has_route"]
            info .= " · 剩餘路點 " Integer(nav["waypoints_left"]) "/" Integer(nav["total"])
        if replay["playing"] && replay["total"] > 0
            info .= " · 回放 " Round(100*Min(1,Max(0,replay["progress"]))) "%"
        if nav.Get("stuck_count",0)>0
            info .= " · 引擎卡點 " Integer(nav["stuck_count"])
        if engine.Get("retry_teleport",0)>0
            info .= " · 傳送重試 " Integer(engine["retry_teleport"])
        return info
    }

    ; 用 3 秒監測迴圈的單調時間，不用 HTTP 往返時間當成進度。
    ; 任務中斷、區服更換及程式重新啟動都不能繼承先前的自動動作。
    Poll(path,now) {
        global LRM_BLOCKED, LRM_PREVIEW, __REWARD_MONITOR_COMPLETION_PENDING
        api := LrmLocal(), hwnd := GMHost_GetManagedGameHwnd()
        if !hwnd || !LrmRescue.WindowMatches(api.Call("window"),hwnd)
            throw Error("視窗未就緒")
        identity := GMHost_GameIdentityKey(hwnd)
        session := this.SessionKey(api,hwnd,identity)
        core := api.Call("state/core")
        if !(core is Map) || !IsNumber(core["ts"]) || Abs(RC_UnixMs()/1000-core["ts"]) > 20
            throw Error("過期狀態")
        target := this.TaskKey(core)
        hints := LrmReadSignals(path)
        if this.session != session || this.target != target {
            if this.check {
                this.SetMessage("任務已更換，先前動作無法驗證")
                this.Finish(this.check.nonce,false)
            }
            ; 工具的未知介面逾時會自行跳任務。跨任務取消確認鏈，但同一未解畫面不能重置按鍵上限。
            repeated := this.session=session && hints.unknown
            previousSteps := this.uiSteps, previousSignature := this.lastSignature, wasHeld := this.hold
            this.ResetIncident()
            if repeated
                this.uiSteps := previousSteps, this.lastSignature := previousSignature, this.hold := wasHeld
            this.catalogAt := -90000, this.catalog := 0
            this.progressAt := 0, this.message := "", LRM_PREVIEW := 0
            if this.session != session
                this.cursor := -1, this.policy.Reset()
            this.Rotate()
        }
        changed := this.session != session || this.target != target
        this.hwnd := hwnd, this.identity := identity, this.session := session, this.target := target, this.api := api
        this.logPath := path, events := this.Events(api)
        paused := RC_IsPaused() || __REWARD_MONITOR_COMPLETION_PENDING
        if !changed && IsObject(this.core) && !paused && this.Advanced(this.core,core,events)
            this.progressAt := RC_UnixMs()
        this.core := core, this.hints := hints
        this.RefreshCatalog(api,core,now)
        this.summary := LrmRescue.Summary(core,this.catalog)
        ctx := {session:session,paused:paused,unknown:hints.unknown,flight:hints.flight,progress:hints.progress,events:events}
        prior := this.outcome
        this.outcome := this.policy.Observe(core,now,ctx)
        ; LRMCAI 的未知介面重試有時仍標為傳送中。只開放分析，是否允許教學翻頁必須再看圖片。
        if hints.unknown && this.policy.mode="teleport" && !paused && this.UiSafe(core,"next")
            && (this.outcome.state="normal" || this.outcome.state="suspect")
            this.outcome := {state:hints.span>=30 ? "stuck":"suspect",incident:"unknown_ui",reason:"傳送或任務反覆遇到未知介面",confidence:80}
        this.observed := now, this.sampleAt := RC_UnixMs()
        alert := this.outcome.state = "stuck" || this.outcome.state = "suspect"
        LRM_BLOCKED := alert ? this.outcome.reason : ""
        if this.outcome.state="stuck" && prior.state!="stuck"
            RC_BoostRescuePoll()
        if changed || prior.state != this.outcome.state
            if changed || alert || prior.state="stuck" || prior.state="suspect"
                this.statusDirty := true
        if !this.SceneCurrent()
            this.scene := 0, this.modelText := ""
        if paused || !this.CanControl(core) || this.outcome.state="unavailable" {
            this.check := 0
            return
        }
        this.Verify(now,events)
        ; 連續一分鐘沒有異常且有新的有效位移或戰鬥，才視為下一次獨立事故。
        ; 只因重算路徑、切換到傳送畫面或無取樣，都不得清掉重試額度。
        if alert || hints.unknown || hints.flight || this.check || core["flags"]["teleporting"]
            this.lastClean := 0
        else if !this.lastClean
            this.lastClean := now
        else if now-this.lastClean >= 60000 && this.progressAt && this.sampleAt-this.progressAt <= 15000
            && (this.hold || this.uiSteps || this.attempts || this.teleported) {
            this.ResetIncident()
            this.SetMessage("已持續恢復進展")
        }
    }

    ; 座標要脫離原小範圍，或同一路線真正消耗路點。重算路徑或反覆 nav_stuck 都不是成功證據。
    Advanced(old,current,events) {
        for ev in events {
            if ev["type"] = "nav_arrive" || (ev["type"] = "nav_end" && ev.Get("arrived",false))
                return true
        }
        a := old["nav"], b := current["nav"]
        if current["combat"]["combo_playing"] && !old["combat"]["combo_playing"]
            return true
        if current["playback"]["playing"] && current["playback"]["index"] > old["playback"]["index"]
            return true
        if !b["active"] || b["locate_fail"] || b["total"] != a["total"] || b["total"] <= 0
            return false
        return (b["waypoints_left"] > 0 && b["waypoints_left"] < a["waypoints_left"])
            || (this.policy.Point(a["position"]) && this.policy.Point(b["position"])
                && this.policy.Distance(a["position"],b["position"]) >= 6)
    }

    Verify(now,events) {
        job := this.check
        if !job
            return
        current := this.core, name := job.action
        ok := this.Advanced(job.before,current,events)
        if name = "teleport" {
            if current["flags"]["teleporting"]
                job.began := true
            for ev in events
                if ev["type"] = "teleport_start"
                    job.began := true
            ok := job.began && !current["flags"]["teleporting"] && (ok || current["nav"]["active"])
        } else if name="retry" {
            ok := current["run"]["elapsed"] < job.before["run"]["elapsed"]
            for ev in events
                if ev["type"]="task_start"
                    ok := true
        } else if name="navigate" {
            ok := ok && current["nav"]["active"]
        }
        if ok {
            this.progressAt := RC_UnixMs(), this.check := 0
            this.SetMessage(job.label "後已確認新進度")
            this.Finish(job.nonce,true)
            this.policy.Reset()
            return
        }
        if now-job.tick >= job.timeout {
            this.check := 0
            this.SetMessage(job.label "後尚無有效進展")
            this.Finish(job.nonce,false)
            if name="teleport" || name="retry" || name="navigate" || !job.auto {
                this.hold := true
                this.SetMessage(job.label "後未確認恢復，等待人工處理")
            }
        }
    }

    Tick(path) {
        global LRM_BLOCKED, LRM_PREVIEW, REMOTE_CONTROL_ACTIVE, RC_COMMAND_APPLY_IN_PROGRESS
        global REMOTE_STOP_IN_PROGRESS, __REWARD_MONITOR_COMPLETION_PENDING, __RESTART_IN_PROGRESS
        now := MonotonicTickMs()
        if this.busy || RC_COMMAND_APPLY_IN_PROGRESS || REMOTE_STOP_IN_PROGRESS || __RESTART_IN_PROGRESS
            || __REWARD_MONITOR_COMPLETION_PENDING || now < this.nextSample || now-this.lastSample < 2400
            return
        this.lastSample := now
        try {
            this.Poll(path,now)
            if !this.token
                this.Rotate()
            this.nextSample := 0
        } catch {
            this.policy.Reset(), this.outcome := this.policy.Result("unavailable","等待本機 API 或遊戲視窗")
            if this.pending || this.check {
                this.SetMessage("目標暫時無法驗證，已取消救援")
                this.Finish(this.pending ? this.pending.nonce : this.check.nonce,false)
            }
            this.pending := 0, this.check := 0, this.scene := 0, this.modelText := "", this.core := 0
            this.token := "", this.summary := "等待遊戲與 LRMCAI 連線", LRM_PREVIEW := 0, LRM_BLOCKED := ""
            this.nextSample := now + 8000, this.sampleAt := RC_UnixMs()
            return
        }
        if this.pending {
            request := this.pending, this.pending := 0
            if now > request.deadline || request.target != this.target || request.token != this.token || !this.Allowed(request.action)
                this.SetMessage("目標或允許的動作已改變，已取消")
            else
                this.Execute(request)
            if !this.check || this.check.nonce != request.nonce
                this.Finish(request.nonce,false)
            this.lastUserReport := now
        } else if !RC_IsPaused() && this.CanControl(this.core)
            this.Auto(now)
        ; 一般進度附在既有心跳，只有具體事故或操作結果才提早更新，避免每 3 秒寫雲端。
        if REMOTE_CONTROL_ACTIVE && this.statusDirty && !REMOTE_STOP_IN_PROGRESS && !__RESTART_IN_PROGRESS
            && (now-this.lastReport >= 30000 || (this.lastUserReport=now && now-this.lastReport >= 5000)) && !this.busy {
            this.lastReport := now, this.statusDirty := false
            try SyncRemoteControlRuntimeState()
        }
    }

    ; 若舊樣本已被暫停、停止、換人操作、換窗或切服取代，就放棄未執行動作。
    Current(request,readOnly := false) {
        global RC_LAST_NONCE, __REWARD_MONITOR_ACTIVE, __REWARD_MONITOR_COMPLETION_PENDING
        global REMOTE_STOP_IN_PROGRESS, __RESTART_IN_PROGRESS, REMOTE_SERVER_SWITCH_PENDING, GM_CONTROLLER
        if !__REWARD_MONITOR_ACTIVE || __REWARD_MONITOR_COMPLETION_PENDING || REMOTE_STOP_IN_PROGRESS
            || __RESTART_IN_PROGRESS || REMOTE_SERVER_SWITCH_PENDING || GM_CONTROLLER.state.phase != "READY"
            || this.token != request.token || RC_LAST_NONCE != request.nonce || this.target != request.target
            || MonotonicTickMs() > request.deadline || GMHost_GetManagedGameHwnd() != this.hwnd
            || GMHost_GameIdentityKey(this.hwnd) != this.identity
            return false
        return readOnly || (!RC_IsPaused() && GetInteractiveDesktopState().ok
            && !GetKeyState("LButton","P") && !GetKeyState("RButton","P")
            && !GetKeyState("Ctrl","P") && !GetKeyState("Alt","P") && !GetKeyState("Shift","P")
            && !GetKeyState("Esc","P") && !GetKeyState("p","P") && !GetKeyState("d","P"))
    }

    ; 重新核對程序、任務與狀態。網頁只傳動作名稱，永遠不能指定任務路徑或目標索引。
    Fresh(request,readOnly := false) {
        if !this.Current(request,readOnly)
            throw Error("cancelled")
        api := LrmLocal()
        if this.SessionKey(api,this.hwnd,this.identity) != this.session
            || !LrmRescue.WindowMatches(api.Call("window"),this.hwnd)
            throw Error("changed")
        core := api.Call("state/core")
        if this.TaskKey(core) != this.target || Abs(RC_UnixMs()/1000-core["ts"]) > 15
            || (!readOnly && !this.CanControl(core)) || !this.Current(request,readOnly)
            throw Error("changed")
        this.api := api
        return core
    }

    ; 每次外部動作都再取狀態，避免 ACK 與慢速辨識之間收到 STOP/PAUSE 仍照舊執行。
    ; 使用原有的命令讀取遮罩，雲端暫時無法核實時不進行遠端操作。
    CheckIntent(request) {
        global RUN_ID, REMOTE_CONTROL_ACTIVE
        if !this.Current(request)
            throw Error("cancelled")
        if REMOTE_CONTROL_ACTIVE && RCSH_TRANSPORT = "firestore" {
            response := RC_HttpRequest("GET",RC_ClientDocUrl() "&mask.fieldPaths=directCommandSession&mask.fieldPaths=nonce&mask.fieldPaths=directCommandNonce&mask.fieldPaths=desiredState","")
            if !response.ok
                throw Error("offline")
            actual := RC_JsonGetInteger(response.body,"nonce",0)
            same := RC_JsonGetString(response.body,"directCommandSession") == RUN_ID
            state := RC_JsonGetString(response.body,"desiredState")
            if actual > request.nonce || (!request.auto && (!same || actual != request.nonce || state != "RESCUE"
                || RC_JsonGetInteger(response.body,"directCommandNonce",0) != actual))
                || (same && (state = "PAUSE" || state = "STOP"))
                throw Error("superseded")
        }
    }

    Capture() {
        ; 保持同一張 1280×720 圖供前後比較，原始像素只存在記憶體。PrintWindow
        ; 無法取得有效影像才請已核實的 LRMCAI 擷取其綁定視窗，絕不截取桌面。
        frame := LrmVerifiedFrame(this.hwnd,this.api)
        if !LrmRescue.HasPixels(frame) || frame.width != 1280 || frame.height != 720
            || GMHost_GetManagedGameHwnd() != this.hwnd
            throw Error("no frame")
        return frame
    }

    static HasPixels(frame) {
        if !IsObject(frame) || frame.width < 500 || frame.height < 280
            return false
        low := 255, high := 0, lit := 0
        loop 12 {
            y := Floor((A_Index-.5)*frame.height/12)
            loop 20 {
                x := Floor((A_Index-.5)*frame.width/20)
                color := frame[x,y]
                if !(color >> 24)
                    continue
                v := ((color>>16 & 255)*3 + (color>>8 & 255)*6 + (color & 255))//10
                low := Min(low,v), high := Max(high,v)
                if v > 36
                    lit++
            }
        }
        return lit >= 15 && high-low >= 35
    }

    static HasHud(frame) {
        area := frame.Crop(780,580,500,140)
        return IsValidImagePutSearchHit(area.ImageSearch(A_ScriptDir "\icon_main.png",100),area)
    }

    Recognize(request) {
        this.Fresh(request,true)
        this.scene := 0, this.lastImage := MonotonicTickMs()
        frame := this.Capture(), safe := GamePreviewCrop(frame)
        ; TinyCLIP 不需要 GPU，也不輸出自由文字或可執行命令。只給它裁切 UID 的縮圖。
        jpeg := ImagePutBase64({Buffer:safe,scale:[640,306]},"jpg",85)
        reply := NativeRuntime_Invoke("vision",jpeg,12000)
        model := LrmScene.Model(reply.ok ? reply.message : "")
        if !this.Current(request,true)
            throw Error("cancelled")
        png := ImagePutEncodedBuffer({Buffer:safe},"png")
        blocks := RapidOcr().ocr_from_binary(png,png.Size,0,true)
        if !this.Current(request,true)
            throw Error("cancelled")
        lights := LrmDots(frame)
        prior := MonotonicTickMs()-this.lastAction < 90000 ? this.previousAction : ""
        result := LrmScene.Analyze(blocks,frame.width,frame.height,lights,LrmRescue.HasHud(frame),model,prior)
        result.description := LrmScene.Hint(result)
        this.sceneAt := MonotonicTickMs(), this.scene := result
        this.modelText := "TinyCLIP · " model.label
        if result.description != model.label
            this.modelText .= " ｜ " result.description
        return {frame:frame, result:result, lights:lights}
    }

    ; 有限處置只在同一事故內推進。任務、程序或服別切換時不承接，也不能因短暫漏讀
    ; 或 nav_stuck 重複事件清空額度。傳送後仍卡住會轉成人工處理。
    Auto(now) {
        global RC_LAST_NONCE, LRM_LAST_INPUT
        if this.hold || this.check || this.pending || this.busy || now < this.manualUntil
            || now < this.autoAt || now-LRM_LAST_INPUT < 10000 || now-this.lastImage < 15000
            return
        state := this.outcome.state, incident := this.outcome.incident
        if state != "stuck" && state != "suspect"
            return
        if this.SceneCurrent() && state = "suspect"
            return
        action := "analyze"
        if state = "stuck" && (incident="navigation" || incident="flight" || incident="unknown_ui")
            action := "unstick"
        if this.teleported && state="stuck" {
            this.hold := true
            this.SetMessage("已使用一次重傳送，請人工檢查")
            return
        }
        this.Execute({action:action,nonce:RC_LAST_NONCE,target:this.target,token:this.token,
            deadline:now+90000,signature:"",auto:true})
    }

    Execute(request) {
        global LRM_PREVIEW, LRM_LAST_INPUT
        this.busy := true, this.autoAt := MonotonicTickMs()+15000
        try {
            action := request.action
            if !request.auto
                this.manualUntil := MonotonicTickMs()+45000
            LRM_PREVIEW := 0
            if action="snapshot" {
                this.Fresh(request,true)
                sent := LrmImmediateSnapshot()
                this.SetMessage(sent ? "已上傳新的遊戲畫面" : "無安全快照或已達重拍上限，請等下一張")
                this.Finish(request.nonce,sent)
                return
            }
            if action="activate" || action="release" {
                this.CheckIntent(request)
                this.Fresh(request)
                if action="activate" {
                    this.api.Call("window/activate","{}")
                    this.SetMessage(WinActive("ahk_id " this.hwnd) ? "遊戲已切至前景" : "已要求切回遊戲，前景尚未確認")
                } else {
                    this.api.Call("input/release_all","{}")
                    this.SetMessage("LRMCAI 已接收釋放按鍵要求")
                }
                LRM_LAST_INPUT := MonotonicTickMs()
                this.Finish(request.nonce,action="release" || WinActive("ahk_id " this.hwnd))
                return
            }
            observation := this.Recognize(request), result := observation.result
            if action="analyze" {
                this.SetMessage(result.description)
                if !request.auto
                    this.Finish(request.nonce,true)
                return
            }
            if !result.safe || result.kind="protected"
                return this.HoldForReview("保留現況，請確認畫面")
            if request.auto && action="unstick" && result.action != ""
                action := result.action
            if RegExMatch(action,"^(next|confirm|back|abandon)$")
                return this.HandleUi(request,observation,action)
            if action="unstick" {
                if !RegExMatch(this.outcome.incident,"^(navigation|flight)$") || !result.hud
                    || !result.model.trusted || result.kind != "terrain"
                    return this.HoldForReview("地形或介面無法確定，未自動移動")
                if this.attempts < 2
                    return this.Move(request)
                if this.teleported
                    return this.HoldForReview("已達自動處置上限")
                action := "teleport"
            }
            return this.Route(request,observation,action)
        } catch as problem {
            this.SetMessage("救援取消或結果不明，請核對遊戲與任務，未重送")
            this.hold := true
            ; 不把 API 原文或路徑公開。保留本機行號與固定動作，方便判讀超時及狀態變更。
            WriteLog("LRMCAI 救援未確認，動作=" request.action " 行=" problem.Line,"INFO")
        } finally {
            if !request.auto && this.check && this.check.tick >= this.lastRequest
                this.check.nonce := request.nonce
            this.busy := false
            this.Rotate()
            this.statusDirty := true
        }
    }

    HoldForReview(message) {
        this.hold := true
        this.SetMessage(message "，等待人工處理")
    }

    ; API 的成功回覆不等於遊戲已恢復。保留送出前的基準，等實際路點、
    ; 戰鬥或傳送證據發生改變再更新。一次性失敗或逾時不重送同一要求。
    Track(action,label,automatic,timeout) {
        global LRM_LAST_INPUT
        this.lastAction := MonotonicTickMs(), LRM_LAST_INPUT := this.lastAction
        this.previousAction := action
        this.check := {nonce:0,action:action,label:label,tick:this.lastAction,auto:automatic,before:this.core,timeout:timeout,began:false}
        this.SetMessage("已送出" label "，等待實際進度")
        WriteLog("LRMCAI 救援 " (automatic ? "自動" : "網頁") "：" label "，等待驗證","INFO")
    }

    HandleUi(request,obs,action) {
        r := obs.result
        if action != r.action || !r.point || (request.signature != "" && request.signature != r.signature)
            || (request.auto && (this.uiSteps >= 6 || this.lastSignature = r.signature))
            return this.HoldForReview("按鈕有變動、未翻頁或達到頁數上限")
        if request.auto && !LrmReadSignals(this.logPath).unknown
            return this.HoldForReview("不再符合未知介面條件")
        this.CheckIntent(request)
        core := this.Fresh(request)
        if !this.UiSafe(core,action)
            return this.HoldForReview("戰鬥、回放或傳送中")
        fresh := this.Capture()
        ; 允許動畫背景，但必須重新看到同一段文字的筆畫；確認鍵另核對全圖。
        if !this.Current(request) || !GM_OcrButtonUnchanged(obs.frame,fresh,r.point)
            || (action="next" && obs.lights != LrmDots(fresh))
            || (action="confirm" && !LrmSameView(obs.frame,fresh,r.point.x,r.point.y))
            return this.HoldForReview("複核畫面已改變")
        if !this.Current(request) || !WinActive("ahk_id " this.hwnd)
            return this.HoldForReview("遊戲未在前景或收到操作")
        this.lastSignature := r.signature, this.uiSteps++
        if action="confirm"
            this.api.Call("input/click",'{"x":' r.point.x ',"y":' r.point.y ',"button":"left","double":false}')
        else
            this.api.Call("input/key",'{"key":"' r.key '","action":"tap","hold":' r.hold '}')
        this.Track(action,r.description,request.auto,15000)
        this.scene := 0
    }

    ; 辨識期間若位置或目標已有實質進展，原卡住判斷作廢。
    Stationary(core) {
        nav := core["nav"], before := this.core["nav"]
        return this.CanMove(core) && nav["active"] && !nav["arrived"] && !nav["locate_fail"]
            && nav["waypoints_left"] = before["waypoints_left"] && nav["total"] = before["total"]
            && this.policy.Point(nav["position"]) && this.policy.Point(nav["target"])
            && this.policy.Distance(nav["position"],before["position"]) < 5
            && this.policy.Distance(nav["target"],before["target"]) < 5
    }

    Move(request) {
        this.CheckIntent(request)
        core := this.Fresh(request)
        if !this.Stationary(core) || !LrmRescue.HasHud(this.Capture()) || !this.Current(request) || !WinActive("ahk_id " this.hwnd)
            return this.HoldForReview("角色或場景已有變化")
        this.attempts++
        ; 兩輪皆是短按，絕不維持按下狀態。第一輪釋放並跳離，第二輪後退再側移。
        ; 每個步驟前重新檢查，禁止借由網頁帶入任意組合鍵。
        keys := this.attempts=1 ? [["space",0.6],["w",0.65]] : [["s",0.5],["a",0.65],["space",0.45]]
        if core["flags"]["on_wall"]
            keys.InsertAt(1,["x",0.1])
        this.api.Call("input/release_all","{}")
        for step in keys {
            if !this.Current(request)
                throw Error("cancelled")
            if !this.Stationary(this.Fresh(request))
                break
            if !LrmRescue.HasHud(this.Capture()) || !this.Current(request) || !WinActive("ahk_id " this.hwnd)
                break
            this.api.Call("input/key",'{"key":"' step[1] '","action":"tap","hold":' step[2] '}')
        }
        ; 網頁的「自動脫困」同樣沿用事故額度，後續仍須重新取得卡住證據。
        this.Track("unstick","地形脫困 " this.attempts "/2",true,25000)
    }

    Route(request,obs,action) {
        ; 必須是仍可操作的遊戲畫面，不能在未知彈窗、購買、角色選擇或載入中重傳。
        if !obs.result.hud || !RegExMatch(obs.result.kind,"^(world|terrain)$")
            || !RegExMatch(action,"^(retry|teleport|navigate)$")
            return this.HoldForReview("不是可確認的遊戲場景")
        this.CheckIntent(request)
        core := this.Fresh(request)
        if !this.CanMove(core) || !this.HasTask(core) || (action!="retry" && !this.CanRoute(core))
            || (request.auto && (this.teleported || this.attempts != 2 || !this.Stationary(core)))
            return this.HoldForReview("任務條件已改變")
        ; 任務的 index 為零起算，清單編輯後可能重排。比較實際包路徑、名稱、類型及勾選。
        items := this.api.Call("tasks"), current := core["run"]["task"], idx := current["index"]
        if !this.catalog || this.catalog.path != items["pack"] || idx >= items["tasks"].Length
            throw Error("different pack")
        item := items["tasks"][idx+1]
        if item["index"] != idx || !(item["name"] == current["name"]) || item["type"] != current["type"] || !item["checked"]
            throw Error("different task")
        latest := this.Fresh(request)
        if !this.CanMove(latest) || (request.auto && !this.Stationary(latest))
            || !LrmRescue.HasHud(this.Capture()) || !this.Current(request) || !WinActive("ahk_id " this.hwnd)
            throw Error("changed")
        body := '{"index":' idx '}'
        switch action {
            case "retry":
                this.api.Call("run/start_task",body)
                this.Track(action,"重試目前任務",false,45000)
            case "teleport":
                this.teleported := true
                this.api.Call("teleport",body)
                this.Track(action,"重新傳送",request.auto,120000)
            case "navigate":
                ; 不停止整個引擎。只在本次導航確實結束後才允許啟動同任務的新導航。
                if latest["nav"]["active"] {
                    this.api.Call("nav/stop","{}")
                    latest := this.Fresh(request)
                    if latest["nav"]["active"] || !this.CanMove(latest)
                        return this.HoldForReview("舊導航仍未停止，未建立第二份導航")
                }
                if !this.Current(request) || !WinActive("ahk_id " this.hwnd)
                    throw Error("changed")
                this.api.Call("nav/start",'{"index":' idx ',"with_fight":false,"load":true}')
                this.Track(action,"重新載入導航",false,45000)
        }
    }
}
