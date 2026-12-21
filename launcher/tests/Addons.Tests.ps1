# tests/Addons.Tests.ps1: the frame generation add-ons (lib/Addons.ps1): what OptiScaler.ini says and
# which route that is, the lines the guide gives for rebar written into an ini (kept as it was the
# first time), an install that cannot go ahead, removal by the launcher's own record, and that a file
# is never taken for a tool by its name. Temp folders with made-up files only; no real DLL is used.

$dir = New-TempDir "addons [a]"
$exeDir = [IO.Path]::Combine($dir, "bin")
[void][IO.Directory]::CreateDirectory($exeDir)

# ---------------------------------------------------------------- OptiScaler.ini

$ini = Read-OptiScalerIniText "[FrameGen]`r`nEnabled = true`r`nFGInput = DLSSG`r`n; FGOutput = fsrfg`r`nFGOutput = xefg`r`n[XeFG]`r`nInterpolationCount = 2`r`n[DLSS]`r`nRenderPresetOverride = true`r`n"
Assert-True ($ini.Enabled -eq "true" -and $ini.Input -eq "dlssg" -and $ini.Output -eq "xefg") "OptiScaler.ini is read without regard to case, comments skipped"
Assert-Equal "2" $ini.Interpolation "with XeFG's interpolation count"
Assert-True $ini.PresetOverride "and a forced DLSS preset"
Assert-Equal "streamline" (Get-OptiScalerRoute $ini) "FGInput=dlssg answers for DLSS-G: the Streamline route"
Assert-Equal "streamline" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=nukems`nFGOutput=xefg")) "and so does nukems"
Assert-Equal "own" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=fsrfg`nFGOutput=xefg")) "another input is OptiScaler's own frame generation"
Assert-Equal "off" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=dlssg`nFGOutput=nofg")) "nofg is off"
Assert-Equal "off" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nEnabled=false`nFGInput=dlssg`nFGOutput=xefg")) "Enabled=false is off"
Assert-Equal "off" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=auto`nFGOutput=xefg")) "auto is not set"
Assert-Equal "off" (Get-OptiScalerRoute $null) "no ini is off"

# ---------------------------------------------------------------- setting a key

$t = Set-IniKeyText "[a]`r`nx = 1`r`n`r`n[B]`r`ny = 2 `r`n" "b" "Y" "3"
Assert-Equal "[a]`r`nx = 1`r`n`r`n[B]`r`nY = 3`r`n" $t "a key is replaced in its section, section and key without regard to case, CRLF kept"
$t = Set-IniKeyText "[a]`nx = 1`n; note`n[c]`nz = 0`n" "a" "w" "5"
Assert-Equal "[a]`nx = 1`nw = 5`n; note`n[c]`nz = 0`n" $t "a new key goes after the section's last entry (LF kept)"
$t = Set-IniKeyText "[a]`nx = 1`n" "XeFG" "InterpolationCount" "1"
Assert-Equal "[a]`nx = 1`n`n[XeFG]`nInterpolationCount = 1`n" $t "a missing section is added at the end"
Assert-Equal "[s]`nk = v`n" (Set-IniKeyText "" "s" "k" "v") "an empty file gets the section"
$t = Set-IniKeyText "[a]`nx = 1`n[b]`nx = 9`n" "a" "x" "2"
Assert-Equal "[a]`nx = 2`n[b]`nx = 9`n" $t "the same key in another section stays"

# ---------------------------------------------------------------- the guide's lines

$lines = @(Get-OptiScalerRebarLines 3 | ForEach-Object { "[$($_[0])] $($_[1])=$($_[2])" })
Assert-Equal "[Upscalers] Dx12Upscaler=dlss,[FrameGen] Enabled=true,[FrameGen] FGInput=dlssg,[FrameGen] FGOutput=dlssg,[DLSSG] InterpolationCount=2,[DLSS] RenderPresetOverride=auto" ($lines -join ",") "3x is the DLSS-G output's interpolation count 2, with the guide's other lines"
Assert-Equal "1" (@(Get-OptiScalerRebarLines 1)[4][2]) "below 2x is 2x"
Assert-Equal "5" (@(Get-OptiScalerRebarLines 9)[4][2]) "above 6x is 6x"
Assert-Equal 0 @(Get-OptiScalerRebarLines 4 | Where-Object { $_[1] -eq "FGNvngxReplacement" }).Count "up to 4x leaves the Nvngx replacement alone"
Assert-Equal "Arturs" (@(Get-OptiScalerRebarLines 6 | Where-Object { $_[1] -eq "FGNvngxReplacement" })[0][2]) "5x and 6x ask for the DLSS Enabler provider"
$noteDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-opti-note-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($noteDir)
Assert-True ((Get-OptiScalerMultiplierNote 5 $noteDir) -match "dlss-enabler-headless.dll" -and (Get-OptiScalerMultiplierNote 5 $noteDir) -match "streamline") "5x names what is missing"
Assert-False ((Get-OptiScalerMultiplierNote 2 $noteDir) -match "dlss-enabler") "2x does not ask for DLSS Enabler"
[void][IO.Directory]::CreateDirectory((Join-Path $noteDir "streamline")); [IO.File]::WriteAllText((Join-Path $noteDir "dlss-enabler-headless.dll"), "x")
Assert-Equal "" (Get-OptiScalerMultiplierNote 6 $noteDir) "with both there is nothing to say"
Remove-Item -LiteralPath $noteDir -Recurse -Force
Assert-Equal "5" (Read-OptiScalerIniText "[FrameGen]`nFGOutput=dlssg`n[DLSSG]`nInterpolationCount=5").Interpolation "the DLSS-G output's interpolation count is read"
$iniPath = [IO.Path]::Combine($exeDir, "OptiScaler.ini")
[IO.File]::WriteAllText($iniPath, "; made-up pack file`r`n[DLSS]`r`nRenderPresetOverride = true`r`nRenderPresetForAll = 1`r`n[Menu]`r`nScale = 1.0`r`n")
$new = Set-OptiScalerForRebar $iniPath 2
$back = Read-OptiScalerIniText ([IO.File]::ReadAllText($iniPath))
Assert-True ($back.Input -eq "dlssg" -and $back.Output -eq "dlssg" -and $back.Enabled -eq "true" -and $back.Interpolation -eq "1" -and $back.Upscaler -eq "dlss") "the ini is set up for rebar"
Assert-False $back.PresetOverride "the forced DLSS preset is back to auto"
Assert-True ($new -match '(?m)^Scale = 1\.0' -and $new -match '; made-up pack file') "every other line stays"
Assert-True ([IO.File]::ReadAllText("$iniPath.before-rebar") -match 'RenderPresetOverride = true') "the file as it was is kept beside it"
[void](Set-OptiScalerForRebar $iniPath 4)
Assert-True ([IO.File]::ReadAllText("$iniPath.before-rebar") -match 'RenderPresetOverride = true') "a second set-up keeps the first copy"
Assert-Equal "3" (Read-OptiScalerIniText ([IO.File]::ReadAllText($iniPath))).Interpolation "and changes the multiplier"

# ---------------------------------------------------------------- finding, installing, removing

$fake = [IO.Path]::Combine($exeDir, "dxgi.dll")
[IO.File]::WriteAllBytes($fake, [byte[]](0x4D, 0x5A, 0, 0))
Assert-Equal "" (Get-AddonTool $fake) "a file named dxgi.dll is not OptiScaler by its name"
Assert-Equal "" (Get-AddonTool ([IO.Path]::Combine($exeDir, "missing.dll"))) "nor is a file that is not there"
$found = Find-FrameGenAddons $exeDir ([IO.Path]::Combine($dir, "home"))
Assert-True ($found.OptiScaler -eq "" -and $found.Mfg -eq "") "no tool is found in a folder of made-up files"
Assert-Equal 1 @($found.Other).Count "the dxgi.dll is named as another mod's proxy"
$text = Get-FrameGenAddonsText $found
Assert-True ($text.OptiScaler -match '^Not installed' -and $text.Other -match 'dxgi\.dll') "and the panel says so"
Assert-Equal "" (Find-FrameGenAddons "" "").ExeDir "no rebar.exe: nothing is looked for"

$r = Install-OptiScaler ([IO.Path]::Combine($dir, "nothing here")) $exeDir
Assert-True (-not $r.Ok -and $r.Message -match 'No OptiScaler\.dll') "a folder without OptiScaler is refused"
$sevenZip = [IO.Path]::Combine($dir, "OptiScaler_0.9.5.7z")
[IO.File]::WriteAllBytes($sevenZip, [byte[]](0x37, 0x7A))
$r = Install-OptiScaler $sevenZip $exeDir
Assert-True (-not $r.Ok -and $r.Message -match '7-Zip') "a .7z is refused with what to do"
Assert-True (-not (Install-OptiScaler $dir "").Ok) "no rebar.exe folder is refused"
Assert-Equal "" (Find-OptiScalerSource $dir) "a folder with no OptiScaler.dll gives no source"

[IO.File]::WriteAllText([IO.Path]::Combine($exeDir, "libxess_fg.dll"), "x")
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($exeDir, "D3D12_Optiscaler"))
[IO.File]::WriteAllText([IO.Path]::Combine($exeDir, "kept.txt"), "x")
[IO.File]::WriteAllLines([IO.Path]::Combine($exeDir, (Get-OptiScalerRecordName)), [string[]]@("libxess_fg.dll", "D3D12_Optiscaler\", "dxgi.dll", "gone-already.dll"))
$gone = @(Remove-OptiScaler $exeDir)
Assert-Equal "libxess_fg.dll,D3D12_Optiscaler\" ($gone -join ",") "Remove takes out what the launcher recorded, files and folders"
Assert-True ([IO.File]::Exists($fake)) "but never a proxy that is not OptiScaler, even when recorded"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($exeDir, "kept.txt"))) "and nothing it did not put there"
Assert-False ([IO.File]::Exists([IO.Path]::Combine($exeDir, (Get-OptiScalerRecordName)))) "the record goes with them"
Assert-Equal 0 @(Remove-MfgUnlocker $exeDir ([IO.Path]::Combine($dir, "home"))).Count "no MFG Unlocker: nothing is removed"
$dirs = @(Get-MfgUnlockerDirs $exeDir "C:\home")
Assert-Equal @($exeDir, [IO.Path]::Combine($exeDir, "mfg"), [IO.Path]::Combine($dir, "mfg"), "C:\home\mfg", "C:\home\mfg-unlocker") $dirs "MFG Unlocker is looked for where rebar.exe looks"
Assert-True (@(Get-OptiScalerNames) -contains "dxgi.dll" -and @(Get-OptiScalerNames).Count -eq 9) "OptiScaler's nine proxy names, as rebar.exe has them"
