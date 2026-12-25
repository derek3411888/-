#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, StdOut
#Include GameMaintenanceFixtures.ahk
#Include ..\payload\RewardMonitorIncidentPolicy.ahk
global CFG_FILE := "", REWARD_MONITOR_STATE_SECTION := "reward_monitor_runtime"
global REMOTE_STOP_IN_PROGRESS := false, EXITING_FROM_TRAY := false, __RESTART_IN_PROGRESS := false
global REMOTE_CONTROL_ACTIVE := true, paused := false, __REWARD_MONITOR_COMPLETION_PENDING := true
global SERVER_SCHEDULE_ENABLED := true, CURRENT_SERVER_TARGET := "Asia", SERVER_COMPLETED_CYCLE_MAP := Map()
global __NEXTSERVER_RESTART := false, isRestart := false, isNextServerCycle := false
global activeKey := "20261023|Asia|fixture.log", during := ""
global advances := 0, shutdowns := 0, fixtureSeq := 0
global failedWrite := "", droppedWrite := "", forbidPendingRewrite := false, crashAtShutdown := false
global REWARD_TASK_ABANDON_NEED_COUNT := 5, REWARD_TASK_ABANDON_WINDOW_SEC := 90
GMTest_Run(TestDurableFinish)
TestDurableFinish() {
    global CFG_FILE, advances, shutdowns, failedWrite, droppedWrite, during
    global paused, REMOTE_STOP_IN_PROGRESS, __RESTART_IN_PROGRESS, SERVER_COMPLETED_CYCLE_MAP
    global forbidPendingRewrite, crashAtShutdown, SERVER_SCHEDULE_ENABLED, isRestart, activeKey
    global __REWARD_MONITOR_COMPLETION_PENDING
    state := Seed()
    failedWrite := "reward_monitor_runtime:pending_at"
    GMTest_Assert(RewardMonitorFinish(state) = "failed" && shutdowns = 0 && advances = 0,
        "領獎時間未保存，不可收尾或切服")
    state := Seed(), droppedWrite := "reward_monitor_runtime:pending_at"
    GMTest_Assert(RewardMonitorFinish(state) = "failed" && shutdowns = 0,
        "寫入落空須由回讀攔下")
    ; 模擬持久保存最後一筆游標時才收到命令，檢查提交前仍會重新核對遠端狀態。
    for control in ["PAUSE","STOP","RESTART"] {
        state := Seed(), during := control
        expected := control = "PAUSE" ? "paused" : "stopped"
        GMTest_Assert(RewardMonitorFinish(state) = expected && shutdowns = 0 && advances = 0
            && !SERVER_COMPLETED_CYCLE_MAP.Has("Asia"), "命令到達後禁止標記完成、關閉或切服：" control)
        GMTest_Assert(IniRead(CFG_FILE,REWARD_MONITOR_STATE_SECTION,"pending_at","") = "2026-10-23 10:00:00",
            "original completion time survives control interruption")
    }
    state := Seed(), failedWrite := "server_completed:Asia"
    GMTest_Assert(RewardMonitorFinish(state) = "failed" && !SERVER_COMPLETED_CYCLE_MAP.Has("Asia") && advances = 0,
        "failed server mark cannot appear completed in memory or advance")
    failedWrite := "", forbidPendingRewrite := true
    GMTest_Assert(RewardMonitorFinish(state) = "completed" && shutdowns = 1 && advances = 1,
        "重試只提交原紀錄，不改寫領獎時間")
    GMTest_Assert(IniRead(CFG_FILE,REWARD_MONITOR_STATE_SECTION,"completion_recorded","") = "1"
        && IniRead(CFG_FILE,REWARD_MONITOR_STATE_SECTION,"pending_at","") = "2026-10-23 10:00:00"
        && __REWARD_MONITOR_COMPLETION_PENDING,"completed pending is retained through shutdown")
    forbidPendingRewrite := false
    GMTest_Assert(!ClearRewardMonitorRuntimeState(state.key)
        && IniRead(CFG_FILE,REWARD_MONITOR_STATE_SECTION,"pending_at","") = state.pendingAt,
        "意外清理不可撤銷已回讀確認的收尾紀錄")
    state.taskAbandonHits := 5
    GMTest_Assert(!HostHoldCompletion(state),"延遲抵達的事故日誌不可撤銷已確認的紀錄")
    state.completionRecorded := false
    GMTest_Assert(HostHoldCompletion(state),"unrecorded pending retains original 90-second/burst protection")
    state := Seed(), droppedWrite := "server_completed:Asia"
    GMTest_Assert(RewardMonitorFinish(state) = "failed" && !SERVER_COMPLETED_CYCLE_MAP.Has("Asia") && advances = 0,
        "mark readback mismatch cannot populate memory or advance")
    state := Seed()
    SaveRewardMonitorRuntimeState(state)
    failedWrite := "reward_monitor_runtime:completion_recorded"
    GMTest_Assert(RewardMonitorFinish(state) = "failed" && advances = 0,
        "completion-record write failure cannot advance schedule")
    failedWrite := ""
    GMTest_Assert(RewardMonitorFinish(state) = "completed" && shutdowns = 1,
        "完成紀錄寫入失敗後仍可重試，僅關閉一次")
    state := Seed(), crashAtShutdown := true, caught := false
    try RewardMonitorFinish(state)
    catch
        caught := true
    GMTest_Assert(caught && IniRead(CFG_FILE,REWARD_MONITOR_STATE_SECTION,"completion_recorded","") = "1",
        "crash at shutdown preserves durable completed pending")
    crashAtShutdown := false, SERVER_COMPLETED_CYCLE_MAP := Map(), isRestart := true
    restored := LoadRewardMonitorRuntimeState("fixture.log",0)
    GMTest_Assert(restored.pendingAt = "2026-10-23 10:00:00" && restored.completionRecorded,
        "restart restores original pending time and completion record")
    forbidPendingRewrite := true
    GMTest_Assert(RewardMonitorFinish(restored) = "completed" && shutdowns = 2,
        "收尾中斷後重啟沿用已確認的領獎時間")
    forbidPendingRewrite := false
    ; 跨日重啟沿用原始領獎條件，不依賴其他子程序或額外的成功檔案。
    state := Seed()
    SaveRewardMonitorRuntimeState(state)
    activeKey := "20261024|Asia|new.log", isRestart := true
    restored := LoadRewardMonitorRuntimeState("new.log",0)
    GMTest_Assert(restored.key = state.key && restored.pendingAt = state.pendingAt,
        "跨日重啟時保留原有監測識別及時間")
    state := Seed()
    SaveRewardMonitorRuntimeState(state)
    changed := state.Clone(), changed.pendingAt := "2026-10-23 11:00:00"
    GMTest_Assert(RewardMonitorFinish(changed) = "failed" && shutdowns = 0,
        "領獎時間不符時不可覆寫原紀錄")
    state := Seed(), SERVER_SCHEDULE_ENABLED := false
    GMTest_Assert(RewardMonitorFinish(state) = "completed"
        && IniRead(CFG_FILE,REWARD_MONITOR_STATE_SECTION,"completion_recorded","") = "1",
        "single mode also retains durable completed pending")
    activeKey := "20261024|HMT|new.log", isRestart := false
    next := LoadRewardMonitorRuntimeState("new.log",0)
    GMTest_Assert(next.key = activeKey && next.pendingReason = "",
        "verified completed previous server/day permits a legitimate new monitor")
    GMTest_Assert(SaveRewardMonitorRuntimeState(next),"completed old cycle cannot permanently block a new cycle")
}
Seed() {
    global CFG_FILE, fixtureSeq, advances, shutdowns, failedWrite, droppedWrite
    global forbidPendingRewrite, crashAtShutdown, SERVER_COMPLETED_CYCLE_MAP, paused, during
    global REMOTE_STOP_IN_PROGRESS, __RESTART_IN_PROGRESS, SERVER_SCHEDULE_ENABLED, isRestart, isNextServerCycle
    global activeKey, __REWARD_MONITOR_COMPLETION_PENDING
    fixtureSeq += 1, CFG_FILE := A_ScriptDir "\durable-" fixtureSeq ".ini"
    advances := 0, shutdowns := 0, failedWrite := "", droppedWrite := ""
    forbidPendingRewrite := false, crashAtShutdown := false, SERVER_COMPLETED_CYCLE_MAP := Map()
    paused := false, during := "", REMOTE_STOP_IN_PROGRESS := false, __RESTART_IN_PROGRESS := false
    SERVER_SCHEDULE_ENABLED := true, isRestart := false, isNextServerCycle := false
    activeKey := "20261023|Asia|fixture.log", __REWARD_MONITOR_COMPLETION_PENDING := true
    state := LoadRewardMonitorRuntimeState("fixture.log",0)
    state.pendingReason := "verified reward", state.pendingAt := "2026-10-23 10:00:00"
    return state
}
HostIniWrite(value,file,section,key) {
    global failedWrite, droppedWrite, forbidPendingRewrite, during, paused, REMOTE_STOP_IN_PROGRESS, __RESTART_IN_PROGRESS
    if section ":" key = failedWrite
        throw Error("isolated persistence write failure")
    if section ":" key = droppedWrite
        return
    if forbidPendingRewrite && section = "reward_monitor_runtime" && (key = "state_key" || key = "pending_at" || key = "pending_reason")
        throw Error("提交期間不可重寫原領獎條件")
    IniWrite(value,file,section,key)
    if section = "reward_monitor_runtime" && key = "last_pos" {
        if during = "PAUSE"
            paused := true
        if during = "STOP"
            REMOTE_STOP_IN_PROGRESS := true
        if during = "RESTART"
            __RESTART_IN_PROGRESS := true
    }
}
GetRewardMonitorStateKey(path) => activeKey
RC_IsPaused() => paused
WriteLog(args*) => 0
RenewLrmcRestartBudgetAfterCompletedCycle(args*) => true
ResetRestartTrackingAfterCompletedCycle() => 0
AdvanceServerScheduleForNextCycle() {
    global advances
    advances += 1
    return false
}
TryStopScreenRecording(args*) => 0
ShutdownGameLrmcOkww(args*) {
    global shutdowns, crashAtShutdown
    shutdowns += 1
    if crashAtShutdown
        throw Error("isolated crash before final process exit")
}
