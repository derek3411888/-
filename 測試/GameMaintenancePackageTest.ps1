$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GameMaintenanceTestHelpers.ps1')
$context = Initialize-ProjectDevelopmentPaths -ProjectRoot (Split-Path $PSScriptRoot -Parent) -RunName 'gm-package-test'
try {
    $packagePath = Join-Path $context.ProjectRoot '打包更新.ps1'
    $parseErrors = $null; $parseTokens = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($packagePath, [ref]$parseTokens, [ref]$parseErrors)
    Assert-GMEqual @($parseErrors).Count 0 'package script parses'
    $serverPackage = Get-Content -LiteralPath (Join-Path $context.ProjectRoot 'self-hosted-server\package.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-GMTrue ($serverPackage.scripts.check -notmatch '\.\./remote-control-web') 'standalone server check must not depend on a sibling website absent from server bundle'
    foreach ($name in @('Get-GameMaintenancePayloadFiles','Get-PayloadZipExcludes','New-FilteredZip','Assert-ZipContains','Assert-ZipExcludes','Wait-HiddenProcess')) {
        $function = $ast.FindAll({param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst]}, $false) | Where-Object Name -eq $name
        Assert-GMEqual @($function).Count 1 "pure package function exists: $name"
        # Only literal function definitions are evaluated, never the release body.
        . ([ScriptBlock]::Create($function.Extent.Text))
    }
    $required = @(Get-GameMaintenancePayloadFiles)
    Assert-GMTrue ($required -contains 'FreshRunState.ahk') 'fresh state reset module must be required in release payload'
    Assert-GMTrue ($required -contains 'FreshLaunchIntent.ahk') 'fresh intent module must be required in release payload'
    Assert-GMTrue ($required -contains 'FreshMaintenanceState.ahk') 'fresh maintenance history module must be required in release payload'
    foreach ($name in @('GameMaintenance.ahk','GameMaintenancePolicy.ahk','GameMaintenanceHost.ahk','GameStableLaunch.ahk','GameUpdateAdapters.ahk','GameUpdateOcrPolicy.ahk','GameAccountLogin.ahk','GameAccountLoginRuntime.ahk','GameMaintenanceWorker.exe','GameMaintenanceWorker.ps1','GameMaintenanceNotice.ps1','GameInstallDiscovery.ps1','RemoteUpdateRestart.ahk','RemoteRestartDrain.ahk','開啟LRMC.ahk')) {
        Assert-GMTrue ($required -contains $name) "required new payload file: $name"
        Assert-GMTrue (Test-Path -LiteralPath (Join-Path $context.ProjectRoot "payload\$name")) "source exists: $name"
    }
    $source = Join-Path $context.RunRoot 'payload'
    $archive = Join-Path $context.RunRoot 'payload-test.zip'
    # 舊安裝或本機開發資料可能仍留著管理器；即使檔案存在，新包也不可帶入。
    $forbidden = @('config/game-maintenance/state.ini','config/credential.dat','docs/plan.md','fixtures/notice.json',
        '聲骸合成.ahk','CompletionSynthesis.ahk','CompletionSynthesisRuntime.ahk','SynthesisCompletionChild.ahk',
        'SynthesisCountPolicy.ahk','SynthesisMenuRecovery.ahk','SynthesisMenuRuntime.ahk',
        '自動開啟OKWW.ahk','OkwwInstalledLaunch.ahk','OkwwOcrTextMatchers.ahk',
        'tests/example.ahk','test/example.js','測試/fixture.ps1','.superpowers/ledger.md','.dev-runtime/private.log',
        'node_modules/module/index.js','log/old.log','.env','.env.local','temp-capture.png','temp.tmp','run.partial','staging.new')
    foreach ($name in ($required + $forbidden + @('RuntimeFilePaths.ahk','icon_main.png','plugin/license.txt'))) {
        $destination = Join-Path $source $name
        [IO.Directory]::CreateDirectory((Split-Path $destination -Parent)) | Out-Null
        [IO.File]::WriteAllText($destination, 'test fixture only')
    }
    $excludes = @(Get-PayloadZipExcludes)
    New-FilteredZip $source $archive $excludes
    Assert-ZipContains $archive ($required + @('RuntimeFilePaths.ahk','icon_main.png','plugin/license.txt'))
    Assert-ZipExcludes $archive $forbidden
    $updateAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $context.ProjectRoot 'self-hosted-server/Update-Server.ps1'),[ref]$null,[ref]$null)
    $expandFunction=$updateAst.Find({param($item)
        $item -is [Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -eq 'Expand-VerifiedBundle'
    },$true)
    . ([ScriptBlock]::Create($expandFunction.Extent.Text))
    foreach($entryName in @('secrets/cloudflared-token','Secrets/nested/token','./secrets/token','secrets','.env')) {
        $badArchive=Join-Path $context.RunRoot ('bad-server-'+[guid]::NewGuid().ToString('N')+'.zip')
        $zip=[IO.Compression.ZipFile]::Open($badArchive,[IO.Compression.ZipArchiveMode]::Create)
        try {
            $entry=$zip.CreateEntry($entryName)
            $writer=[IO.StreamWriter]::new($entry.Open())
            try {$writer.Write('inert fixture only')} finally {$writer.Dispose()}
        } finally {$zip.Dispose()}
        $extractDestination=Join-Path $context.RunRoot ('rejected-'+[guid]::NewGuid().ToString('N'))
        $rejected=$false
        try {Expand-VerifiedBundle $badArchive $extractDestination} catch {$rejected=$true}
        Assert-GMTrue $rejected "bundle extractor rejects local secret entry: $entryName"
        Assert-GMTrue (-not (Test-Path -LiteralPath $extractDestination)) 'reject entire archive before extracting anything'
    }
    # Run the real server-package call against a fake checkout. Git/Docker
    # exclusions alone must not allow the named tunnel credential into a ZIP.
    $serverFixture=Join-Path $context.RunRoot 'server-package'
    foreach($name in @('package.json','public/index.html','.env.example','.env','secrets/cloudflared-token','secrets/nested/another-token')) {
        $destination=Join-Path $serverFixture ('self-hosted-server/'+$name)
        [IO.Directory]::CreateDirectory((Split-Path $destination -Parent)) | Out-Null
        [IO.File]::WriteAllText($destination,'inert fixture, not a real credential')
    }
    $serverZipCall=$ast.FindAll({param($item)
        $item -is [Management.Automation.Language.CommandAst] -and
        $item.GetCommandName() -eq 'New-FilteredZip' -and
        $item.CommandElements[1].Value -eq 'self-hosted-server'
    },$true)
    Assert-GMEqual @($serverZipCall).Count 1 'one actual server package call'
    Push-Location -LiteralPath $serverFixture
    try {
        & ([ScriptBlock]::Create($serverZipCall[0].Extent.Text))
        Assert-ZipContains 'self-hosted-server.zip' @('package.json','public/index.html','.env.example')
        Assert-ZipExcludes 'self-hosted-server.zip' @('.env','secrets/*')
        $accepted=Join-Path $context.RunRoot 'accepted-server'
        Expand-VerifiedBundle (Join-Path $serverFixture 'self-hosted-server.zip') $accepted
        Assert-GMTrue (Test-Path -LiteralPath (Join-Path $accepted 'public/index.html')) 'safe bundle still extracts'
    } finally {Pop-Location}
    # Invoking the packager from another directory must still use its PowerShell
    # project location, not the process-global .NET current directory.
    $otherCwd=Join-Path $context.RunRoot 'other-process-cwd'
    [IO.Directory]::CreateDirectory((Join-Path $otherCwd 'payload'))|Out-Null
    [IO.File]::WriteAllText((Join-Path $otherCwd 'payload/wrong.txt'),'unrelated directory')
    $oldProcessCwd=[Environment]::CurrentDirectory
    Push-Location -LiteralPath $context.RunRoot
    try {
        [Environment]::CurrentDirectory=$otherCwd
        New-FilteredZip 'payload' 'relative-payload.zip' $excludes
        Assert-GMTrue (Test-Path -LiteralPath (Join-Path $context.RunRoot 'relative-payload.zip')) 'package output must stay in the selected project location'
        Assert-ZipContains (Join-Path $context.RunRoot 'relative-payload.zip') $required
    } finally { [Environment]::CurrentDirectory=$oldProcessCwd; Pop-Location }
    # A nonzero native process result must never become an empty/success exit code on PS 5.1.
    $process = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') `
        -ArgumentList '-NoProfile -Command "Start-Sleep -Milliseconds 200; exit 7"' -PassThru -WindowStyle Hidden
    try { Assert-GMEqual (Wait-HiddenProcess $process 'fixture exit code' 5) 7 'hidden process exact exit code' }
    finally { $process.Dispose() }
    $ahkExit = Join-Path $context.RunRoot 'fast-exit.ahk'
    [IO.File]::WriteAllText($ahkExit,"#Requires AutoHotkey v2.0`nExitApp(7)",[Text.UTF8Encoding]::new($true))
    $process = Start-Process -FilePath (Join-Path $context.ProjectRoot 'AutoHotkey64.exe') `
        -ArgumentList ('/ErrorStdOut "' + $ahkExit + '"') -PassThru -WindowStyle Hidden
    try { Assert-GMEqual (Wait-HiddenProcess $process 'AHK exit fixture' 5) 7 'fast GUI-subsystem exact exit code' }
    finally { $process.Dispose() }
    Write-Output 'PASS: payload content/exclusion policy, release-script parsing, hidden process exit code'
} finally { Complete-ProjectDevelopmentPaths -Context $context }
