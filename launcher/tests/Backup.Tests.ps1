# tests/Backup.Tests.ps1: the save backup before each launch: copy and manifest, the unchanged
# skip, changes detected, pruning (exactly N kept, nothing else touched), failure cleanup and the
# launch step. Temp folders only.

$dir = New-TempDir "backup [b]"
$saves = [IO.Path]::Combine($dir, "data\0000ABCD\saves")
$backups = [IO.Path]::Combine($dir, "work\save-backups")
$slot = [IO.Path]::Combine($saves, "0009000000000001\00000000-0000-0000-0000-00000000abcd\SARC_A")
[void][IO.Directory]::CreateDirectory($slot)
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($saves, "empty [e]"))
[IO.File]::WriteAllText([IO.Path]::Combine($slot, "data.bin"), "save one")
[IO.File]::WriteAllText([IO.Path]::Combine($saves, "top.txt"), "top")
$t0 = Get-Date -Year 2026 -Month 1 -Day 2 -Hour 3 -Minute 4 -Second 5
function Get-BackupNames { @(Get-SaveBackups $backups | ForEach-Object { $_.Name }) }

# ---------------------------------------------------------------- nothing to back up

$none = Backup-Saves -SavesDir ([IO.Path]::Combine($dir, "no such saves")) -BackupsDir $backups
Assert-True ($none.Status -eq "no saves" -and $none.Folder -eq "") "no saves folder: nothing to back up, not an error"
Assert-Equal "no saves" (Backup-Saves -SavesDir "" -BackupsDir $backups).Status "an unknown saves folder (no title id): nothing to back up"
Assert-False ([IO.Directory]::Exists($backups)) "and no backups folder is made"

# ---------------------------------------------------------------- copy and manifest

$first = Backup-Saves -SavesDir $saves -BackupsDir $backups -Keep 10 -RunName "20260102-030405-play" -Now $t0
Assert-True ($first.Status -eq "copied" -and $first.Folder -eq "20260102-030405") "the backup is named by its time ($($first.Status) $($first.Folder))"
$b1 = [IO.Path]::Combine($backups, "20260102-030405")
Assert-Equal "save one" ([IO.File]::ReadAllText([IO.Path]::Combine($b1, "0009000000000001\00000000-0000-0000-0000-00000000abcd\SARC_A\data.bin"))) "the whole tree is copied"
Assert-True ([IO.Directory]::Exists([IO.Path]::Combine($b1, "empty [e]"))) "empty folders too"
$manifest = Read-JsonFile ([IO.Path]::Combine($b1, "manifest.json"))
Assert-Equal "20260102-030405-play" $manifest.run "the manifest names the run"
$entries = @($manifest.files | Sort-Object path)
Assert-Equal 2 $entries.Count "the manifest lists every file"
$top = $entries | Where-Object { $_.path -eq "top.txt" }
Assert-True ($null -ne $top -and $top.size -eq 3 -and $top.sha256 -eq (Get-FileSha256 ([IO.Path]::Combine($saves, "top.txt")))) "with its relative path, size and SHA-256"
Assert-True (@($entries | Where-Object { $_.path -eq "0009000000000001\00000000-0000-0000-0000-00000000abcd\SARC_A\data.bin" }).Count -eq 1) "paths are relative to the saves folder"

# ---------------------------------------------------------------- unchanged, and changes

$same = Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddMinutes(5)
Assert-True ($same.Status -eq "unchanged" -and $same.Folder -eq "20260102-030405" -and $same.Message -eq "saves unchanged since 20260102-030405") "identical saves are not copied again ($($same.Message))"
Assert-Equal @("20260102-030405") (Get-BackupNames) "and no new folder appears"

[IO.File]::WriteAllText([IO.Path]::Combine($slot, "data.bin"), "save two")   # same size, other bytes
$changed = Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddMinutes(10)
Assert-True ($changed.Status -eq "copied" -and $changed.Folder -eq "20260102-031405") "a changed file (same size) is a change"
[IO.File]::WriteAllText([IO.Path]::Combine($saves, "new.txt"), "n")
Assert-Equal "copied" (Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddMinutes(20)).Status "an added file is a change"
[IO.File]::Move([IO.Path]::Combine($saves, "new.txt"), [IO.Path]::Combine($saves, "renamed.txt"))
Assert-Equal "copied" (Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddMinutes(30)).Status "a renamed file is a change"
[IO.File]::Delete([IO.Path]::Combine($saves, "renamed.txt"))
$back = Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddMinutes(30)
Assert-Equal "20260102-033405-2" $back.Folder "a removed file is a change; two backups in one second get -2"
Assert-Equal "20260102-033405-2" (Get-BackupNames)[0] "and -2 counts as the newer one"

# ---------------------------------------------------------------- pruning

$foreign = @("notes", "20260101-000000", "2026-01-01 copy", "20260101-000001-x")
foreach ($f in $foreign) { [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($backups, $f)) }
[IO.File]::WriteAllText([IO.Path]::Combine($backups, "notes\manifest.json"), "{}")   # a manifest, but not a backup's name
[IO.File]::WriteAllText([IO.Path]::Combine($backups, "readme.txt"), "mine")
Assert-Equal 5 (Get-BackupNames).Count "only timestamp folders with a manifest are backups"
for ($i = 1; $i -le 4; $i++) {
    [IO.File]::WriteAllText([IO.Path]::Combine($slot, "data.bin"), "save v$i")
    $last = Backup-Saves -SavesDir $saves -BackupsDir $backups -Keep 3 -Now $t0.AddHours($i)
}
Assert-Equal 3 (Get-BackupNames).Count "pruning keeps exactly the newest 3"
Assert-Equal @("20260102-070405", "20260102-060405", "20260102-050405") (Get-BackupNames) "the newest ones"
Assert-True (@($last.Pruned).Count -ge 1 -and $last.Message.Contains("removed")) "pruning is reported"
foreach ($f in $foreign) { Assert-True ([IO.Directory]::Exists([IO.Path]::Combine($backups, $f))) "pruning never touches '$f'" }
Assert-True ([IO.File]::Exists([IO.Path]::Combine($backups, "readme.txt"))) "nor a file in the backups folder"
Assert-Equal @("20260102-060405", "20260102-050405") @(Remove-OldSaveBackups $backups 1) "Remove-OldSaveBackups deletes the older ones and returns their names"
Assert-Equal @("20260102-070405") (Get-BackupNames) "Keep 1 leaves the newest"
Assert-Throws { Remove-OldSaveBackups $backups 0 } "Keep 0 is refused"

# Unchanged also prunes (after Keep was lowered), and -10 sorts after -9.
foreach ($n in "20260103-000000", "20260103-000000-9", "20260103-000000-10") {
    $d = [IO.Path]::Combine($backups, $n); [void][IO.Directory]::CreateDirectory($d)
    Write-JsonFile ([ordered]@{ run = ""; created = ""; files = @() }) ([IO.Path]::Combine($d, "manifest.json"))
}
Assert-Equal "20260103-000000-10" (Get-BackupNames)[0] "-10 is newer than -9"

# The clock moved back (a PC that boots after Linux reads 5 hours ahead until it is corrected): a
# backup made then has a future name. The backup just made, or the one reported unchanged, is never
# pruned; it counts as one of Keep and the rest are pruned around it.
$clockDir = New-TempDir "backup clock"
$clockSaves = [IO.Path]::Combine($clockDir, "saves")
$clockBackups = [IO.Path]::Combine($clockDir, "save-backups")
$clockSlot = [IO.Path]::Combine($clockSaves, "0009000000000001\SARC_A")
[void][IO.Directory]::CreateDirectory($clockSlot)
$clockFile = [IO.Path]::Combine($clockSlot, "data.bin")
[IO.File]::WriteAllText($clockFile, "state one")
$ahead = Backup-Saves -SavesDir $clockSaves -BackupsDir $clockBackups -Keep 1 -Now (Get-Date -Year 2026 -Month 11 -Day 28 -Hour 15 -Minute 0 -Second 0)
Assert-Equal "20261128-150000" $ahead.Folder "a backup made while the clock reads ahead gets a future name"
[IO.File]::WriteAllText($clockFile, "state two")
$fixed = Backup-Saves -SavesDir $clockSaves -BackupsDir $clockBackups -Keep 1 -Now (Get-Date -Year 2026 -Month 11 -Day 28 -Hour 10 -Minute 30 -Second 0)
$fixedDir = [IO.Path]::Combine($clockBackups, "20261128-103000")
Assert-True ($fixed.Status -eq "copied" -and [IO.Directory]::Exists($fixedDir)) "after the clock is corrected, the new backup is kept with Keep 1 ($($fixed.Status) $($fixed.Folder), pruned $(@($fixed.Pruned) -join ','))"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($fixedDir, "0009000000000001\SARC_A\data.bin")) -and [IO.File]::ReadAllText([IO.Path]::Combine($fixedDir, "0009000000000001\SARC_A\data.bin")) -eq "state two") "and it holds the current saves"
Assert-Equal @("20261128-150000") @($fixed.Pruned) "the future-named one is pruned instead"
Assert-Equal @("20261128-103000") @(Get-SaveBackups $clockBackups | ForEach-Object { $_.Name }) "so the one backup left is the new one"
# With room for more, the future-named one stays and the oldest others go around the protected one.
[IO.File]::WriteAllText($clockFile, "state three")
[void](Backup-Saves -SavesDir $clockSaves -BackupsDir $clockBackups -Keep 3 -Now (Get-Date -Year 2026 -Month 11 -Day 28 -Hour 16 -Minute 0 -Second 0))
[IO.File]::WriteAllText($clockFile, "state four")
$later = Backup-Saves -SavesDir $clockSaves -BackupsDir $clockBackups -Keep 2 -Now (Get-Date -Year 2026 -Month 11 -Day 28 -Hour 10 -Minute 45 -Second 0)
Assert-Equal @("20261128-160000", "20261128-104500") @(Get-SaveBackups $clockBackups | ForEach-Object { $_.Name }) "Keep 2: the newest name plus the one just made"
Assert-Equal @("20261128-103000") @($later.Pruned) "and only the other one is pruned"
Assert-Equal @("20261128-160000") @(Remove-OldSaveBackups $clockBackups 1 "20261128-104500") "Remove-OldSaveBackups -Protect keeps the named backup and prunes the rest"
Assert-Equal @("20261128-104500") @(Get-SaveBackups $clockBackups | ForEach-Object { $_.Name }) "the protected one is the one left"

# ---------------------------------------------------------------- failure cleanup

$before = @([IO.Directory]::GetDirectories($backups)).Count
$busyPath = [IO.Path]::Combine($saves, "zz-busy.bin")
[IO.File]::WriteAllText($busyPath, "being written")
# A save that cannot be opened at all: the backup fails before it makes a folder.
$busy = [IO.File]::Open($busyPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
$failure = ""
try { [void](Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddDays(2)) } catch { $failure = $_.Exception.Message } finally { $busy.Dispose() }
Assert-True ($failure -like "The save backup failed: could not read the saves*") "an unreadable save fails the backup with the reason ($failure)"
Assert-Equal $before @([IO.Directory]::GetDirectories($backups)).Count "and makes no backup folder"
# A file that changes while it is copied (stood in: its copy hashes differently) fails after the
# folder was made and other files were copied: the half-written folder must go.
$failure = ""
& {
    $realHash = ${function:Get-FileSha256}
    function Get-FileSha256([string]$Path, $Cache = $null) {
        if ($Path.StartsWith($backups) -and $Path.EndsWith("zz-busy.bin")) { return ("0" * 64) }
        & $realHash $Path $Cache
    }
    try { [void](Backup-Saves -SavesDir $saves -BackupsDir $backups -Now $t0.AddDays(2)) } catch { $script:failure = $_.Exception.Message }
}
Assert-True ($failure -like "The save backup failed: zz-busy.bin changed while it was copied.*") "a file that changes during the copy fails the backup ($failure)"
Assert-False ([IO.Directory]::Exists([IO.Path]::Combine($backups, "20260104-030405"))) "the half-written backup folder is removed"
Assert-Equal $before @([IO.Directory]::GetDirectories($backups)).Count "nothing else changed in the backups folder"
Assert-Equal "being written" ([IO.File]::ReadAllText($busyPath)) "the saves are untouched"

# ---------------------------------------------------------------- the launch step

$game = [IO.Path]::Combine($dir, "Game Files")
[void][IO.Directory]::CreateDirectory($game)
[IO.File]::WriteAllText([IO.Path]::Combine($game, "MicrosoftGame.config"), "<Game><TitleId>0000ABCD</TitleId></Game>")
$folders = [ordered]@{ Root = [IO.Path]::Combine($dir, "work"); GameDir = $game; SourceDir = ""; FidelityFxDir = ""; DataDir = [IO.Path]::Combine($dir, "data"); CacheDir = [IO.Path]::Combine($dir, "cache") }
$s = New-RebarSettings
$s.BackupOn = $false
$off = Invoke-LaunchBackup $s $folders "r1"
Assert-True ($off.Record -eq "off" -and $off.Note -eq "save backup off") "Save backups off: nothing is copied and result.json says off"
$s.BackupOn = $true; $s.BackupKeep = 50
$on = Invoke-LaunchBackup $s $folders "r2"
Assert-True ($on.Record -match (Get-BackupNamePattern) -and $on.Note.StartsWith("saves backed up to save-backups\")) "a copied backup is recorded by its folder name ($($on.Record))"
Assert-Equal "unchanged" (Invoke-LaunchBackup $s $folders "r3").Record "an unchanged one as 'unchanged'"
$noTitle = [ordered]@{}; foreach ($k in $folders.Keys) { $noTitle[$k] = $folders[$k] }
$noTitle.GameDir = [IO.Path]::Combine($dir, "no game")
Assert-Equal "no saves" (Invoke-LaunchBackup $s $noTitle "r4").Record "no saves (or no title id) as 'no saves'"

# ---------------------------------------------------------------- restore

[IO.File]::WriteAllText([IO.Path]::Combine($slot, "data.bin"), "restore-me")
$restoreSrc = Backup-Saves -SavesDir $saves -BackupsDir $backups -Keep 50 -Now $t0.AddDays(3)
$restoreBackup = [IO.Path]::Combine($backups, $restoreSrc.Folder)
$restoreTarget = [IO.Path]::Combine($dir, "data-restore\0000ABCD\saves")
$msg = Restore-SaveBackup -BackupDir $restoreBackup -SavesDir $restoreTarget
Assert-True ($msg -match '^Restored \d+ file') "restore reports file count"
Assert-equal "restore-me" ([IO.File]::ReadAllText([IO.Path]::Combine($restoreTarget, "0009000000000001\00000000-0000-0000-0000-00000000abcd\SARC_A\data.bin"))) "restore copies save bytes"
Assert-False ([IO.File]::Exists([IO.Path]::Combine($restoreTarget, "manifest.json"))) "manifest is not restored into saves"
Assert-Throws { Restore-SaveBackup -BackupDir ([IO.Path]::Combine($dir, "missing-backup")) -SavesDir $restoreTarget } "missing backup throws"
