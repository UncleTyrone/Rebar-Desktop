# tests/SaveManager.Tests.ps1: 296-byte binary header parser, SHA-256 dedup backups, Lock/Unlock,
# CRC-32 safe restore + atomic swap, local library, curated % URL encoding, and saves.old Re-Save.

$tmp = New-TempDir "savemgr"
$savesDir = [IO.Path]::Combine($tmp, "7952987A\saves")
$slotDir = [IO.Path]::Combine($savesDir, "0000000000000001\svc\slot0~abc\v2")
[void][IO.Directory]::CreateDirectory($slotDir)
$blob = [IO.Path]::Combine($slotDir, "1")

# Craft exact 296-byte pure-vodka save header:
# offset 16 = int64 unix timestamp (1766000000)
# offset 24 = uint32 progress (50% = 2147483648)
# offset 36..296 = UTF-16LE "AUTOSAVE - Vice Beach Intro"
$buf = New-Object byte[] 320
[Array]::Copy([BitConverter]::GetBytes([int64]1766000000), 0, $buf, 16, 8)
[Array]::Copy([BitConverter]::GetBytes([uint32]2147483648), 0, $buf, 24, 4)
$titleBytes = [System.Text.Encoding]::Unicode.GetBytes("AUTOSAVE - Vice Beach Intro")
[Array]::Copy($titleBytes, 0, $buf, 36, $titleBytes.Length)
[IO.File]::WriteAllBytes($blob, $buf)

$hdr = Read-SaveSlotHeader $blob
Assert-True ($null -ne $hdr) "296-byte header parsed"
Assert-Equal "Vice Beach Intro" $hdr.Title "AUTOSAVE prefix stripped from UTF-16LE title"
Assert-True $hdr.IsAutosave "IsAutosave flagged true"
Assert-Equal 50.0 $hdr.Progress "progress u32 / 2^32 = 50.0%"

$slots = @(Get-VodkaSaveSlots $savesDir "progress")
Assert-Equal 1 $slots.Count "1 save slot discovered"
Assert-Equal 2 $slots[0].Version "v2 version extracted"

# Managed auto-backup + SHA-256 deduplication + Lock/Unlock + CRC-32 atomic restore
$bkDir = [IO.Path]::Combine($tmp, "backups")
$r1 = New-ManagedSaveBackup $savesDir "launch" 10 $bkDir
Assert-False $r1.Skipped "first backup created"
$r2 = New-ManagedSaveBackup $savesDir "interval" 10 $bkDir
Assert-True $r2.Skipped "identical saves deduplicated via SHA-256"

Assert-True (Set-ManagedBackupLocked $r1.Backup.MetaPath $true) "backup locked"
$bks = @(Get-ManagedSaveBackups $bkDir)
Assert-True $bks[0].Locked "locked state persisted in meta json"

# Modify active save, then safe-restore and confirm original bytes restored
[IO.File]::WriteAllText([IO.Path]::Combine($slotDir, "extra.txt"), "corrupted")
[void](Restore-ManagedSaveBackup $bks[0] $savesDir $bkDir)
Assert-False ([IO.File]::Exists([IO.Path]::Combine($slotDir, "extra.txt"))) "CRC-32 atomic restore replaced active saves cleanly"

# Local export + curated % index parser + saves.old Re-Save
$libDir = [IO.Path]::Combine($tmp, "lib")
$expZip = Export-SaveToLibrary $savesDir "My50Pct" $libDir
Assert-True ([IO.File]::Exists($expZip)) "Export-SaveToLibrary created zip"

$curJson = '[{"name":"100% Complete","percent":"100%","file":"100% Complete.zip"}]'
$cur = @(ConvertFrom-CuratedSavesIndexJson $curJson)
Assert-Equal 1 $cur.Count "curated index parsed (object array)"
Assert-True ($cur[0].Url -match '100%25%20Complete\.zip$') "percent signs and spaces properly URI-escaped"

$curLiveJson = '["%100 Story.zip","Chapter 1 - Jason House.zip"]'
$curLive = @(ConvertFrom-CuratedSavesIndexJson $curLiveJson)
Assert-Equal 2 $curLive.Count "curated index parsed (live string array)"
Assert-Equal "100% Story" $curLive[0].Name "leading %100 normalized to 100% display label"
Assert-True ($curLive[0].Url -match '%25100%20Story\.zip$') "live string array URL properly URI-escaped"

# InstallSaveZipWithReSave creates saves.old once and Re-Save restores it
# The import backs the saves up first: into the test's own folder, never the user's real save-backups.
$realBackups = Get-ManagedBackupsDir
$realBefore = if ([IO.Directory]::Exists($realBackups)) { @(Get-ChildItem -LiteralPath $realBackups -Force).Count } else { 0 }
[void](Install-SaveZipWithReSave $expZip $savesDir $bkDir)
$realAfter = if ([IO.Directory]::Exists($realBackups)) { @(Get-ChildItem -LiteralPath $realBackups -Force).Count } else { 0 }
Assert-Equal $realBefore $realAfter "importing a save in a test leaves the real save-backups folder alone"
$savesOld = [IO.Path]::Combine($tmp, "7952987A\saves.old")
Assert-True ([IO.Directory]::Exists($savesOld)) "saves.old preserved before switch"
[void](Restore-OriginalSavesOld $savesDir)
Assert-True ([IO.File]::Exists($blob)) "Re-Save restored original saves from saves.old"

# Regression: Start-UiJob wraps multi-item curated saves list in @{ Items = @(...) } so Update-UiJobs preserves all entries
Add-Type -AssemblyName PresentationFramework
$mockPicker = New-Object System.Windows.Controls.ComboBox
$mockBtn = New-Object System.Windows.Controls.Button
$mockApp = @{
    CuratedSaves = @(); CuratedSavesLoading = $true; CuratedSavesLoaded = $false; Headless = $true
    StatusLog = (New-Object System.Collections.Generic.List[string])
    El = @{ CuratedSavesPicker = $mockPicker; CuratedSavesRefreshBtn = $mockBtn; CuratedSaveInstallBtn = $mockBtn }
}
Complete-UiCuratedSavesLoad $mockApp ([pscustomobject]@{ Items = $curLive }) ""
Assert-Equal 2 @($mockApp.CuratedSaves).Count "Complete-UiCuratedSavesLoad preserves every wrapped save item"
Assert-Equal 2 $mockPicker.Items.Count "CuratedSavesPicker populated with all curated saves"
Assert-Equal "100% Story" ([string]$mockPicker.Items[0].Content) "first curated save label rendered cleanly"
Assert-Equal "Chapter 1 - Jason House" ([string]$mockPicker.Items[1].Content) "second curated save label rendered cleanly"
