#Requires AutoHotkey v2.0
#Include ManagedProcessGuard.ahk

; 僅解析本機 LRMCAI 回應，不執行外部字串。保留陣列順序與物件層級，
; 避免把導覽、回放和任務內同名的狀態欄位混在一起。
class LrmJson {
    static Parse(s) {
        pos := 1
        result := this.Value(s,&pos,0)
        if Trim(SubStr(s,pos)," `t`r`n") != ""
            throw Error("API 回應尾端格式錯誤")
        return result
    }
    static Value(s,&pos,depth) {
        if depth > 32 || !RegExMatch(s,'\G\s*("(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"|true|false|null|-?\d+(?:\.\d+)?(?:[Ee][+-]?\d+)?|[\[{])',&m,pos)
            throw Error("API 回應值格式錯誤")
        pos += m.Len, v := m[1], head := SubStr(v,1,1)
        if head = '"' {
            str := SubStr(v,2,-1), start := 1, out := ""
            static escapes := Map("n","`n","r","`r","t","`t","b","`b","f","`f","/","/","\","\",'"','"')
            while slash := InStr(str,"\",true,start) {
                code := SubStr(str,slash+1,1)
                out .= SubStr(str,start,slash-start) (code = "u" ? Chr(Integer("0x" SubStr(str,slash+2,4))) : escapes[code])
                start := slash + (code = "u" ? 6 : 2)
            }
            return out SubStr(str,start)
        }
        if head != "[" && head != "{"
            return v = "true" ? true : v = "false" ? false : v = "null" ? "" : Number(v)
        obj := head = "{", result := obj ? Map() : [], endChar := obj ? "}" : "]"
        loop {
            if !RegExMatch(s,"\G\s*(.)",&sep,pos)
                throw Error("API 回應未結束")
            if sep[1] = endChar {
                pos += sep.Len
                return result
            }
            if A_Index > 1 {
                if sep[1] != ","
                    throw Error("API 回應缺少分隔")
                pos += sep.Len
            }
            if obj {
                key := this.Value(s,&pos,depth+1)
                if Type(key) != "String" || result.Has(key) || !RegExMatch(s,"\G\s*:",&colon,pos)
                    throw Error("API 欄位錯誤")
                pos += colon.Len
                result[key] := this.Value(s,&pos,depth+1)
            } else
                result.Push(this.Value(s,&pos,depth+1))
        }
    }
}

; 所有端點固定在使用者設定的執行檔旁，網頁不能提供網址、PID、路徑或任意按鍵。
class LrmApi {
    __New(path, expectedPid := 0) {
        if RegExMatch(path,"i)\.lnk$")
            FileGetShortcut(path,&path)
        SplitPath path,&fileName,&dir
        if dir = "" || fileName != "LRMCAI.exe"
            throw Error("LRMCAI 設定路徑無效")
        ep := LrmJson.Parse(FileRead(dir "\_internal\datas\api_endpoint.json","UTF-8 m65536"))
        if ep["host"] != "127.0.0.1" || !IsInteger(ep["port"]) || ep["port"] < 1 || ep["port"] > 65535
            || !IsInteger(ep["pid"]) || ep["pid"] <= 0 || (expectedPid && expectedPid != ep["pid"])
            throw Error("LRMCAI 端口資料不符")
        this.record := MPG_ReadRecord(ep["pid"],path)
        if !IsObject(this.record)
            throw Error("LRMCAI 程序不符")
        this.apiRoot := "http://127.0.0.1:" ep["port"] "/api/"
        health := this.Call("health")
        if health["service"] != "LRMCAI-AI-API" || health["pid"] != ep["pid"] || !health["ok"]
            throw Error("LRMCAI API 身分不符")
    }
    Call(route,body := "") {
        result := LrmJson.Parse(this.Request(route,body))
        if !result["ok"]
            throw Error("LRMCAI 拒絕請求")
        return result.Get("data","")
    }

    ; 1280×720 的 PNG 回應可能超過一般 JSON 上限。圖片只走明確的專用端點，
    ; 不讓任何其他 API 擴大回應限制或自行指定檔名。整張圖僅供本機比較。
    GameFrame(hwnd) {
        raw := this.Request("vision/screenshot",'{"region":[0,0,1280,720]}')
        if !RegExMatch(raw,'"ok"\s*:\s*true\b') || !RegExMatch(raw,'"hwnd"\s*:\s*(\d+)\b',&handle)
            || Integer(handle[1]) != hwnd || !RegExMatch(raw,'"image_size"\s*:\s*\[\s*1280\s*,\s*720\s*\]')
            || !RegExMatch(raw,'"image_base64"\s*:\s*"(iVBORw0KGgo[A-Za-z0-9+/]+=*)"',&match)
            throw Error("LRMCAI 圖片不符")
        frame := ImagePutBuffer({Base64:match[1]})
        if frame.width != 1280 || frame.height != 720
            throw Error("LRMCAI 圖片尺寸不符")
        return frame
    }

    Request(route,body := "") {
        ; 不經代理、不允許重新導向或自動認證。寫入逾時時不可重送。
        if body != "" {
            current := MPG_ReadRecord(this.record.pid,this.record.path)
            if !IsObject(current) || current.started != this.record.started
                throw Error("LRMCAI 程序已更換")
        }
        http := ComObject("WinHttp.WinHttpRequest.5.1")
        http.Open(body = "" ? "GET" : "POST",this.apiRoot route,false)
        http.SetProxy(1)
        http.SetAutoLogonPolicy(2)
        http.Option[6] := false
        ; 長按 P 的接收時間要包含按住時間，避免正常完成時剛好撞到 1.5 秒逾時。
        http.SetTimeouts(500,500,1000,(route="vision/screenshot" || route="input/key") ? 3500 : 1500)
        if body != "" {
            http.SetRequestHeader("Content-Type","application/json; charset=utf-8")
            http.Send(body)
        } else
            http.Send()
        response := http.ResponseText
        if http.Status != 200 || StrLen(response) > (route="vision/screenshot" ? 6000000 : 1048576)
            throw Error("LRMCAI 請求失敗")
        return response
    }
    ; 暫停與繼續都不能建立新任務。只在前置狀態相符時發一次，讀回狀態才算成功。
    Control(action) {
        if !RegExMatch(action,"^(pause|resume|stop)$")
            throw Error("未知動作")
        if action != "stop" {
            taskState := this.Call("run/status")["run"]
            if !taskState["running"]
                return false
            if taskState["paused"] = (action = "pause")
                return true
        }
        this.Call("run/" action,"{}")
        return this.WaitState(action)
    }
    WaitState(action) {
        loop 6 {
            taskState := this.Call("run/status")["run"]
            if action = "stop" ? !taskState["running"] : (taskState["running"] && taskState["paused"] = (action = "pause"))
                return true
            DllCall("Sleep","UInt",150)
        }
        return false
    }
    ; 全新啟動才選工具列第一包。第一包停用、缺檔或沒有任務時不跳到別包。
    StartFirst() {
        taskState := this.Call("run/status")["run"]
        if taskState["running"] || taskState["paused"]
            return false
        pack := this.Call("packs")["packs"][1], path := pack["path"]
        if !pack["exists"] || !pack["enabled"] || pack["task_count"] < 1 || path = ""
            return false
        if !pack["active"] {
            quoted := StrReplace(StrReplace(path,"\","\\"),'"','\"')
            this.Call("packs/select",'{"path":"' quoted '"}')
        }
        loop 10 {
            data := this.Call("packs"), first := data["packs"][1]
            if first["path"] != path || !first["enabled"] || !first["exists"]
                return false
            if first["active"] && data["current"] = path {
                taskState := this.Call("run/status")["run"]
                if taskState["running"] || taskState["paused"]
                    return false
                this.Call("run/start","{}")
                return this.WaitState("start")
            }
            DllCall("Sleep","UInt",200)
        }
        return false
    }
}
