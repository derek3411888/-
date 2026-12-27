#Requires AutoHotkey v2.0
#Include GameMaintenanceFixtures.ahk
#Include ..\payload\GameUpdateAdapters.ahk
GMTest_Run(TestUpdateAdapters)
TestUpdateAdapters() {
    TestLauncherModalSelection()
    TestReturnedLauncher()
    calls := [], allowed := false, persisted := false, observation := {phase:"unknown"}
    install := {provider:"steam",appId:3513350,launchAdapterReady:true,updateAdapterReady:true,identityVerified:true,
        launcherPath:TestRuntime_NewCaseDir("gm-adapter") "\Steam 遊戲庫\steam.exe",fingerprint:"i1"}
    action := {type:"start_update",actionId:"fixture-start",expectedRevision:"r1",expectedRemoteGeneration:1,expectedFingerprint:"i1"}
    hooks := {CanAct:(*) => allowed,ValidateInstall:(*) => true,PersistIntent:(*) => persisted,
        LaunchSteam:(args*) => calls.Push(args),LaunchKuro:(args*) => calls.Push(args),
        ClickVerified:(*) => false,ReadObservation:(*) => observation}
    result := GMU_Start(install,action,hooks)
    GMTest_Assert(!result.ok && calls.Length = 0,"guard prevents launch")
    allowed := true
    result := GMU_Start(install,action,hooks)
    GMTest_Assert(!result.ok && calls.Length = 0,"journal must persist first")
    persisted := true, install.appId := 999
    GMTest_Assert(!GMU_Start(install,action,hooks).ok && calls.Length = 0,"wrong Steam App rejected")
    install.appId := 3513350, install.identityVerified := false
    GMTest_Assert(!GMU_Start(install,action,hooks).ok,"launcher identity required")
    install.identityVerified := true, action.expectedFingerprint := "old"
    GMTest_Assert(!GMU_Start(install,action,hooks).ok,"stale install fingerprint rejected")
    action.expectedFingerprint := "i1", hooks.ValidateInstall := (*) => false
    GMTest_Assert(!GMU_Start(install,action,hooks).ok,"current install identity revalidated")
    hooks.ValidateInstall := (*) => true, observation := {phase:"game_running",identityVerified:true}
    result := GMU_Start(install,action,hooks)
    GMTest_Assert(result.ok && !result.attempted && calls.Length = 0,"existing correct game adopted without launch")
    observation := {phase:"downloading"}
    result := GMU_Start(install,action,hooks)
    GMTest_Assert(result.ok && !result.attempted && calls.Length = 0,"Steam autonomous download only observed")
    observation := {phase:"unknown"}, action.recoveredIntent := true
    GMTest_Assert(!GMU_Start(install,action,hooks).attempted && calls.Length = 0,"persisted intent not blindly replayed")
    action.recoveredIntent := false
    result := GMU_Start(install,action,hooks)
    GMTest_Assert(result.ok && result.attempted && calls.Length = 1,"single guarded launch")
    GMTest_Assert(calls[1][1] = install.launcherPath && calls[1][2] = 3513350,"fixed Steam App argument")
    GMTest_Assert(calls[1][3] = '"' install.launcherPath '" -applaunch 3513350',"quoted path with spaces")
    GMTest_Assert(!GMU_Start(install,action,hooks).attempted && calls.Length = 1,"same attempt object cannot launch twice")
    for provider in ["unknown","ambiguous","epic"] {
        install.provider := provider
        GMTest_Assert(!GMU_Start(install,action,hooks).ok,"unsupported provider " provider)
    }
    install.provider := "steam", install.appId := 3513350, install.updateAdapterReady := true
    action.actionId := "second", action.attempted := false
    hooks.PersistIntent := (*) => FlipAdapterGuard(&allowed)
    GMTest_Assert(!GMU_Start(install,action,hooks).ok && calls.Length = 1,"STOP during intent persistence blocks launch")
    install.launcherPath .= '`" & extra'
    failed := false
    try GMU_BuildLaunchCommand(install)
    catch
        failed := true
    GMTest_Assert(failed,"launcher command injection rejected")
    install.launcherPath := TestRuntime_RepoRoot() "\fixture\steam.exe"
    for phase in ["queued","downloading","installing","verifying","update_ready","paused_download","login_required","offline","error","unknown"] {
        worker := {phase:phase,progressPercent:23,bytesDone:23,bytesTotal:100,observedAt:10000,detail:"fixture",errorCode:""}
        got := GMU_Observe(install,worker,0)
        GMTest_Assert(got.phase = phase && got.phase != "game_ready","preserve distinct update evidence " phase)
        if phase = "update_ready"
            GMTest_Assert(got.progressPercent = "","ready has no invented stage percentage")
    }
    GMTest_Assert(GMU_Observe(install,{phase:"game_ready"},0).phase = "unknown","worker cannot certify main screen")
    install.provider := "kuro", install.appId := 0, install.updateAdapterReady := false
    install.launcherPath := TestRuntime_NewCaseDir("gm-kuro-adapter") "\launcher.exe"
    install.fingerprint := "kuro-i1", action := {type:"start_update",actionId:"kuro-start",expectedRevision:"r1",
        expectedRemoteGeneration:1,expectedFingerprint:"kuro-i1"}, observation := {phase:"unknown"}
    allowed := true, hooks.PersistIntent := (*) => true
    result := GMU_Start(install,action,hooks)
    GMTest_Assert(result.ok && result.attempted && calls.Length = 2,
        "verified official launcher must open even before UI layout acceptance exists")
    GMTest_Assert(calls[2][1] = install.launcherPath && calls[2][2] = '"' install.launcherPath '"',
        "official launcher uses its exact verified path without extra arguments")
    target := {pid:123,hwnd:456,path:"fixture",identityVerified:true,foregroundVerified:true,desktopAvailable:true}
    action := {type:"click_update",actionId:"button-1",expectedRemoteGeneration:1}
    allowed := true, persisted := true, calls := []
    hooks.PersistIntent := (*) => true, hooks.ClickVerified := (args*) => RecordAdapterClick(calls,args)
    hooks.ReadObservation := (*) => {phase:"unknown"}
    result := GMU_ApplyAction(target,action,hooks)
    GMTest_Assert(!result.ok && result.errorCode = "UPDATE_ACTION_UNCONFIRMED" && calls.Length = 1,"click not mislabeled as update success")
    GMTest_Assert(!GMU_ApplyAction(target,action,hooks).ok && calls.Length = 1,"unconfirmed button not clicked repeatedly")
    target.foregroundVerified := false, action := {type:"click_update",actionId:"button-2"}
    GMTest_Assert(!GMU_ApplyAction(target,action,hooks).ok && calls.Length = 1,"wrong foreground cannot receive click")
    target.foregroundVerified := true, action := {type:"click_update",actionId:"button-3"}
    hooks.ClickVerified := (*) => false, hooks.ReadObservation := (*) => {phase:"downloading"}
    GMTest_Assert(!GMU_ApplyAction(target,action,hooks).ok,"rejected click cannot be called an applied action")
    launcher := {pid:80,hwnd:81,started:100,path:install.launcherPath,identityVerified:true,foregroundVerified:true,desktopAvailable:true}
    live := launcher.Clone(), taps := [], guard := {CanAct:(*) => true,InspectWindow:(*) => live,
        PrepareWindow:(*) => true,ClickPoint:(args*) => RecordAdapterClick(taps,args)}
    button := {x:100,y:200}, action := {type:"click_update",button:button}
    GMTest_Assert(GMU_ClickLauncherVerified(install,launcher,action,guard) && taps.Length = 1,"launcher-specific wrapper permits exact identity")
    live.path := TestRuntime_RepoRoot() "\fixture\pythonw.exe"
    GMTest_Assert(!GMU_ClickLauncherVerified(install,launcher,action,guard) && taps.Length = 1,"OKWW never masquerades as launcher")
    live := launcher.Clone(), live.pid := 82
    GMTest_Assert(!GMU_ClickLauncherVerified(install,launcher,action,guard) && taps.Length = 1,"HWND with replaced PID rejected")
    live := launcher.Clone(), live.started := 101
    GMTest_Assert(!GMU_ClickLauncherVerified(install,launcher,action,guard) && taps.Length = 1,"launcher PID reuse must reject the click")
    SplitPath(install.launcherPath,,&officialRoot)
    launcher.path := officialRoot "\2.6.5.0\launcher_main.exe", live := launcher.Clone()
    GMTest_Assert(GMU_ClickLauncherVerified(install,launcher,action,guard) && taps.Length = 2,
        "official versioned launcher_main window receives verified physical click")
    launcher.path := officialRoot "-other\2.6.5.0\launcher_main.exe", live := launcher.Clone()
    GMTest_Assert(!GMU_ClickLauncherVerified(install,launcher,action,guard) && taps.Length = 2,"sibling install is not the selected official launcher")
    launcher.path := officialRoot "\untrusted\launcher_main.exe", live := launcher.Clone()
    GMTest_Assert(!GMU_ClickLauncherVerified(install,launcher,action,guard),"unrecognized helper subfolder cannot receive updater input")

    ; Steam 與獨立官版可以同時存在。只允許安裝清單指向的子啟動器接收點擊。
    steam := {provider:"steam",appId:3513350,steamKuro:true,identityVerified:true,
        launcherPath:"C:\Steam\steam.exe",gameRoot:officialRoot "\Wuthering Waves Game"}
    launcher.path := officialRoot "\3.2.0.3\launcher_main.exe", live := launcher.Clone()
    GMTest_Assert(GMU_ClickLauncherVerified(steam,launcher,action,guard) && taps.Length = 3,"Steam 鳴潮版本目錄下的官方 UI")
    for bad in [steam.launcherPath,officialRoot "-other\3.2.0.3\launcher_main.exe",officialRoot "\3.2.0.3\launcher_updater.exe"] {
        live.path := bad
        GMTest_Assert(!GMU_IsLauncherProcessPath(steam,bad),"拒絕非官方前景：" bad)
    }
    steam.steamKuro := false
    GMTest_Assert(!GMU_IsLauncherProcessPath(steam,launcher.path),"舊版 Steam 不猜測相鄰目錄")
}

TestReturnedLauncher() {
    ; 只在遊戲退出後收起同套安裝的主窗。模擬晚到、視窗重用和不回應，測試不接觸真實桌面。
    for provider in ["steam","kuro"] {
        install := {provider:provider,appId:3513350,steamKuro:true,identityVerified:true,
            launcherPath:provider="steam" ? "C:\Steam\steam.exe" : "D:\fixture\launcher.exe",
            gameRoot:"D:\fixture\Wuthering Waves Game"}
        for scenario in ["delay","stillRunning","other","steam","dialog","reused","ignored","absent","duplicate"] {
            mode := scenario, tick := 0, sent := 0, current := 0
            candidate := {hwnd:20,pid:30,started:100,owner:0,visible:true,enabled:true,desktopAvailable:true,identityVerified:true,
                path:"D:\fixture\3.2.0.3\launcher_main.exe"}
            if mode = "other"
                candidate.path := "D:\fixture2\3.2.0.3\launcher_main.exe"
            if mode = "steam"
                candidate.path := "C:\Steam\steam.exe"
            if mode = "dialog"
                candidate.owner := 11
            current := candidate.Clone()
            if mode = "reused"
                current.started := 101
            ops := {Now:(*)=>tick, Wait:(ms)=>tick+=ms, GameClosed:(*)=>mode!="stillRunning",
                List:(*)=>tick < 2500 || mode="absent" || (sent && mode!="ignored") ? []
                    : mode="duplicate" ? [candidate,{hwnd:21,visible:true,enabled:true,owner:0,identityVerified:true,path:candidate.path}] : [candidate],
                Inspect:(*)=>current, Close:(*)=>(sent++,true)}
            result := GMU_DismissReturnedLauncher(install,ops,5000)
            GMTest_Assert(sent=(mode="delay" || mode="ignored" ? 1 : 0), "關閉範圍錯誤：" provider "/" mode)
            GMTest_Assert((result="closed")=(mode="delay") && tick<=5250, "收尾判定或上限錯誤：" mode)
        }
    }
}

TestLauncherModalSelection() {
    parent := {hwnd:10,pid:20,started:100,identityVerified:true,visible:true,enabled:false,owner:0}
    dialog := {hwnd:11,pid:20,started:100,identityVerified:true,visible:true,enabled:true,owner:10}
    selected := GMU_SelectLauncherWindow([parent,dialog])
    GMTest_Assert(IsObject(selected) && selected.hwnd = 11,"launcher-owned update dialog overrides disabled main window")
    unrelated := dialog.Clone(), unrelated.hwnd := 12, unrelated.owner := 0
    GMTest_Assert(!IsObject(GMU_SelectLauncherWindow([parent,dialog,unrelated])),"two independent launcher windows must not be guessed")
    dialog.identityVerified := false
    GMTest_Assert(!IsObject(GMU_SelectLauncherWindow([parent,dialog])),"foreign updater dialog cannot be adopted")
}
FlipAdapterGuard(&allowed) {
    allowed := false
    return true
}
RecordAdapterClick(calls,args) {
    calls.Push(args)
    return true
}
