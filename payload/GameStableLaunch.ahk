#Requires AutoHotkey v2.0
#Include GameUpdateAdapters.ahk

; 平日只啟動已驗證的 Steam 或庫洛啟動器。原始捷徑僅供辨識，不轉送其命令列。
GM_StableLaunch(install,hooks,timeoutMs := 30000) {
    if !GM_Value(install,"identityVerified",false) || GM_Value(install,"gameRoot","") = ""
        return {ok:false,errorCode:"INSTALL_IDENTITY_UNVERIFIED",detail:"無法確認原設定對應的安裝目錄；不猜測遊戲入口"}
    path := GM_Value(install,"launcherPath","")
    if path = "" || !hooks.Exists.Call(path)
        return {ok:false,errorCode:"GAME_ENTRY_MISSING",detail:"找不到已確認的遊戲啟動器，請檢查鳴潮入口"}
    try command := GMU_BuildLaunchCommand(install)
    catch
        return {ok:false,errorCode:"INVALID_LAUNCHER_IDENTITY",detail:"啟動器身分或遊戲編號不符，停止啟動"}
    launched := false, played := false, lastButton := 0, nextProbe := 0
    hasUi := GMU_HasKuroUi(install), sent := Map(), updating := false
    progressStage := "", highest := -1, reported := -1
    ; 初次等待最多補回兩次各 90 秒的推論，避免慢速機器只來得及取一張圖。
    ; 更新停滯、遊戲視窗等待及 STOP/PAUSE 的處理維持原本上限。
    ocrBudget := 180000
    deadline := hooks.Now.Call()+timeoutMs, graceUsed := false
    loop {
        intent := GM_StableIntent(hooks)
        if intent = "STOP"
            return {ok:false,errorCode:"STOPPED",detail:"收到停止；不再次啟動"}
        if intent = "PAUSE" {
            lastButton := 0
            pausedAt := hooks.Now.Call()
            hooks.Wait.Call(250)
            deadline += Max(0,hooks.Now.Call()-pausedAt)
            continue
        }
        if !launched && hooks.HasOwnProp("BeforeLaunch") {
            gate := hooks.BeforeLaunch.Call()
            if !gate.ok
                return gate
            if GM_StableIntent(hooks) != "RUN"
                continue
        }
        ready := hooks.Ready.Call()
        if GM_StableIntent(hooks) != "RUN"
            continue
        if ready
            return {ok:true,errorCode:"",detail:"同一安裝遊戲視窗已存在；登入與主畫面另行驗證"}
        if !launched {
            try {
                if !hooks.Launch.Call(path,command) {
                    if GM_StableIntent(hooks) != "RUN"
                        continue
                    return {ok:false,errorCode:"GAME_ENTRY_REJECTED",detail:"啟動器驗證未通過，不改用遊戲本體"}
                }
            } catch as err
                return {ok:false,errorCode:"GAME_ENTRY_FAILED",detail:"啟動器啟動失敗：" err.Message}
            launched := true, deadline := hooks.Now.Call()+timeoutMs
        } else if hasUi && !played && hooks.Now.Call() >= nextProbe {
            ; Steam 已派送的庫洛啟動器和官版共用同一套 OCR。任何取樣期間的
            ; 暫停、停止或遊戲視窗出現都會丟棄按鈕證據，不重複派送 Steam。
            observed := hooks.ReadKuro.Call()
            tick := hooks.Now.Call(), nextProbe := tick+1000
            if GM_StableIntent(hooks) != "RUN" || hooks.Ready.Call() {
                lastButton := 0
                continue
            }
            kind := GM_Value(observed,"identityVerified",false) ? GM_Value(observed,"kind","") : ""
            if !updating && kind != "" && ocrBudget > 0 {
                spent := Min(ocrBudget,90000,Max(0,GM_Value(observed,"ocrMs",0)))
                deadline += spent, ocrBudget -= spent
            }
            if kind = "login_required" || kind = "error"
                return {ok:false,errorCode:"KURO_MANUAL_ACTION",detail:kind = "login_required"
                    ? "官方啟動器要求登入，請先登入" : "官方啟動器回報更新錯誤，請檢查下載及磁碟空間"}
            if kind = "downloading" || kind = "installing" || kind = "verifying" {
                ; 長時間下載每五秒檢查一次。只有階段改變或百分比創新高才延期，
                ; 倒數秒數、重複畫面與偶爾漏字不算進展。等待期間仍每 250 毫秒檢查停止。
                lastButton := 0, nextProbe := tick+5000
                percent := GM_Value(observed,"progressPercent","")
                if kind != progressStage || (IsNumber(percent) && percent > highest) {
                    if kind != progressStage
                        highest := -1, reported := -1
                    progressStage := kind, updating := true, deadline := tick+1800000
                    if IsNumber(percent)
                        highest := percent
                    if hooks.HasOwnProp("ReportProgress") && (reported < 0 || Floor(highest/10) > reported) {
                        hooks.ReportProgress.Call(kind,percent)
                        reported := Max(0,Floor(highest/10))
                    }
                }
            } else if GM_StableActionLabel(kind) != "" && !sent.Has(kind) && IsObject(GM_Value(observed,"button",0)) {
                lastButton := GMU_ConfirmMaintenance(lastButton,GM_StableButtonSample(observed),tick,String(tick))
                if lastButton.confirmed {
                    gate := hooks.BeforeLaunch.Call()
                    if !gate.ok
                        return gate
                    lastButton := 0
                    ; 跨日重新查公告可能耗時，不能沿用查詢前的畫面。
                    if GM_StableIntent(hooks) != "RUN" || hooks.Ready.Call() || hooks.Now.Call()-tick > 3000
                        continue
                    if !hooks.Play.Call(observed) {
                        if GM_StableIntent(hooks) != "RUN" || hooks.Ready.Call()
                            continue
                        return {ok:false,errorCode:"KURO_INPUT_UNVERIFIED",detail:"無法確認啟動器前景或按鈕，停止點擊"}
                    }
                    ; 按過後必須等下一個可證實的狀態。同一種按鈕停在原地不可連按。
                    sent[kind] := true, played := kind = "play", updating := !played
                    progressStage := "", graceUsed := false
                    deadline := hooks.Now.Call() + (played ? timeoutMs : 180000)
                }
            } else
                lastButton := 0
        }
        if hooks.Now.Call() >= deadline {
            if updating
                return {ok:false,errorCode:"UPDATE_STALLED",detail:progressStage != ""
                    ? "啟動器更新三十分鐘未見進展，保留下載現況" : "點擊後三分鐘內未確認啟動器更新進展，不重複點擊"}
            if !graceUsed && hooks.HasOwnProp("StartupAlive") && hooks.StartupAlive.Call() {
                graceUsed := true, deadline := hooks.Now.Call()+120000
                if hooks.HasOwnProp("ReportWaiting")
                    hooks.ReportWaiting.Call()
            } else {
                ; 未確認按鈕與已點擊後遊戲未就緒要分開回報，不能把兩者都當成需要更新。
                detail := "Steam 啟動後仍未出現可驗證的遊戲視窗"
                if hasUi {
                    if played
                        detail := "已點擊進入遊戲，等待可驗證的遊戲視窗逾時"
                    else if IsSet(observed) && GM_Value(observed,"identityVerified",false)
                        detail := "已找到庫洛啟動器 " observed.launcherVersion "，未能連續確認唯一的更新或進入遊戲按鈕，未點擊"
                    else
                        detail := "未取得可辨識的庫洛啟動器畫面，未點擊"
                }
                return {ok:false,errorCode:"GAME_ENTRY_NO_WINDOW",detail:detail}
            }
        }
        hooks.Wait.Call(250)
    }
}

; 兩條啟動路徑共用可點擊動作清單。一般「確定」和資源包選擇均不在清單。
GM_StableActionLabel(kind) {
    static labels := Map("play","進入遊戲","update","更新遊戲","download","下載遊戲",
        "resume","繼續下載","launcher_update","更新啟動器","launcher_restart","重啟啟動器")
    return labels.Get(kind,"")
}

; 使用啟動器程序身分、版本和按鈕中心交叉確認，容許少量 OCR 座標抖動。
GM_StableButtonSample(observed) {
    return {confirmed:true,identityKey:observed.identityKey,ocrMs:GM_Value(observed,"ocrMs",0),
        evidence:observed.kind "|" observed.launcherVersion "|" Round(observed.button.x/5) "|" Round(observed.button.y/5)}
}

GM_StableIntent(hooks) {
    return hooks.HasOwnProp("Intent") ? hooks.Intent.Call() : (hooks.CanAct.Call() ? "RUN" : "STOP")
}
