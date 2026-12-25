#Requires AutoHotkey v2.0
#SingleInstance Force

sourcePath := A_ScriptDir "\..\payload\全自動.ahk"
source := FileRead(sourcePath, "UTF-8")

AssertTrue(condition, message) {
    ; 隔離測試只回報錯誤與退出碼，避免背景驗證卡在錯誤對話框。
    if !condition {
        FileAppend(message "`n", "**")
        ExitApp(1)
    }
}

startAt := InStr(source, "`nWaitGameReadyAfterConnect(")
endAt := InStr(source, "`nClickWutheringClientPointForInput(", false, startAt + 1)
AssertTrue(startAt > 0 && endAt > startAt, "找不到連接後遊戲就緒函式")
block := SubStr(source, startAt, endAt - startAt)

AssertTrue(InStr(block, "loadingGraceSec := 150"),
    "MyTUF 載入寬限未設定為 150 秒")
AssertTrue(InStr(block, "if !hwnd") && InStr(block, "game_window_missing_before_grace"),
    "載入寬限前未區分遊戲視窗已消失")
AssertTrue(InStr(block, "IsLoginScreenByOcr(hwnd)"),
    "載入寬限缺少登入頁／載入中診斷")
AssertTrue(InStr(block, "WaitEscMenuOCR(hwnd, loadingGraceSec,generationNonce)"),
    "遊戲仍存活時沒有追加主畫面驗證")
AssertTrue(InStr(block, "loading_grace_ready") && InStr(block, "loading_grace_timeout"),
    "載入寬限成功與逾時結果未細分")
AssertTrue(!InStr(block, "ClickWuthering") && !InStr(block,"ForceActivateWindowForInput")
    && InStr(block,"io.Foreground() != hwnd") && InStr(block,"io.Confirm(obs)"),
    "不可使用強制切換或中心盲點")
; 只有確認區服成功的啟動分支才能傳入原視窗與排程，不能套用到遠端登入備援。
verifiedAt := InStr(source, "GM_ConfirmLoginSchedule(maintenanceScheduleToken)")
focusAt := InStr(block, "io.TryRequestForeground(confirmedToken)")
captureAt := InStr(block, "io.Observe(true)")
AssertTrue(verifiedAt > 0 && InStr(source, "gameHwnd := loginDetected ? hwndLogin", false, verifiedAt)
    && InStr(source, "WaitGameReadyAfterConnect(gameHwnd,,,", false, verifiedAt)
    && focusAt > 0 && captureAt > focusAt, "確認區服、前景請求與重新辨識的交接順序錯誤")

; 新登入、慢載入和原已在主畫面都須先通過驗證，再由同一入口交接給 LRMCAI。
readyAt := InStr(source, "`nGM_MarkReady()")
launchAt := InStr(source, "Run(lrmcCmd)")
monitorAt := InStr(source, "`nMonitorRewardAndShutdown()")
AssertTrue(readyAt > 0 && launchAt > readyAt && monitorAt > launchAt, "驗證、LRMCAI 和收尾監測順序錯誤")
handoff := SubStr(source, readyAt, launchAt - readyAt)
AssertTrue(InStr(handoff, "開啟LRMC.ahk") && !RegExMatch(handoff, "im)^\s*Run(?:Wait)?\("),
    "主畫面就緒後只能交接給 LRMCAI")
AssertTrue(!RegExMatch(source, "i)聲骸合成|synthesis|\bCS_"), "主流程仍啟動或依賴聲骸合成")

; 已確認登入頁不能拿「尚未進入遊戲」當成反覆失敗，也不能在沒點擊時就進入載入寬限。
detectAt := InStr(source, "`nDetectWutheringAndExit(&loginDetected := false)")
detectEnd := InStr(source, "`nWutheringUpdateProcessAlive(handle) {", false, detectAt)
detect := SubStr(source,detectAt,detectEnd-detectAt)
AssertTrue(detectAt > 0 && !InStr(detect,"WaitEscMenuOCR("), "登入檢查不應提前呼叫主畫面驗證")
AssertTrue(InStr(block,"WaitEscMenuOCR(hwnd,50,generationNonce)") > InStr(block,"io.Confirm(obs)"),
    "實體連接後才進入正式主畫面驗證")

FileAppend("Game-ready loading grace policy tests passed`n", "*")
ExitApp 0
