#Requires AutoHotkey v2.0+
#Include GameMaintenance.ahk

FRS_ReadSection(config, section) {
    if !FileExist(config)
        return ""
    for name in StrSplit(IniRead(config),"`n","`r")
        if name = section
            return IniRead(config,section)
    return ""
}

FRS_ArchiveAndReset(config, section, historyRoot, drained) {
    ; 僅全新啟動會進入這裡。只歸檔本輪領獎監測區段，保留其他設定及各服完成時間。
    if !drained.Call()
        throw Error("舊 LRMCAI 或管理腳本仍存在或身分尚未確認")
    reward := FRS_ReadSection(config,section)
    if reward = ""
        return true
    guid := Buffer(16), text := Buffer(78)
    if DllCall("ole32\CoCreateGuid","ptr",guid,"uint") != 0
        throw Error("無法建立全新循環歷史身分")
    DllCall("ole32\StringFromGUID2","ptr",guid,"ptr",text,"int",39)
    archive := historyRoot "\" A_Now "-" RegExReplace(StrGet(text),"[^A-Za-z0-9-]","")
    GM_AtomicText(archive "\reward-state.ini",reward)
    if FileRead(archive "\reward-state.ini","UTF-8") != reward
        throw Error("全新循環歷史保存回讀不一致")
    ; 歸檔期間若舊流程重新啟動或更新了狀態，保留現場，不能刪除更新後的資料。
    if !drained.Call() || FRS_ReadSection(config,section) != reward
        throw Error("全新循環重設前舊狀態已變更")
    IniDelete(config,section)
    if FRS_ReadSection(config,section) != ""
        throw Error("全新循環重設回讀未確認")
    GM_AtomicText(archive "\reset-complete.txt","fresh-launch | " A_Now)
    return true
}
