#Requires AutoHotkey v2.0

; 遠端更新前需確認全部受管程序退出。全新循環只核對 LRMCAI，
; 維護接續已開著遊戲，也可能仍在錄影，不能把兩者誤認成殘留程序。
RRD_AssertDrained(&detail, lrmcOnly := false) {
    try {
        targets := Map("lrmcai.exe",StrLower(ResolveManagedTargetExePath("LRMCAI.exe")))
        scripts := [StrLower(GMHost_CanonicalPath(A_ScriptDir "\開啟LRMC.ahk"))]
        records := []
        query := "Select ProcessId,Name,CommandLine,CreationDate from Win32_Process where "
            . "Name='LRMCAI.exe' or Name like '%AutoHotkey%'"
        if !lrmcOnly {
            for name in ["Client-Win64-Shipping.exe","Wuthering Waves.exe"]
                targets[StrLower(name)] := StrLower(ResolveManagedTargetExePath(name))
            query .= " or Name='Client-Win64-Shipping.exe' or Name='Wuthering Waves.exe' or Name='ffmpeg.exe'"
        }
        for proc in ComObjGet("winmgmts:").ExecQuery(query) {
            record := ReadManagedProcessRecord(proc.ProcessId + 0,String(proc.CreationDate))
            records.Push({pid:proc.ProcessId + 0,name:String(proc.Name),known:IsObject(record),
                path:IsObject(record) ? record.path : "",cmd:String(proc.CommandLine)})
        }
        result := RRD_Decide(records,targets,scripts,DllCall("GetCurrentProcessId"))
        detail := lrmcOnly && result.ok ? "LRMCAI 與管理腳本均已確認退出" : result.detail
        return result.ok
    } catch as err {
        detail := "無法驗證受管程序已全部退出：" err.Message
        return false
    }
}

RRD_Decide(records,targets,scripts,selfPid) {
    for record in records {
        if record.pid = selfPid
            continue
        name := StrLower(record.name), path := StrLower(record.path)
        reason := ""
        ; 僅受管目標需要驗證身分，外部工具即使路徑不可讀也不應阻擋重啟。
        if !targets.Has(name) && !InStr(name,"autohotkey") && name != "ffmpeg.exe"
            continue
        if !record.known
            reason := "程序身分不可讀"
        else if targets.Has(name) {
            expected := targets[name]
            if expected = "" || path = expected
                reason := "目標程式尚未退出"
        } else if InStr(name,"autohotkey") {
            if record.cmd = ""
                reason := "子腳本命令列不可讀"
            else {
                for argument in ParseManagedCommandLine(record.cmd) {
                    if !RegExMatch(argument,"i)\.ahk$")
                        continue
                    if !RegExMatch(argument,"i)^(?:[A-Z]:[\\/]|\\\\)") {
                        ; 手動工具可用相對路徑啟動。只有與受管腳本同名才需保留不確定性。
                        SplitPath(StrReplace(argument,"/","\"),&leaf)
                        for script in scripts {
                            SplitPath(script,&expectedLeaf)
                            if leaf = expectedLeaf
                                reason := "子腳本相對路徑無法證明屬於其他安裝"
                        }
                        continue
                    }
                    canonical := StrLower(GMHost_CanonicalPath(argument))
                    if canonical = ""
                        reason := "子腳本絕對路徑無法確認"
                    for script in scripts
                        if script != "" && canonical = script
                            reason := "受管子腳本尚未退出"
                }
            }
        } else if name = "ffmpeg.exe" {
            if record.cmd = "" || IsManagedByCurrentScriptFfmpegCommand(record.cmd)
                reason := "受管錄影尚未退出或命令列不可讀"
        }
        if reason != ""
            return {ok:false,detail:reason " | " record.name " PID=" record.pid}
    }
    return {ok:true,detail:"受管遊戲、LRMCAI、子腳本與錄影均已確認退出"}
}
