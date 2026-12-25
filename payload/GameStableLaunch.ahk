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
    launched := false, played := false, lastPlay := 0, nextProbe := 0
    deadline := hooks.Now.Call()+timeoutMs, graceUsed := false
    loop {
        intent := GM_StableIntent(hooks)
        if intent = "STOP"
            return {ok:false,errorCode:"STOPPED",detail:"收到停止；不再次啟動"}
        if intent = "PAUSE" {
            lastPlay := 0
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
        } else if install.provider = "kuro" && !played && hooks.Now.Call() >= nextProbe {
            ; Steam 自行派送遊戲。庫洛若停在啟動器，只允許連續兩次同視窗、同位置的「進入遊戲」。
            ; 沒有遊戲視窗就不能當成登入成功，也不自動執行下載、更新或確認。
            observed := hooks.ReadKuro.Call()
            tick := hooks.Now.Call(), nextProbe := tick+1000
            if GM_StableIntent(hooks) != "RUN" || hooks.Ready.Call() {
                lastPlay := 0
                continue
            }
            kind := GM_Value(observed,"kind","")
            if kind = "play" && IsObject(observed.button) && GM_Value(observed,"identityVerified",false) {
                lastPlay := GMU_ConfirmMaintenance(lastPlay,GM_StableButtonSample(observed),tick,String(tick))
                if lastPlay.confirmed {
                    gate := hooks.BeforeLaunch.Call()
                    if !gate.ok
                        return gate
                    if !hooks.Play.Call(observed) {
                        lastPlay := 0
                        if GM_StableIntent(hooks) != "RUN" || hooks.Ready.Call()
                            continue
                        return {ok:false,errorCode:"KURO_INPUT_UNVERIFIED",detail:"無法確認啟動器前景或按鈕，停止點擊"}
                    }
                    played := true, deadline := hooks.Now.Call()+timeoutMs
                }
            } else {
                lastPlay := 0
                if InStr(",login_required,error,update,download,resume,launcher_update,launcher_restart,","," kind ",",true)
                    return {ok:false,errorCode:"KURO_MANUAL_ACTION",detail:"官方啟動器需要登入或更新，請先手動處理"}
            }
        }
        if hooks.Now.Call() >= deadline {
            if !graceUsed && hooks.HasOwnProp("StartupAlive") && hooks.StartupAlive.Call() {
                graceUsed := true, deadline := hooks.Now.Call()+120000
                if hooks.HasOwnProp("ReportWaiting")
                    hooks.ReportWaiting.Call()
            } else {
                ; 未確認按鈕與已點擊後遊戲未就緒要分開回報，不能把兩者都當成需要更新。
                detail := "Steam 啟動後仍未出現可驗證的遊戲視窗"
                if install.provider = "kuro" {
                    if played
                        detail := "已點擊進入遊戲，等待可驗證的遊戲視窗逾時"
                    else if IsSet(observed) && GM_Value(observed,"identityVerified",false)
                        detail := "已找到庫洛啟動器 " observed.launcherVersion "，未能連續確認唯一的進入遊戲按鈕，未點擊"
                    else
                        detail := "未取得可辨識的庫洛啟動器畫面，未點擊"
                }
                return {ok:false,errorCode:"GAME_ENTRY_NO_WINDOW",detail:detail}
            }
        }
        hooks.Wait.Call(250)
    }
}

; 使用啟動器程序身分、版本和按鈕中心交叉確認，容許少量 OCR 座標抖動。
GM_StableButtonSample(observed) {
    return {confirmed:true,identityKey:observed.identityKey,
        evidence:observed.kind "|" observed.launcherVersion "|" Round(observed.button.x/5) "|" Round(observed.button.y/5)}
}

GM_StableIntent(hooks) {
    return hooks.HasOwnProp("Intent") ? hooks.Intent.Call() : (hooks.CanAct.Call() ? "RUN" : "STOP")
}
