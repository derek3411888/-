#Requires AutoHotkey v2.0

; 每個監測迴圈持有自己的實例。僅保存同一程序、區服與連續取樣的基準，
; 不讀取檔案、不操作遊戲。confidence 表示證據強度，並非處置授權或機率。
class LrmStallPolicy {
    __New() {
        this.Reset()
    }

    Reset() {
        this.session := "", this.tick := -1, this.mode := "", this.task := ""
        this.idleSince := -1, this.idleTask := ""
        this.lastProgress := 0, this.since := 0, this.anchor := 0
        this.reports := 0, this.samples := 0, this.index := -1, this.stamp := 0
    }

    Result(state, reason, incident := "", confidence := 0) {
        return {state:state, reason:reason, lastProgress:this.lastProgress,
            since:this.since, incident:incident, confidence:confidence}
    }

    Clear(state, reason) {
        this.Reset()
        return this.Result(state, reason)
    }

    ; 缺欄、格式不合、程序更換或長時間未取樣均不可沿用前次證據。
    ; 呼叫端以 paused 一併表示人工接管、停止命令或已知收尾。
    Observe(core, nowMs, ctx) {
        if ctx.paused
            return this.Clear("inactive", "已暫停或人工接管")
        if !(core is Map) || ctx.session = ""
            return this.Clear("unavailable", "無法確認監測狀態")
        if this.session != ctx.session || nowMs < this.tick || nowMs-this.tick > 45000
            this.Reset()
        try {
            return this.Sample(core, nowMs, ctx)
        } catch Error {
            return this.Clear("unavailable", "監測欄位不完整")
        }
    }

    ; 同一段觀測只計不同時間的樣本。外部進度須由呼叫端確認，
    ; 不把重複的起飛訊息、累計卡住次數或重算路徑當成進度。
    Start(mode, nowMs) {
        this.mode := mode, this.lastProgress := nowMs, this.since := nowMs
        this.anchor := 0, this.reports := 0, this.samples := 1, this.index := -1
    }

    Assess(reason, warnSeconds, stuckSeconds := 0) {
        age := this.tick - this.since
        if this.samples >= 4 && stuckSeconds && age >= stuckSeconds*1000
            return this.Result("stuck", reason, this.mode, this.reports >= 2 ? 95 : 90)
        if this.samples >= 3 && age >= warnSeconds*1000
            return this.Result("suspect", reason, this.mode, 60)
        return this.Result("normal", "持續觀測中")
    }

    Sample(core, nowMs, ctx) {
        engine := core["run"], play := core["playback"], flags := core["flags"]
        ; API 每次產生快照時更新 ts。連續讀到相同舊資料時不能推算停滯時間。
        ; 本機逾時一律用單調時鐘，不能拿 API 的牆鐘計算等待時間。
        if core.Has("ts") && (!IsNumber(core["ts"]) || core["ts"] <= this.stamp)
            return this.Clear("unavailable", "監測快照未更新")
        if !this.FlagsValid(engine, "running", "paused") || !this.FlagsValid(play, "paused", "playing")
            || !this.FlagsValid(flags, "recording", "teleporting")
            return this.Clear("unavailable", "執行狀態不明")
        if engine["paused"] || play["paused"] || flags["recording"]
            return this.Clear("inactive", "暫停或錄製中")
        progress := ctx.progress, reported := false
        for ev in ctx.events {
            kind := ev.Get("type", "")
            ; 兩次取樣間也可能已暫停又恢復，不能把這段算入等待。
            if kind = "run_pause" || kind = "run_resume"
                this.Reset()
            if kind = "nav_end" && ev.Get("arrived", false)
                progress := true
            if kind = "nav_stuck"
                reported := true
        }
        if this.tick != nowMs
            this.samples++
        this.session := ctx.session, this.tick := nowMs, this.stamp := core.Get("ts",0)

        ; 只有先前明確仍有路點，才追蹤突然停跑。無法區分手動停止
        ; 與正常結束，因此即使逾時也僅通知，禁止據此重啟。
        if !engine["running"] {
            if progress || !(this.mode = "stopped" || (this.anchor && (this.mode="navigation" || this.mode="flight")))
                return this.Clear("inactive", "未執行任務")
            if this.mode != "stopped"
                this.Start("stopped", nowMs)
            return this.Assess("導航未完成後持續停跑", 90)
        }
        task := engine["task"], fight := core["combat"], nav := core["nav"]
        if !this.FlagsValid(fight, "combo_playing") || !IsInteger(fight["enemies"]) || fight["enemies"] < 0
            || !IsInteger(task["index"]) || task["index"] < 0
            return this.Clear("unknown", "無法確認任務或戰鬥狀態")
        key := engine["pack"] "|" task["index"] "|" task["name"] "|" engine["round"]["current"] "|" engine["phase"]
        ; 優先隔離不宜操作的階段。未知介面有獨立的重複日誌證據，
        ; 切換任務索引本身不足以證明介面已解除。
        mode := flags["teleporting"] ? "teleport" : play["playing"] ? "playback"
            : (fight["combo_playing"] || fight["enemies"] > 0) ? "combat"
            : ctx.unknown ? "unknown_ui" : ctx.flight ? "flight" : "navigation"
        if this.mode != mode || progress || (this.task != key && mode != "unknown_ui")
            this.Start(mode, nowMs)
        this.task := key
        if mode != "navigation"
            this.idleSince := -1
        switch mode {
            case "teleport":
                return this.Assess("傳送持續未結束", 180)
            case "combat":
                return this.Assess("戰鬥長時間未結束", 600)
            case "playback":
                if !IsInteger(play["index"]) || play["index"] < 0
                    return this.Clear("unknown", "回放進度不明")
                if this.index != play["index"] {
                    this.Start(mode, nowMs)
                    this.index := play["index"]
                }
                return this.Assess("回放進度長時間未變", 180)
            case "unknown_ui":
                return this.Assess("反覆出現未知介面", 15, 30)
        }

        if !this.FlagsValid(nav, "active", "arrived")
            return this.Clear("unavailable", "導航狀態不完整")
        if nav["arrived"]
            return this.Clear("unknown", "已到達目標，等待下一步")
        if !nav["active"] {
            ; 沒在尋路也可能是在正常等待下一動作。只對長時間沒有新任務、
            ; 傳送、戰鬥或回放的情況發出通知，不依此做移動或重啟。
            if this.idleSince < 0 || progress || this.idleTask != key
                this.idleSince := nowMs, this.idleTask := key
            this.anchor := 0
            if nowMs-this.idleSince >= 180000
                return this.Result("suspect","任務執行中，三分鐘未見導航或其他進度","idle",55)
            return this.Result("unknown","目前無待判定導航")
        }
        this.idleSince := -1
        pos := nav["position"], target := nav["target"], finish := nav["end"]
        left := nav["waypoints_left"], total := nav["total"], dist := nav["distance_to_end"]
        if !IsInteger(nav["locate_fail"]) || nav["locate_fail"] || !this.Point(pos) || !this.Point(target) || !this.Point(finish)
            || !IsInteger(left) || !IsInteger(total) || left <= 0 || total < left || !IsNumber(dist) || dist <= 0
            return this.Clear("unknown", "定位或路徑資料不足")

        ; 比對固定基準而非前一幀，讓緩慢移動能累積。路點和終點距離
        ; 僅承認新低，避免來回跨點、目標跳動或小範圍抖動重複延長期限。
        a := this.anchor, toTarget := this.Distance(pos, target)
        if !a || a.total != total || this.Distance(a.finish, finish) > 2
            || this.Distance(a.pos, pos) >= 16 {
            this.Start(mode, nowMs)
            this.anchor := {pos:pos.Clone(), finish:finish.Clone(), target:target.Clone(),
                total:total, left:left, dist:dist, toTarget:toTarget}
        } else if left < a.left || a.dist-dist >= 6
            || (this.Distance(a.target, target) < 1 && a.toTarget-toTarget >= 6) {
            a.left := Min(a.left, left), a.dist := Min(a.dist, dist)
            a.toTarget := Min(a.toTarget, this.Distance(pos, a.target))
            this.since := this.lastProgress := nowMs
            this.samples := 1, this.reports := 0
        }
        if reported
            this.reports++
        if mode = "flight"
            return this.Assess("起飛狀態持續且導航無進展", 45, 90)
        return this.Assess("位置、距離與路點長時間無進展", 90, 180)
    }

    ; LrmJson 將布林轉為整數、null 轉為空字串，不能以空字串推斷未暫停。
    FlagsValid(data, names*) {
        for name in names {
            value := data[name]
            if !IsInteger(value) || (value != 0 && value != 1)
                return false
        }
        return true
    }

    Point(pair) {
        return pair is Array && pair.Length = 2 && IsNumber(pair[1]) && IsNumber(pair[2])
            && (pair[1] != 0 || pair[2] != 0)
    }

    Distance(a, b) {
        return Sqrt((a[1]-b[1])**2 + (a[2]-b[2])**2)
    }
}
