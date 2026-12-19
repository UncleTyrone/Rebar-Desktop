# tests/Core.Tests.ps1: folders, paths, exe discovery, the extract-tree AppRoot, switch rows, imports
# and exports. The settings model (profiles, deltas) is in Settings.Tests.ps1, the live parsing of
# larp's files in Reference.Tests.ps1. Works on temp files only.

$fdir = New-TempDir "folders"

# Hermetic for the whole file: the launcher runs as part of a runtime folder of its own (no game-dir.txt), so a
# game-dir.txt left in C:\Rebar by the launcher or a .bat on this machine cannot change the defaults. Restored at the end.
$pkgBin = [IO.Path]::Combine($fdir, "pkg [d]", "bin")
[void][IO.Directory]::CreateDirectory($pkgBin)
[IO.File]::WriteAllBytes([IO.Path]::Combine($pkgBin, "rebar.exe"), [byte[]]@())
$prevLauncherExe = $env:REBAR_LAUNCHER_EXE
$env:REBAR_LAUNCHER_EXE = [IO.Path]::Combine($pkgBin, "rebar.exe")

# ---------------------------------------------------------------- version

Assert-True ((Get-RebarVersion) -match '^\d+\.\d+\.\d+') "the launcher version is a version string"
$repoRoot = Split-Path -Parent $RebarAppRoot
$appCargo = [IO.Path]::Combine($repoRoot, "apps\rebar\Cargo.toml")
$cargo = if ([IO.File]::Exists($appCargo)) { $appCargo } else { [IO.Path]::Combine($repoRoot, "Cargo.toml") }
if ([IO.File]::Exists($cargo)) {
    $cargoVersion = [regex]::Match([IO.File]::ReadAllText($cargo), '(?m)^version\s*=\s*"([^"]+)"').Groups[1].Value
    Assert-Equal $cargoVersion (Get-RebarVersion) "the launcher version matches apps/rebar/Cargo.toml"
}

# EMBED_STAMP is version+packhash; keep -rc.N / -testN, drop only the pack hash (update detect needs the full tag).
Assert-equal "1.3.1-rc.3-test1" (ConvertFrom-RebarVersionStamp "1.3.1-rc.3-test1+deadbeefcafebabe") "stamp keeps test1 and drops the pack hash"
Assert-equal "1.3.1-rc.3" (ConvertFrom-RebarVersionStamp "1.3.1-rc.3+aaaaaaaaaaaaaaaa") "stamp keeps rc.3 for the release line"
Assert-equal "1.3.1-rc.3" (ConvertFrom-RebarVersionStamp "1.3.1-rc.3") "stamp without a hash is kept whole"
Assert-True ($null -eq (ConvertFrom-RebarVersionStamp "not-a-version")) "non-version stamps are refused"

# ---------------------------------------------------------------- folders

$defaults = Get-DefaultFolders
Assert-Equal (Get-FolderKeys) @($defaults.Keys) "default folders have every key"
Assert-True ($defaults.Root -ne "") "the default work folder is set"
Assert-Equal ([IO.Path]::Combine([Environment]::GetFolderPath("Desktop"), "Game Files")) $defaults.GameDir "default game folder is 'Game Files' on the desktop"
Assert-True ($defaults.SourceDir -eq "" -and $defaults.FidelityFxDir -eq "") "source and FSR folders start empty"
Assert-True ($defaults.DataDir -eq [IO.Path]::Combine($defaults.Root, "data") -and $defaults.CacheDir -eq [IO.Path]::Combine($defaults.Root, "cache")) "data and cache follow the work folder, as the larp launchers set them"
Assert-Equal "D:\work" (Format-FolderPath ' "D:\work\" ') "folder paths are trimmed"
Assert-Equal "D:\" (Format-FolderPath "D:\") "a drive root keeps its backslash"
Assert-Equal 0 @(Get-FolderProblems $defaults).Count "default folders are usable"
$badFolders = [ordered]@{ Root = "wl"; GameDir = ""; SourceDir = "rel"; FidelityFxDir = ""; DataDir = "D:\a|b"; CacheDir = "D:\x:y" }
Assert-Equal 5 @(Get-FolderProblems $badFolders).Count "relative, empty and forbidden-character folders are refused; empty optional ones are not"
Assert-False (Test-FullFolderPath "Q:\games`tx\Game Files") "a folder with a tab in it is refused ([IO.Path]::Combine throws on it)"
Assert-False (Test-FullFolderPath "Q:\games$([char]1)") "a folder with any control character is refused"

$root = [IO.Path]::Combine($fdir, "work [a]")
[void][IO.Directory]::CreateDirectory($root)
$fresh = Resolve-FolderDefaults ([ordered]@{ Root = $root; DataDir = ""; CacheDir = "" })
Assert-Equal ([IO.Path]::Combine($root, "cache")) $fresh.CacheDir "a new work folder gets cache"
Assert-Equal ([IO.Path]::Combine($root, "data")) $fresh.DataDir "a new work folder gets data"
Assert-Equal "D:\own cache" (Resolve-FolderDefaults ([ordered]@{ Root = $root; DataDir = "D:\d"; CacheDir = "D:\own cache" })).CacheDir "a set cache folder is kept"

$fpath = [IO.Path]::Combine($fdir, "rebar-folders.json")
$flegacy = [IO.Path]::Combine($fdir, "launcher-folders.json")
$nf = Read-RebarFolders $fpath $flegacy
Assert-True ($nf.Source -eq "defaults" -and $nf.Notes.Count -eq 0 -and $nf.Folders.Root -eq $defaults.Root) "no folders file gives the defaults"
$all = [ordered]@{ Root = $root; GameDir = "Q:\games [x]\Game Files"; SourceDir = "Q:\src\belo-amd"; FidelityFxDir = "Q:\fx"; DataDir = "Q:\data"; CacheDir = "Q:\cache" }
Save-RebarFolders $all $fpath
$rt = Read-RebarFolders $fpath $flegacy
Assert-Equal ($all | ConvertTo-Json) ($rt.Folders | ConvertTo-Json) "folders round trip"
Assert-True ($rt.Source -eq "file" -and $rt.Notes.Count -eq 0) "the folders file is read without notes"
$gameDirFile = [IO.Path]::Combine($root, "game-dir.txt")
Assert-True ([IO.File]::Exists($gameDirFile) -and ([IO.File]::ReadAllLines($gameDirFile) | Select-Object -First 1) -eq "Q:\games [x]\Game Files") "saving the folders writes the game folder to game-dir.txt, which the larp batch files read"
[IO.File]::WriteAllText($fpath, '{ "Root": "relative\\path", "GameDir": "Q:\\g" }')
$half = Read-RebarFolders $fpath
Assert-True ($half.Folders.Root -eq $defaults.Root -and $half.Folders.GameDir -eq "Q:\g" -and $half.Notes.Count -eq 1) "an unusable folder falls back on its own and is reported"
[IO.File]::WriteAllText($fpath, '{ "Root": "Q:\\wl\tx", "GameDir": "Q:\\g\tames" }')
$tabbed = $null
Assert-NoThrow { $script:tabbed = Read-RebarFolders $fpath } "a folders file with a tab in a path is read without throwing"
Assert-True ($null -ne $tabbed -and $tabbed.Folders.Root -eq $defaults.Root -and $tabbed.Notes.Count -eq 2) "and those folders fall back to the defaults, each reported"
[IO.File]::WriteAllText($fpath, "{ not json")
$bf = Read-RebarFolders $fpath
Assert-True ($bf.Folders.Root -eq $defaults.Root -and $bf.Notes.Count -eq 1) "an unreadable folders file gives the defaults and says so"
Remove-Item -LiteralPath $fpath -Force
[IO.File]::WriteAllText($flegacy, ((@{ Root = "$root\"; GameDir = "Q:\old\Game Files" }) | ConvertTo-Json))
$lf = Read-RebarFolders $fpath $flegacy
Assert-Equal "legacy" $lf.Source "launcher-folders.json is read when the new file is missing"
Assert-True ($lf.Folders.Root -eq $root -and $lf.Folders.GameDir -eq "Q:\old\Game Files" -and $lf.Folders.DataDir -eq [IO.Path]::Combine($root, "data")) "an old folders file keeps its folders"

$wp = Get-RebarPaths $all
Assert-True ($wp.BuildsDir -eq "$root\builds" -and $wp.RunsDir -eq "$root\runs" -and $wp.SettingsPath -eq "$root\rebar-launcher-settings.json" -and $wp.LegacySettingsPath -eq "$root\launcher-settings.json") "builds, runs and settings follow the work folder"
Assert-Equal "Q:\games [x]\Game Files\game_scarlett_master.exe" $wp.GameExe "the game exe follows the game folder"
Assert-True ($wp.OwnLock -eq "$root\rebar.lock" -and $wp.BackupsDir -eq "$root\save-backups") "rebar.lock and save-backups sit in the work folder"

$existingGame = [IO.Path]::Combine($fdir, "ExistingGame")
[void][IO.Directory]::CreateDirectory($existingGame)
$fExist = [ordered]@{ Root = $root; GameDir = $existingGame; SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" }
$fMiss = [ordered]@{ Root = $root; GameDir = [IO.Path]::Combine($fdir, "MissingGame"); SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" }
$sDefault = New-RebarSettings
Assert-Equal ([IO.Path]::Combine($existingGame, "logs")) (Get-SuggestedLogsDir $fExist $sDefault) "Get-SuggestedLogsDir suggests <GameDir>\logs when GameDir exists and LogsDir is unset"
Assert-Equal ([IO.Path]::Combine($root, "runs")) (Get-SuggestedLogsDir $fMiss $sDefault) "Get-SuggestedLogsDir falls back to <Root>\runs when GameDir does not exist"
Assert-Equal ([IO.Path]::Combine($root, "runs")) (Get-RunsDir $fExist $sDefault) "Get-RunsDir uses <Root>\runs while LogsDir is unset"
$sCustom = New-RebarSettings
$sCustom.LogsDir = "Q:\custom\logs"
Assert-Equal "Q:\custom\logs" (Get-SuggestedLogsDir $fExist $sCustom) "Get-SuggestedLogsDir respects saved custom LogsDir"
Assert-Equal "Q:\custom\logs" (Get-RunsDir $fExist $sCustom) "Get-RunsDir uses saved custom LogsDir"

# ---------------------------------------------------------------- finding rebar.exe, and the extract tree

$pkg = New-TempDir "pkg [x]"
$pkgBin = [IO.Path]::Combine($pkg, "bin")
[void][IO.Directory]::CreateDirectory($pkgBin)
$pkgExe = [IO.Path]::Combine($pkgBin, "rebar.exe")
[IO.File]::WriteAllText($pkgExe, "x")
$extract = [IO.Path]::Combine($pkg, "launcher")
[void][IO.Directory]::CreateDirectory($extract)
$oldExe = $env:REBAR_LAUNCHER_EXE; $oldBuild = $env:REBAR_BUILD_EXE
try {
    $env:REBAR_LAUNCHER_EXE = ""; $env:REBAR_BUILD_EXE = ""
    Assert-Equal $pkgExe (Resolve-RebarExe $extract) "rebar.exe is found in bin\ of a parent folder of the launcher"
    $besideLauncher = [IO.Path]::Combine($extract, "rebar.exe")
    [IO.File]::WriteAllText($besideLauncher, "x")
    Assert-Equal $besideLauncher (Resolve-RebarExe $extract) "a rebar.exe beside the launcher wins over a parent's"
    Remove-Item -LiteralPath $besideLauncher -Force
    $other = [IO.Path]::Combine($fdir, "other-rebar.exe")
    [IO.File]::WriteAllText($other, "x")
    Assert-Equal $other (Resolve-RebarExe $extract $other) "-RebarExe wins"
    $env:REBAR_LAUNCHER_EXE = $other
    Assert-Equal $other (Resolve-RebarExe $extract) "REBAR_LAUNCHER_EXE (set by the process that started the launcher) is used"
    Assert-Equal $pkgExe (Resolve-RebarExe $extract $pkgExe) "an explicit -RebarExe is preferred over REBAR_LAUNCHER_EXE"
    $env:REBAR_LAUNCHER_EXE = [IO.Path]::Combine($fdir, "gone.exe")
    Assert-Equal $pkgExe (Resolve-RebarExe $extract) "a REBAR_LAUNCHER_EXE that does not exist is ignored"
    $lonely = New-TempDir "lonely"
    $env:REBAR_LAUNCHER_EXE = ""
    Assert-Equal "" (Resolve-RebarExe ([IO.Path]::Combine($lonely, "a", "b"))) "no rebar.exe anywhere gives an empty path"
} finally {
    $env:REBAR_LAUNCHER_EXE = $oldExe; $env:REBAR_BUILD_EXE = $oldBuild
}
Assert-Equal $pkg (Get-PackageRootForExe $pkgExe) "the package root is the folder above bin\"
Assert-Equal "" (Get-PackageRootForExe ([IO.Path]::Combine($pkg, "rebar.exe"))) "a rebar.exe not in a bin\ folder has no package root"

$oldHome = $env:REBAR_LAUNCHER_HOME; $oldEmb = $env:REBAR_EMBEDDED_LAUNCHER
try {
    $env:REBAR_LAUNCHER_HOME = [IO.Path]::Combine($fdir, "home")
    $env:REBAR_EMBEDDED_LAUNCHER = ""
    $treeRoot = [IO.Path]::Combine($env:REBAR_LAUNCHER_HOME, "launcher")
    Assert-True (Test-EmbeddedLauncherAppRoot $treeRoot) "the extract tree (<home>\launcher) is recognised"
    Assert-False (Test-EmbeddedLauncherAppRoot $extract) "a launcher folder elsewhere is not the extract tree"
    Assert-Equal ([IO.Path]::Combine($env:REBAR_LAUNCHER_HOME, "rebar-folders.json")) (Get-DefaultFoldersConfigPath $treeRoot) "the folders file of the extract tree lives outside it (the tree is rewritten on every rebuild)"
    Assert-Equal ([IO.Path]::Combine($extract, "rebar-folders.json")) (Get-DefaultFoldersConfigPath $extract) "a launcher run from a normal folder keeps its folders file beside it"
    $env:REBAR_EMBEDDED_LAUNCHER = "1"
    Assert-True (Test-EmbeddedLauncherAppRoot $extract) "REBAR_EMBEDDED_LAUNCHER=1 marks any folder as the extract tree"
} finally {
    $env:REBAR_LAUNCHER_HOME = $oldHome; $env:REBAR_EMBEDDED_LAUNCHER = $oldEmb
}

# the folders default to the package the exe is in, and the game folder to its game-dir.txt
$pkgGame = [IO.Path]::Combine($fdir, "chosen game")
[IO.File]::WriteAllText([IO.Path]::Combine($pkg, "game-dir.txt"), "$pkgGame`r`n")
try {
    $env:REBAR_LAUNCHER_EXE = $pkgExe
    $df = Get-DefaultFolders
    Assert-Equal $pkg $df.Root "with rebar.exe in <package>\bin the work folder is the package"
    Assert-Equal $pkgGame $df.GameDir "the game folder is the one game-dir.txt (1-Select-Game-Folder.bat) recorded"
} finally { $env:REBAR_LAUNCHER_EXE = $oldExe }

# ---------------------------------------------------------------- switch rows

$rows = ConvertTo-SwitchRows ([ordered]@{ REBAR_A = "1"; REBAR_B = "2" })
Assert-Equal 2 @($rows).Count "a table becomes two switch rows"
Assert-Equal "REBAR_B" $rows[1].Name "rows keep the table's order"
Assert-Equal "2" (New-SwitchRow "REBAR_B" "2").Value "a row carries its value"

# ---------------------------------------------------------------- settings.txt import, exports, tool command line

$impPath = [IO.Path]::Combine($fdir, "rebar-settings-import.txt")
[IO.File]::WriteAllText($impPath, "# comment`r`nREBAR_AMBIENT=0.4`r`n--set REBAR_PANEL=1`r`n")
$imported = @(Import-SettingsTxt $impPath)
Assert-Equal 2 $imported.Count "settings.txt import finds two rows"
Assert-Equal "0.4" ($imported | Where-Object { $_.Name -eq "REBAR_AMBIENT" }).Value "a value from settings.txt"

Assert-True ((Get-ToolCommandLine "Q:\b\rebar.exe" "zip-logs" "") -match 'zip-logs') "the tool command line names the command"
Assert-True ((Get-ToolCommandLine "Q:\b\rebar.exe" "nv-profile" "--mb 2048") -match 'nv-profile --mb 2048') "and carries its arguments"
$cap = Invoke-RebarToolCapture ([IO.Path]::Combine($env:SystemRoot, "System32\cmd.exe")) "/c echo rebar-capture-ok" "" 8000
Assert-True ((-not $cap.TimedOut) -and $cap.ExitCode -eq 0 -and $cap.StdOut -match "rebar-capture-ok") "tool capture reads a child process without hanging"
Assert-Equal '""' (Format-PlayArg "") "an empty argument is quoted"
Assert-Equal 'a"b' ((Format-PlayArg 'a"b') -replace '^"|"$', '' -replace '\\"', '"') "an argument with a quote is quoted and escaped"

$env:REBAR_LAUNCHER_EXE = $prevLauncherExe
