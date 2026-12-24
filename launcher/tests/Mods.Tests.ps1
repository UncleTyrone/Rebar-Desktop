# tests/Mods.Tests.ps1: the native mod library (lib\Mods.ps1) against temp folders only.

$root = New-TempDir "mods lib"
$exeDir = [IO.Path]::Combine($root, "build", "bin")
$localApp = [IO.Path]::Combine($root, "local")
$prevModsRoot = $env:REBAR_MODS_ROOT
$env:REBAR_MODS_ROOT = [IO.Path]::Combine($root, "Rebar", "mods")
[void][IO.Directory]::CreateDirectory($exeDir)
$exe = [IO.Path]::Combine($exeDir, "rebar.exe")
[IO.File]::WriteAllText($exe, "x")

# ---- the folders, in rebar.exe's order
$folders = @(Get-ModFolders $exe $localApp)
Assert-equal 2 $folders.Count "two folders: Rebar\mods, then the build folder beside the exe"
Assert-equal ([IO.Path]::GetFullPath($env:REBAR_MODS_ROOT).TrimEnd('\')) $folders[0].Path "first: Rebar\mods"
Assert-equal ([IO.Path]::GetFullPath($exeDir).TrimEnd('\')) $folders[1].Path "second: the build folder beside rebar.exe"
Assert-True (-not $folders[0].Exists) "Rebar\mods is not created yet"
Assert-True $folders[1].Exists "the build folder is already there"
Assert-equal 0 @(Get-ModEntries $folders).Count "nothing to list"
Assert-equal "No mods installed." (Get-ModsSummary @() $false) "the summary says so"
Assert-equal 1 @(Get-ModFolders "" $localApp).Count "with no exe only Rebar\mods is known"

# ---- entries
$second = $folders[1].Path; $third = $folders[0].Path
[void][IO.Directory]::CreateDirectory($second); [void][IO.Directory]::CreateDirectory($third)
[IO.File]::WriteAllText([IO.Path]::Combine($second, "alpha.dll"), "aaaa")
[IO.File]::WriteAllText([IO.Path]::Combine($second, "SDL3.dll"), "sdl")
[IO.File]::WriteAllText([IO.Path]::Combine($second, "beta.asi.off"), "bb")
[IO.File]::WriteAllText([IO.Path]::Combine($second, "readme.txt"), "not a mod")
[IO.File]::WriteAllText([IO.Path]::Combine($second, "notes.dll.bak"), "not a mod")
[IO.File]::WriteAllText([IO.Path]::Combine($third, "alpha.dll"), "same name, later folder")
[IO.File]::WriteAllText([IO.Path]::Combine($third, "gamma.ASI"), "g")
$folders = @(Get-ModFolders $exe $localApp)
$entries = @(Get-ModEntries $folders)
Assert-equal 4 $entries.Count "four mod files (txt, .bak and the runtime SDL3.dll are not mods)"
$alpha2 = @($entries | Where-Object { $_.Name -eq "alpha.dll" })
Assert-equal 2 $alpha2.Count "alpha.dll is in two folders"
Assert-True (-not $alpha2[0].Shadowed -and $alpha2[1].Shadowed) "the later copy is hidden by the earlier one"
$beta = @($entries | Where-Object { $_.Name -eq "beta.asi" })[0]
Assert-True (-not $beta.Enabled -and $beta.Kind -eq "asi") "beta.asi.off is a parked asi"
Assert-equal 2 $beta.Size "size is the file's"
$gamma = @($entries | Where-Object { $_.Name -ieq "gamma.asi" })[0]
Assert-True ($gamma.Enabled -and $gamma.Kind -eq "asi") "an upper-case extension counts"
Assert-equal "4 installed: 2 active, 1 disabled, 1 shadowed." (Get-ModsSummary $entries $false) "the summary counts what loads"
Assert-True ((Get-ModsSummary $entries $true) -match 'All mods are currently disabled') "and says when mods are disabled"

# ---- turning one off and on
$alpha = @($entries | Where-Object { $_.Name -eq "alpha.dll" -and -not $_.Shadowed })[0]
$off = Set-ModEnabled $folders $alpha.Path $false
Assert-equal ($alpha.Path + ".off") $off "turning off parks it as .off"
Assert-True ([IO.File]::Exists($off) -and -not [IO.File]::Exists($alpha.Path)) "the file was renamed, not copied or deleted"
$after = @(Get-ModEntries $folders | Where-Object { $_.Name -eq "alpha.dll" })
Assert-True (@($after | Where-Object { -not $_.Enabled }).Count -eq 1 -and @($after | Where-Object { $_.Enabled -and -not $_.Shadowed }).Count -eq 1) "the later alpha.dll now loads in its place"
$on = Set-ModEnabled $folders $off $true
Assert-equal $alpha.Path $on "turning on takes the .off away"
Assert-equal $on (Set-ModEnabled $folders $on $true) "turning on what is on changes nothing"

# a name that is taken is refused
[IO.File]::WriteAllText([IO.Path]::Combine($second, "alpha.dll.off"), "stale copy")
$threw = $false
try { [void](Set-ModEnabled $folders ([IO.Path]::Combine($second, "alpha.dll")) $false) } catch { $threw = $_.Exception.Message -match 'already exists' }
Assert-True $threw "parking onto an existing .off is refused with the reason"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($second, "alpha.dll"))) "and nothing was renamed"

# only files from a fresh scan are renamed
$outside = [IO.Path]::Combine($root, "outside.dll")
[IO.File]::WriteAllText($outside, "z")
$threw = $false
try { [void](Set-ModEnabled $folders $outside $false) } catch { $threw = $_.Exception.Message -match 'not in a mods folder' }
Assert-True ($threw -and [IO.File]::Exists($outside)) "a file outside the mods folders is refused"
$threw = $false
try { [void](Set-ModEnabled $folders ([IO.Path]::Combine($second, "readme.txt")) $false) } catch { $threw = $true }
Assert-True ($threw -and [IO.File]::Exists([IO.Path]::Combine($second, "readme.txt"))) "a file that is not a mod is refused"

Assert-equal "900 B" (Format-ModSize 900) "sizes: bytes"
Assert-equal "2 KB" (Format-ModSize 2048) "sizes: KB"
Assert-equal "1.5 MB" (Format-ModSize (1.5MB)) "sizes: MB"
if ($null -eq $prevModsRoot -or [string]$prevModsRoot -eq "") { Remove-Item Env:REBAR_MODS_ROOT -ErrorAction SilentlyContinue }
else { $env:REBAR_MODS_ROOT = $prevModsRoot }
