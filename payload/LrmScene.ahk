#Requires AutoHotkey v2.0
; 純視覺判斷，不接觸網頁命令、檔案或遊戲。模型只提供分類，必須另有可驗證的
; 文字、遊戲 HUD 或地形停滯證據才可操作。所有回報使用固定短句，不轉傳 OCR 原文。
class LrmScene {
    static Model(raw) {
        static names := Map("terrain","岩壁地形","water","水域","world","戶外場景","fight","戰鬥",
            "map","地圖","tutorial","教學","dialog","提示框","menu","選單","loading","載入畫面",
            "login","登入","shop","商店","dialogue","對話","reward","獎勵")
        r := {tag:"", trusted:false, label:"模型未就緒", score:0, gap:0}
        if !RegExMatch(raw,"^([a-z]+)\|(-?\d{1,5})\|(\d{1,5})\|([01])\z",&m) || !names.Has(m[1])
            return r
        r.tag := m[1], r.score := Integer(m[2]), r.gap := Integer(m[3])
        ; 比較中央與完整構圖。分數以萬分之一為單位，只用於拒絕低相似或相近類別。
        r.trusted := m[4]="1" && r.score >= 2800 && r.score <= 10000 && r.gap >= 120
        r.label := r.trusted ? names[r.tag] : "分類不確定"
        return r
    }

    ; 只以同一快照兩秒內的 YOLO 偵測作額外否決。飛行期間可能停更，
    ; 不把前一次怪物或彈窗留到之後的任務，也不單靠目標框點擊按鈕。
    static Overlay(core) {
        try {
            vision := core["vision"]
            if Abs(core["ts"]-vision["detect_ts"]) <= 2 {
                for box in vision["detections"] {
                    if box["sim"] >= 0.75 && RegExMatch(box["label"],"^(怪物|血[条條]|[复復]蘇|复苏|退出副本|重新挑[战戰]|斩杀|斬殺)$")
                        return true
                }
            }
        }
        return false
    }

    ; 類別只用來提示下一步。無法驗證的畫面仍由使用者判斷，絕不把建議當成指令。
    static Hint(scene) {
        static hints := Map("map","請檢查地圖與傳送狀態","dialog","請查看彈窗內容，核對後手動選點",
            "tutorial","請檢查教學頁碼與下方提示","menu","請檢查選單或背包","loading","等待載入，稍後重新辨識",
            "world","請核對剩餘路點及移動情形","water","請檢查水面狀態","fight","先等待戰鬥結束",
            "dialogue","請檢查劇情對話","terrain","請比較角色位置與最近進展")
        if scene.safe && scene.kind="unknown" && scene.model.trusted
            return hints.Get(scene.model.tag,scene.description)
        return scene.description
    }

    ; 遊戲右下固定區帶不送分析。座標仍以完整客戶區寬高及 OCR 原始方框換算。
    static Analyze(blocks, w, h, lights, hud, model, prior := "") {
        out := {kind:"unknown",action:"",key:"",hold:0,point:0,signature:"",safe:false,
            description:"未能確認畫面，請人工查看", model:model, hud:hud}
        if !(blocks is Array) || w < 500 || h < 280 || !GamePreviewSafeText(blocks,hud)
            return out
        text := "", controls := [], confirms := [], page := 0, mapFound := false, dHint := false
        pHints := [], abandonLabels := [], holdHints := [], longPress := false, backHint := false
        abandonQuestion := 0, tutorialEnd := 0, otherQuestion := false, confirmCount := 0
        for b in blocks {
            token := RegExReplace(b.text,"\s+","")
            text .= token
            ; 用整行問題核對這次確認框，背景教學標題不代表任意彈窗都能按。
            if RegExMatch(token,"^(确[认定]|確[認定]|我知道了|知道了|完成教[學学])$")
                confirmCount++
            if RegExMatch(token,"是否|[?？]") && !RegExMatch(token,"^是否(?:要|真的要)?(?:放[棄弃]|退出)(?:本次|[当當]前|此次)?挑[战戰][?？]?$")
                otherQuestion := true
            if !b.HasOwnProp("boxPoint") || b.boxPoint.Length < 3
                continue
            p := b.boxPoint, x := Round((p[1].x+p[3].x)/2), y := Round((p[1].y+p[3].y)/2)
            if x < 0 || y < 0 || x >= w || y >= Floor(h*0.85)
                continue
            c := {x:x,y:y}
            if x > w*.15 && x < w*.85 && y > h*.15 && y < h*.68 {
                if RegExMatch(token,"^(?:是否|確定|确认|確認|确定)(?:要|真的要)?(?:放[棄弃]|退出)(?:本次|[当當]前|此次)?挑[战戰][?？]?$")
                    abandonQuestion++
                if RegExMatch(token,"^(?:本次)?教[学學程](?:完成|[结結]束)[！!。]?$")
                    tutorialEnd++
            }
            if x < w*.52 && y >= h*.16 && y <= h*.5 {
                n := LrmTutorialPage(token,lights)
                if n {
                    page := n
                    controls.Push(c)
                }
            }
            if x < w*.42 && y <= h*.23 && InStr(token,"探索度")
                mapFound := true, controls.Push(c)
            if y >= h*.56 && RegExMatch(token,"i)^(?:[按下]*D[>›》]?下[一壹][页頁]|下[一壹][页頁][>›》]?D)$")
                dHint := true, controls.Push(c)
            if RegExMatch(token,"i)^(?:Esc[返退關关][回出閉闭]|返回Esc)$")
                backHint := true, controls.Push(c)
            if RegExMatch(token,"i)^((?:[长長]按|按住|按下|[点點][击擊])?P)(?:放[弃棄]挑[戰战]|退出挑[戰战])?$")
                pHints.Push(c)
            if RegExMatch(token,"i)^(?:[长長]按|按住|按下|[点點][击擊])?P?(?:放[弃棄]挑[戰战]|退出挑[戰战])$")
                abandonLabels.Push(c)
            if RegExMatch(token,"i)^(?:[长長]按P|按住P)")
                longPress := true
            if RegExMatch(token,"^(?:[长長]按|按住)$")
                holdHints.Push(c)
            if x >= w*.2 && x <= w*.8 && y >= h*.42 && y <= h*.84
                && RegExMatch(token,"^(确[认定]|確[認定]|我知道了|知道了|完成教[學学])$")
                confirms.Push(c)
        }
        ; 任何涉及帳戶、付款、獎勵、消耗或永久變更的文字，優先於教學和確認提示。
        if RegExMatch(text,"i)付[费費款]|[購购][买買]|充值|支付|消耗|兌換|兑换|商店|[刪删]除|[领領]取|抽取|放[弃棄]任[务務]|重置|[綁绑]定|退出[游遊][戏戲]|登出|[邮郵]箱|二[維维][碼码]|purchase|payment|delete|password|logout|claimreward")
            || (model.trusted && RegExMatch(model.tag,"^(login|shop|reward)$")) {
            out.kind := "protected", out.description := "敏感或資源操作畫面，保留現況"
            return out
        }
        out.safe := true
        ; 對話只在上一個動作確為同一任務的教學翻頁或遊戲內放棄挑戰，且本幀文字
        ; 可交叉證明其用途時確認。一般「確定」永遠不構成單獨的點擊依據。
        confirmAbandon := prior = "abandon" && abandonQuestion=1 && !tutorialEnd
        confirmTutorial := prior = "next" && !abandonQuestion && (tutorialEnd=1
            || (lights="001" && RegExMatch(text,"雨幕[競竞]速") && RegExMatch(text,"我知道了|完成教[學学]")))
        if (confirmAbandon || confirmTutorial) && !otherQuestion && confirms.Length=1 && confirmCount=1
            && !pHints.Length && !dHint && !mapFound && !backHint {
            out.kind := "dialog", out.action := "confirm", out.point := confirms[1]
            out.description := confirmAbandon ? "確認放棄本次遊戲挑戰" : "關閉教學確認"
        } else if confirmCount || otherQuestion || abandonQuestion || RegExMatch(text,"是否|[確确][認认]放[棄弃]") {
            out.description := "確認內容不明，請人工查看"
        } else if controls.Length=(page && dHint ? 2 : 1) && !mapFound && !backHint && !pHints.Length && !abandonLabels.Length
            && (page || (dHint && RegExMatch(text,"教[学學程]|使用[说說]明"))) {
            out.kind := "tutorial", out.action := "next", out.key := "d", out.hold := 0.1
            out.point := controls[1], out.description := "教學下一頁"
        } else if !controls.Length && pHints.Length=1 && abandonLabels.Length=1
            && Abs(pHints[1].x-abandonLabels[1].x) < w*.2 && Abs(pHints[1].y-abandonLabels[1].y) < h*.045 {
            ; 有些解析度會把「長按」「P」「放棄挑戰」分成三框，只接受緊鄰同一行的提示。
            if holdHints.Length {
                if holdHints.Length != 1 || Abs(holdHints[1].x-pHints[1].x) > w*.12 || Abs(holdHints[1].y-pHints[1].y) > h*.04
                    return out
                longPress := true
            }
            out.kind := "challenge", out.action := "abandon", out.key := "p", out.point := abandonLabels[1]
            out.hold := longPress ? 1.5 : 0.1, out.description := longPress ? "長按 P 放棄本次挑戰" : "按 P 放棄本次挑戰"
        } else if !pHints.Length && !abandonLabels.Length && !page && !dHint
            && (mapFound || (backHint && RegExMatch(text,"教[學学程]|使用[说說]明|地[圖图]"))) {
            out.kind := "map", out.action := "back", out.key := "esc", out.hold := 0.1
            out.point := controls[1], out.description := "返回上一層介面"
        } else if !controls.Length && !pHints.Length && !abandonLabels.Length && hud && model.trusted
            && RegExMatch(model.tag,"^(terrain|world|water|fight)$") {
            out.kind := model.tag, out.description := model.label
        }
        ; 只在記憶體中比對按鈕與頁碼。未確認前頁確實變化就不連按。
        if out.action != ""
            out.signature := out.action "|" page "|" (out.action="next" ? lights : "")
        return out
    }
}
