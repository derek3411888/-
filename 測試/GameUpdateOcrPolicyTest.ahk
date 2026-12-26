#Requires AutoHotkey v2.0
#Include GameMaintenanceFixtures.ahk
#Include ..\payload\GameUpdateOcrPolicy.ahk
GMTest_Run(TestMaintenanceOcr)
TestMaintenanceOcr() {
    TestKuroSelfUpdateDialog()
    TestObservedKuroPlayAlias()
    TestSteamUpdateButton()
    identity := {key:"game-p1-h1",provider:"kuro",clientWidth:1280,clientHeight:720,verified:true}
    for text in ["無法連接伺服器，請檢查網路","網路異常","连接超时","正在更新游戏","維護公告","Server connection timed out",""] {
        result := GMU_ClassifyMaintenance([OcrFixture(text)],identity)
        GMTest_Assert(!result.confirmed,"not maintenance: " text)
    }
    for text in ["伺服器維護中，暫時無法登入","服务器正在维护，请稍后重试","The server is under maintenance.","Server maintenance is in progress"] {
        candidate := GMU_ClassifyMaintenance([OcrFixture(text)],identity)
        GMTest_Assert(candidate.confirmed,"explicit maintenance candidate: " text)
    }
    candidate := GMU_ClassifyMaintenance([OcrFixture("伺服器維護中")],identity)
    first := GMU_ConfirmMaintenance(0,candidate,1000,"frame-1")
    GMTest_Assert(!first.confirmed && first.count = 1,"one frame never confirmed")
    repeat := GMU_ConfirmMaintenance(first,candidate,1500,"frame-1")
    GMTest_Assert(!repeat.confirmed,"same screenshot cannot count twice")
    stable := GMU_ConfirmMaintenance(first,candidate,1500,"frame-2")
    GMTest_Assert(stable.confirmed,"two distinct consistent captures")
    identity.key := "game-p2-h1", candidate := GMU_ClassifyMaintenance([OcrFixture("伺服器維護中")],identity)
    GMTest_Assert(!GMU_ConfirmMaintenance(first,candidate,1500,"frame-3").confirmed,"same HWND reused by other PID resets evidence")
    identity.key := "game-p1-h2", candidate := GMU_ClassifyMaintenance([OcrFixture("伺服器維護中")],identity)
    GMTest_Assert(!GMU_ConfirmMaintenance(first,candidate,1500,"frame-4").confirmed,"recreated dialog resets identity")
    identity.key := "game-p1-h1", candidate := GMU_ClassifyMaintenance([OcrFixture("伺服器維護中")],identity)
    GMTest_Assert(!GMU_ConfirmMaintenance(first,candidate,20000,"frame-5").confirmed,"stale observations cannot combine")
    identity.verified := false
    GMTest_Assert(!GMU_ClassifyMaintenance([OcrFixture("伺服器維護中")],identity).confirmed,"wrong PID or failed capture cannot certify maintenance")
    identity.verified := true
    GMTest_Assert(!GMU_ClassifyMaintenance([{text:"伺服器維護中",left:5,top:5,right:300,bottom:30}],identity).confirmed,"announcement outside game prompt ROI ignored")
    GMTest_Assert(!GMU_ClassifyMaintenance([],identity).confirmed,"empty capture not maintenance")
    GMTest_Assert(!GMU_ConfirmMaintenance(stable,{confirmed:false},2000,"frame-6").confirmed,"disappeared notice resets")
    ; A synthetic layout is permitted only in this fixture; no production layout invented.
    identity := {key:"launcher-p3-h3",provider:"kuro",clientWidth:1280,clientHeight:720,verified:true,launcherVersion:"fixture-v1"}
    blocks := [{text:"更新",left:1000,top:620,right:1150,bottom:680}]
    GMTest_Assert(GMU_ClassifyLauncher(blocks,identity).kind = "unknown","no real verified layout means unknown")
    identity.layout := {verified:true,launcherVersion:"fixture-v1",button:{left:0.7,top:0.8,right:0.98,bottom:0.98},status:{left:0.5,top:0.65,right:0.98,bottom:0.95}}
    for pair in [["更新","update"],["下載","download"],["開始遊戲","play"],["進入遊戲","play"],["进入游戏","play"],["Start Game","play"],["繼續","resume"]] {
        blocks[1].text := pair[1]
        got := GMU_ClassifyLauncher(blocks,identity)
        GMTest_Assert(got.kind = pair[2] && IsObject(got.button),"verified button " pair[1])
    }
    GMTest_Assert(GMU_ClassifyLauncher([OcrFixture("版本更新公告")],identity).kind = "unknown","news body is not button")
    GMTest_Assert(GMU_ClassifyLauncher([{text:"開始遊戲",left:10,top:630,right:200,bottom:680}],identity).kind = "unknown","other row/column ignored")
    GMTest_Assert(GMU_ClassifyLauncher([{text:"進入遊戲",left:10,top:630,right:200,bottom:680}],identity).kind = "unknown","enter-game text outside action ROI is not clicked")
    GMTest_Assert(GMU_ClassifyLauncher([{text:"進入遊戲前請更新",left:1000,top:620,right:1200,bottom:680}],identity).kind = "unknown","enter-game instructions are not an exact action button")
    for pair in [["下載中 25%","downloading"],["安装中 12%","installing"],["Verifying 99%","verifying"]] {
        got := GMU_ClassifyLauncher([{text:pair[1],left:700,top:520,right:1100,bottom:560}],identity)
        GMTest_Assert(got.kind = pair[2] && got.percent != "","stage percent is known only with evidence")
    }
    got := GMU_ClassifyLauncher([
        {text:"↓ 58.9MB/s (127.1MB/25.0GB) 0.50%",left:700,top:540,right:1180,bottom:580},
        {text:"Ⅱ 暫停下載",left:980,top:620,right:1180,bottom:680}
    ],identity)
    GMTest_Assert(got.kind = "downloading" && got.percent = 0.5 && !IsObject(got.button),
        "official launcher pause-download UI proves active download without becoming a clickable action")
    got := GMU_ClassifyLauncher([{text:"❯ 更新",left:1000,top:620,right:1150,bottom:680}],identity)
    GMTest_Assert(got.kind = "update" && IsObject(got.button),
        "harmless leading OCR glyph does not hide the official update action")
    got := GMU_ClassifyLauncher([{text:"下載中",left:700,top:520,right:1100,bottom:560}],identity)
    GMTest_Assert(got.percent = "","unknown percentage stays unknown")
    identity.launcherVersion := "new-oem"
    GMTest_Assert(GMU_ClassifyLauncher(blocks,identity).kind = "unknown","unverified launcher version is not actionable")
    identity.launcherVersion := "fixture-v2", identity.layout := GMU_DefaultKuroLayout("fixture-v2")
    GMTest_Assert(identity.layout.verified && identity.layout.button.left >= 0.65
        && identity.layout.button.top >= 0.7 && identity.layout.button.right <= 1
        && identity.layout.button.bottom <= 1,"built-in official launcher layout is restricted to the lower-right action area")
    blocks[1] := {text:"開始遊戲",left:1000,top:620,right:1150,bottom:680}
    GMTest_Assert(GMU_ClassifyLauncher(blocks,identity).kind = "play",
        "current official launcher version can use the constrained built-in OCR layout")
}

TestSteamUpdateButton() {
    ; 3.2.0.3 實機的倒數與百分比在同一個文字框，不能把秒數併入下載百分比。
    id := {key:"steam-ui",provider:"kuro",clientWidth:1308,clientHeight:784,
        verified:true,launcherVersion:"3.2.0.3",layout:GMU_DefaultKuroLayout("3.2.0.3")}
    action := {text:"业下载中",left:1055,top:666,right:1173,bottom:707}
    status := {text:"00:08:05 57.83%",left:1116,top:723,right:1266,bottom:744}
    ; 下載結束後 3.2.0.3 全畫面與兩種裁切均漏掉最後一字。只認實測的 Steam 介面。
    id.steamKuro := true
    action.text := "進入游"
    GMTest_Assert(GMU_ClassifyLauncher([action],id).kind = "play","Steam 實測漏字可進入遊戲")
    GMTest_Assert(GMU_ClassifyLauncher([action,action.Clone()],id).kind = "unknown","兩個按鈕不點擊")
    action.text := "進入游公告"
    GMTest_Assert(GMU_ClassifyLauncher([action],id).kind = "unknown","不接受前綴")
    for text in ["业下载中","下載中","暫停下載","正在下載"] {
        action.text := text
        hit := GMU_ClassifyLauncher([action,status],id)
        GMTest_Assert(hit.kind = "downloading" && !hit.button && hit.percent = 57.83,"下載中不能點擊：" text)
    }
    for pair in [["立即更新","update"],["遊戲更新","update"],["開始下載","download"],["繼續更新","resume"],["進入遊戲","play"],["Update Game","update"]] {
        action.text := pair[1]
        hit := GMU_ClassifyLauncher([action],id)
        GMTest_Assert(hit.kind = pair[2] && IsObject(hit.button),"Steam 操作：" pair[1])
    }
    for text in ["暫停下載","驗證中","正在更新","更新失敗","請登入","版本更新公告","下載資源包說明"] {
        action.text := text
        GMTest_Assert(!GMU_ClassifyLauncher([action],id).button,"不可點擊：" text)
    }
}

TestObservedKuroPlayAlias() {
    identity := {key:"verified-launcher",provider:"kuro",clientWidth:1280,clientHeight:720,
        verified:true,launcherVersion:"2.6.5.0",layout:GMU_DefaultKuroLayout("2.6.5.0")}
    button := {text:"進入游",left:1040,top:650,right:1160,bottom:690}
    GMTest_Assert(GMU_ClassifyLauncher([button],identity).kind = "play","MYTUF observed exact OCR alias identifies play")
    ; 3.2.0.2 的三個實測文字框都來自同一個 1308×784 客戶區。保留原座標，檢查排除條件與中心換算。
    current := {key:"verified-launcher",provider:"kuro",clientWidth:1308,clientHeight:784,
        verified:true,launcherVersion:"3.2.0.2",layout:GMU_DefaultKuroLayout("3.2.0.2")}
    for box in [[1084,676,1173,709],[1085,679,1173,708],[1084,679,1173,709]] {
        observed := {text:"進入游",left:box[1],top:box[2],right:box[3],bottom:box[4]}
        hit := GMU_ClassifyLauncher([observed],current)
        GMTest_Assert(hit.kind = "play" && Abs(hit.button.x-1129) <= 1 && Abs(hit.button.y-693) <= 1,
            "3.2.0.2 的右下角實測按鈕必須能辨識")
    }
    duplicate := GMU_ClassifyLauncher([observed,observed.Clone()],current)
    GMTest_Assert(duplicate.kind = "unknown" && !GM_Value(duplicate,"retryPlayRegion",false),"多個候選不可點擊或另裁切")
    empty := GMU_ClassifyLauncher([],current)
    GMTest_Assert(GM_Value(empty,"retryPlayRegion",false),"全圖漏字才允許補讀按鈕區")
    for action in ["更新","下載","確認","請登入","下載中 25%","25%"] {
        other := observed.Clone(), other.text := action
        result := GMU_ClassifyLauncher([other],current)
        GMTest_Assert(!GM_Value(result,"retryPlayRegion",false) && result.kind != "play","不得誤點：" action)
    }
    observed.text := "進入游指南"
    GMTest_Assert(GMU_ClassifyLauncher([observed],current).kind = "unknown","不接受不完整的前綴比對")
    observed.text := "進入游", current.launcherVersion := "3.2.0.3", current.layout := GMU_DefaultKuroLayout("3.2.0.3")
    GMTest_Assert(GMU_ClassifyLauncher([observed],current).kind = "unknown","未驗證版本不套用特殊辨識")
    identity.launcherVersion := "2.6.4.0", identity.layout := GMU_DefaultKuroLayout("2.6.4.0")
    GMTest_Assert(GMU_ClassifyLauncher([button],identity).kind = "unknown","alias cannot leak to untested launcher version")
    identity.launcherVersion := "2.6.5.0", identity.layout := GMU_DefaultKuroLayout("2.6.5.0")
    button.text := "進入游指南"
    GMTest_Assert(GMU_ClassifyLauncher([button],identity).kind = "unknown","alias is not a fuzzy prefix")
    button.text := "進入游", identity.verified := false
    GMTest_Assert(GMU_ClassifyLauncher([button],identity).kind = "unknown","alias never bypasses process identity")
    identity.verified := true
    GMTest_Assert(GMU_ClassifyLauncher([{text:"進入游",left:20,top:20,right:140,bottom:60}],identity).kind = "unknown","alias outside action ROI is ignored")
    GMTest_Assert(GMU_ClassifyLauncher([button,{text:"Confirm",left:1000,top:600,right:1100,bottom:640}],identity).kind = "unknown","ambiguous action buttons cannot be clicked")
}

TestKuroSelfUpdateDialog() {
    identity := {key:"launcher-dialog",provider:"kuro",clientWidth:800,clientHeight:500,verified:true,
        launcherVersion:"2.0",layout:GMU_DefaultKuroLayout("2.0"),modal:true}
    context := {text:"發現啟動器新版本，請更新啟動器",left:150,top:100,right:650,bottom:150}
    button := {text:"立即更新",left:460,top:340,right:610,bottom:380}
    result := GMU_ClassifyLauncher([context,button],identity)
    GMTest_Assert(result.kind = "launcher_update" && IsObject(result.button),"trusted self-update dialog has distinct action")
    button.text := "確認"
    GMTest_Assert(GMU_ClassifyLauncher([context,button],identity).kind = "launcher_update","traditional confirm allowed only in explicit self-update prompt")
    GMTest_Assert(GMU_ClassifyLauncher([button],identity).kind = "unknown","generic confirm without updater context is not clicked")
    context.text := "遊戲版本更新公告"
    GMTest_Assert(GMU_ClassifyLauncher([context,button],identity).kind = "unknown","game announcement is not launcher self-update")
    context.text := "啟動器更新中 37%", button.text := "取消"
    result := GMU_ClassifyLauncher([context,button],identity)
    GMTest_Assert(result.kind = "installing" && result.percent = 37 && !IsObject(result.button),"self-update progress is observed without canceling")
    context.text := "啟動器更新完成，請重新啟動啟動器", button.text := "立即重啟"
    result := GMU_ClassifyLauncher([context,button],identity)
    GMTest_Assert(result.kind = "launcher_restart" && IsObject(result.button),"explicit completed self-update can restart its launcher")
    context.text := "啟動器更新失敗，請重試"
    GMTest_Assert(GMU_ClassifyLauncher([context,button],identity).kind != "launcher_restart","failed update never accepts a restart-complete action")
    ; 更新失敗時的「確認」只能由使用者處理，不是啟動下一次下載的訊號。
    button.text := "確認"
    GMTest_Assert(GMU_ClassifyLauncher([context,button],identity).kind = "error","失敗彈窗不能當成更新提示")
    button.text := "立即重啟"
    context.text := "遊戲版本更新公告"
    GMTest_Assert(GMU_ClassifyLauncher([context,button],identity).kind = "unknown","news cannot authorize launcher restart")
    identity.verified := false
    context.text := "發現啟動器新版本，請更新啟動器", button.text := "立即更新"
    GMTest_Assert(GMU_ClassifyLauncher([context,button],identity).kind = "unknown","other program cannot become a self-updater")
}
OcrFixture(text) {
    return {text:text,left:400,top:300,right:900,bottom:350}
}
