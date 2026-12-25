#Requires AutoHotkey v2.0
#Include GameMaintenanceFixtures.ahk
#Include ..\payload\GameMaintenance.ahk
#Include ..\payload\GameStableLaunch.ahk
GMTest_Run(TestStableLaunch)
TestStableLaunch() {
    for provider in ["steam","kuro"] {
        path := provider = "steam" ? "D:\fixture\steam.exe" : "D:\fixture\launcher.exe"
        install := {provider:provider,appId:3513350,launcherPath:path,identityVerified:true,gameRoot:"D:\fixture"}
        calls := [], arguments := [], tick := 0, ready := false
        hooks := {Exists:(candidate) => candidate = path, ReadKuro:(*) => {kind:"unknown"}, CanAct:(*) => true,
            Ready:(*) => ready, Now:(*) => tick, Wait:(ms) => (tick += ms,ready := true),
            Launch:(path,args := "") => (calls.Push(path),arguments.Push(args),true)}
        result := GM_StableLaunch(install,hooks,5000)
        GMTest_Assert(result.ok && calls.Length = 1 && calls[1] = path,"只允許啟動已驗證的啟動器一次")
        GMTest_Assert(arguments[1] == '"' path '"' (provider = "steam" ? " -applaunch 3513350" : ""),"Steam 或舊版庫洛命令不符")
        GMTest_Assert(!result.HasOwnProp("loginSuccess"),"window existence must not claim gameplay or login")
        result := GM_StableLaunch(install,hooks,5000)
        GMTest_Assert(result.ok && calls.Length = 1,"existing verified game never launches twice")
        ready := false, hooks.CanAct := (*) => false
        GMTest_Assert(!GM_StableLaunch(install,hooks,5000).ok && calls.Length = 1,"STOP/PAUSE prevents launch")
        hooks.CanAct := (*) => true, install.identityVerified := false
        GMTest_Assert(!GM_StableLaunch(install,hooks,5000).ok && calls.Length = 1,"unverified install cannot launch")
        install.identityVerified := true, hooks.Wait := (ms) => tick += ms
        GMTest_Assert(!GM_StableLaunch(install,hooks,500).ok && calls.Length = 2,"missing window times out without retrying or claiming success")
        allowed := true, hooks.CanAct := (*) => allowed
        hooks.Ready := (*) => (allowed := false)
        GMTest_Assert(!GM_StableLaunch(install,hooks,500).ok && calls.Length = 2,"PAUSE during window inventory cannot launch afterward")
    }
    tick := 0, intent := "PAUSE", ready := false, calls := []
    hooks := {Exists:(*) => true, Intent:(*) => intent, CanAct:(*) => intent = "RUN",
        Ready:(*) => ready, Now:(*) => tick,
        Wait:(ms) => (tick += 5000,intent := "RUN",ready := calls.Length > 0),
        Launch:(path,args := "") => (calls.Push(path),true)}
    result := GM_StableLaunch({provider:"steam",appId:3513350,launcherPath:"D:\fixture\steam.exe",identityVerified:true,gameRoot:"D:\fixture"},hooks,1000)
    GMTest_Assert(result.ok && calls.Length = 1,"PAUSE stays alive and resumes once without spending the startup timeout")
    ready := false, calls := [], tick := 0, intent := "PAUSE"
    hooks.BeforeLaunch := (*) => {ok:false,errorCode:"SKIPPED_UPDATE_DAY",detail:"day changed while paused"}
    result := GM_StableLaunch({provider:"steam",appId:3513350,launcherPath:"D:\fixture\steam.exe",identityVerified:true,gameRoot:"D:\fixture"},hooks,1000)
    GMTest_Assert(!result.ok && result.errorCode = "SKIPPED_UPDATE_DAY" && calls.Length = 0,"post-PAUSE calendar recheck can skip without launch")
    ready := true, intent := "RUN"
    result := GM_StableLaunch({provider:"steam",appId:3513350,launcherPath:"D:\fixture\steam.exe",identityVerified:true,gameRoot:"D:\fixture"},hooks,1000)
    GMTest_Assert(!result.ok && result.errorCode = "SKIPPED_UPDATE_DAY" && calls.Length = 0,"an externally appeared window cannot bypass the day gate into farming")
    TestKuroPlay()
    TestSlowGameWindow()
}

TestSlowGameWindow() {
    tick := 0, launches := 0, alive := true, intent := "RUN", notices := 0
    hooks := {Exists:(*) => true, Intent:(*) => intent, Ready:(*) => tick >= 60000,
        Now:(*) => tick, Wait:(ms) => tick += ms, Launch:(*) => (++launches,true),
        StartupAlive:(*) => alive, ReportWaiting:(*) => ++notices}
    install := {provider:"steam",appId:3513350,launcherPath:"D:\fixture\steam.exe",identityVerified:true,gameRoot:"D:\fixture"}
    result := GM_StableLaunch(install,hooks,45000)
    GMTest_Assert(result.ok && launches = 1 && notices > 0,"verified live startup gets bounded loading grace, not manual-update exit at 45 seconds")
    tick := 0, launches := 0, hooks.Ready := (*) => false
    result := GM_StableLaunch(install,hooks,45000)
    GMTest_Assert(!result.ok && tick <= 180000 && launches = 1,"a live but windowless game cannot extend its grace forever")
    tick := 0, alive := false
    result := GM_StableLaunch(install,hooks,45000)
    GMTest_Assert(!result.ok && tick = 45000,"unknown or exited startup cannot obtain live-process grace")
    tick := 0, alive := true
    hooks.Wait := (ms) => (tick += ms,intent := tick >= 50000 ? "STOP" : "RUN")
    result := GM_StableLaunch(install,hooks,45000)
    GMTest_Assert(result.errorCode = "STOPPED" && tick = 50000,"STOP interrupts extended startup without relaunch")
}

TestKuroPlay() {
    ; 以假時鐘驗證啟動器按鈕的判定，絕不開啟遊戲、截圖或送出輸入。
    install := {provider:"kuro",kuroGames:true,launcherPath:"D:\fixture\launcher.exe",identityVerified:true,gameRoot:"D:\fixture"}
    for item in ["play","noWindow","update","login_required","unknown","different","denied","midnight","stop","appeared","pause"] {
        ; AHK 的 for 變數在迴圈結束時會還原，閉包需使用本輪另存的值。
        scenario := item
        tick := 0, launches := [], clicks := 0, samples := 0, intent := "RUN", ready := false
        hooks := {Exists:(*) => true,Intent:(*) => intent,Ready:(*) => ready,Now:(*) => tick,
            Wait:(ms) => (tick += ms,intent := intent = "PAUSE" ? "RUN" : intent),
            Launch:(path,cmd) => (launches.Push(cmd),true),
            BeforeLaunch:(*) => scenario = "midnight" && samples > 0 ? {ok:false,errorCode:"SKIPPED_UPDATE_DAY"} : {ok:true},
            ReadKuro:(*) => (++samples,ready := scenario = "appeared" && samples = 2,
                intent := scenario = "stop" ? "STOP" : scenario = "pause" && samples = 2 ? "PAUSE" : "RUN",
                {kind:InStr(",update,login_required,unknown,","," scenario ",") ? scenario : "play",
                identityKey:scenario = "different" ? String(samples) : "fixture",identityVerified:true,
                launcherVersion:"3.2.0.2",button:{x:850,y:620}}),
            Play:(*) => (++clicks,ready := scenario = "play" || scenario = "pause",scenario != "denied")}
        result := GM_StableLaunch(install,hooks,5000)
        GMTest_Assert(launches.Length = 1 && launches[1] == '"D:\fixture\launcher.exe" --game Aki',"庫洛共用啟動器只派送鳴潮一次：" scenario)
        expectedClicks := InStr(",play,noWindow,denied,pause,","," scenario ",") ? 1 : 0
        GMTest_Assert(clicks = expectedClicks,"啟動器點擊次數錯誤：" scenario)
        GMTest_Assert(result.ok = (scenario = "play" || scenario = "appeared" || scenario = "pause"),"必須有已驗證的遊戲視窗：" scenario)
        if scenario = "noWindow"
            GMTest_Assert(InStr(result.detail,"已點擊進入遊戲"),"等待遊戲視窗逾時應說明已嘗試點擊")
        if scenario = "unknown" || scenario = "different"
            GMTest_Assert(InStr(result.detail,"未點擊"),"按鈕辨識逾時應和點擊後等待區分")
        if scenario = "pause"
            GMTest_Assert(samples = 4,"暫停前取樣不可沿用")
    }
    ; 指向遊戲本體或選錯啟動器時，不得退回直開。
    for invalid in ["Wuthering Waves.exe","Client-Win64-Shipping.exe","steam.exe"] {
        install.launcherPath := "D:\fixture\" invalid
        GMTest_Assert(!GM_StableLaunch(install,hooks).ok && launches.Length = 1,"不接受其他程式：" invalid)
    }
}
