# lib/SaveManager.ps1: Full pure-vodka Save Manager ported from AmericasLauncher:
# - Exact 296-byte save slot binary header scanner (Unix timestamp @ 16, progress u32 / 2^32 @ 24, UTF-16LE title @ 36..296)
# - 10-slot managed auto-backups (SHA-256 tree dedup, Lock/Unlock protection, CRC-32 verified atomic restore)
# - Local Export/Import save library (%LOCALAPPDATA%\rebar\save-library\)
# - Curated % story save downloader (AmericasLauncher saves/index.json) with original-save revert
# - NTFS junction Save Relocation & Shared Saves across builds.
# Pure PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- 296-byte Save Slot Scanner

function Read-SaveSlotHeader([string]$BlobPath) {
    if (-not [IO.File]::Exists($BlobPath)) { return $null }
    $fs = $null
    try {
        $fs = [IO.File]::OpenRead($BlobPath)
        if ($fs.Length -lt 296) { return $null }
        $buf = New-Object byte[] 296
        $got = $fs.Read($buf, 0, 296)
        if ($got -lt 296) { return $null }
        $unixSec = [BitConverter]::ToInt64($buf, 16)
        $progRaw = [BitConverter]::ToUInt32($buf, 24)
        $progress = [Math]::Round(([double]$progRaw / 4294967296.0) * 100.0, 2)
        if ($progress -lt 0 -or $progress -gt 100.0) { $progress = 0.0 }
        $rawTitle = [System.Text.Encoding]::Unicode.GetString($buf, 36, 260)
        $nul = $rawTitle.IndexOf([char]0)
        if ($nul -ge 0) { $rawTitle = $rawTitle.Substring(0, $nul) }
        $cleanTitle = $rawTitle.Trim()
        $isAutosave = $false
        if ($cleanTitle -match '(?i)^AUTOSAVE\s*[-:]\s*(.+)$') {
            $isAutosave = $true
            $cleanTitle = $Matches[1].Trim()
        }
        $savedUtc = $null
        if ($unixSec -gt 946684800 -and $unixSec -lt 4102444800) {
            $savedUtc = ([DateTimeOffset]::FromUnixTimeSeconds($unixSec)).UtcDateTime
        }
        [pscustomobject]@{
            Path       = $BlobPath
            Title      = $cleanTitle
            IsAutosave = $isAutosave
            Progress   = $progress
            UnixSec    = $unixSec
            SavedUtc   = $savedUtc
        }
    } catch { return $null }
    finally { if ($null -ne $fs) { $fs.Dispose() } }
}

function Get-VodkaSaveSlots([string]$SavesDir, [string]$PickOrder = "progress") {
    # Scans <SavesDir>\<XUID>\<svc>\<container>~<hash>\v<N>\1 and returns the newest v<N> per container.
    if ([string]::IsNullOrWhiteSpace($SavesDir) -or -not [IO.Directory]::Exists($SavesDir)) { return @() }
    $byContainer = @{}
    foreach ($blob in @(Get-ChildItem -LiteralPath $SavesDir -Recurse -File -Filter "1" -ErrorAction SilentlyContinue)) {
        $vDir = $blob.Directory
        if ($null -eq $vDir -or $vDir.Name -notmatch '^v(\d+)$') { continue }
        $vNum = [int]$Matches[1]
        $cDir = $vDir.Parent
        if ($null -eq $cDir) { continue }
        $cKey = $cDir.FullName.ToLowerInvariant()
        if ($byContainer.ContainsKey($cKey) -and $byContainer[$cKey].Version -ge $vNum) { continue }
        $hdr = Read-SaveSlotHeader $blob.FullName
        if ($null -eq $hdr) { continue }
        $byContainer[$cKey] = [pscustomobject]@{
            Container  = $cDir.Name
            Version    = $vNum
            Title      = if ($hdr.Title -ne "") { $hdr.Title } else { $cDir.Name }
            IsAutosave = $hdr.IsAutosave
            Progress   = $hdr.Progress
            SavedUtc   = $hdr.SavedUtc
            BlobPath   = $blob.FullName
        }
    }
    $list = @($byContainer.Values)
    if ($PickOrder -ieq "latest") {
        return @($list | Sort-Object -Property @{ Expression = "SavedUtc"; Descending = $true }, @{ Expression = "Progress"; Descending = $true })
    }
    @($list | Sort-Object -Property @{ Expression = "Progress"; Descending = $true }, @{ Expression = "SavedUtc"; Descending = $true })
}

# ---------------------------------------------------------------- Deterministic Folder SHA-256 & CRC-32

function Get-FolderTreeSha256([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not [IO.Directory]::Exists($Dir)) { return "" }
    $full = [IO.Path]::GetFullPath($Dir).TrimEnd('\')
    $files = @(Get-ChildItem -LiteralPath $full -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)
    if ($files.Count -eq 0) { return "" }
    $sb = New-Object System.Text.StringBuilder
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($full.Length).TrimStart('\').ToLowerInvariant()
        $h = Get-RebarFileSha256 $f.FullName
        [void]$sb.Append($rel).Append('|').Append($f.Length).Append('|').Append($h).Append("`n")
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $b = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
        ([BitConverter]::ToString($sha.ComputeHash($b)) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-BytesCrc32([byte[]]$Data) {
    if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.Crc32Native").Type) {
        Add-Type -TypeDefinition @'
namespace Rebar {
public static class Crc32Native {
    private static readonly uint[] Table = Build();
    private static uint[] Build() {
        var t = new uint[256];
        for (uint i = 0; i < 256; i++) {
            uint c = i;
            for (int k = 0; k < 8; k++) c = ((c & 1u) != 0) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            t[i] = c;
        }
        return t;
    }
    public static uint Compute(byte[] data) {
        uint crc = 0xFFFFFFFFu;
        if (data != null) {
            for (int i = 0; i < data.Length; i++) crc = Table[(crc ^ data[i]) & 0xFFu] ^ (crc >> 8);
        }
        return crc ^ 0xFFFFFFFFu;
    }
}
}
'@ -ErrorAction Stop
    }
    [Rebar.Crc32Native]::Compute($Data)
}

function Get-FileCrc32Hex([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    (Get-BytesCrc32 $bytes).ToString("x8")
}

# ---------------------------------------------------------------- 10-Slot Managed Auto-Backups

function Get-ManagedBackupsDir {
    [IO.Path]::Combine((Get-RebarHomeDir), "save-backups")
}

function Get-ManagedSaveBackups([string]$BackupsDir = "") {
    if ($BackupsDir -eq "") { $BackupsDir = Get-ManagedBackupsDir }
    if (-not [IO.Directory]::Exists($BackupsDir)) { return @() }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($mf in @(Get-ChildItem -LiteralPath $BackupsDir -Filter "*.meta.json" -File -ErrorAction SilentlyContinue)) {
        try {
            $m = Read-JsonFile $mf.FullName
            $zip = [IO.Path]::Combine($BackupsDir, [string]$m.ZipName)
            if ([IO.File]::Exists($zip)) {
                $list.Add([pscustomobject]@{
                    Id           = [string]$m.Id
                    ZipPath      = $zip
                    MetaPath     = $mf.FullName
                    CreatedUtc   = [string]$m.CreatedUtc
                    Reason       = [string]$m.Reason
                    TreeSha256   = [string]$m.TreeSha256
                    Locked       = [bool]$m.Locked
                    BestTitle    = [string]$m.BestTitle
                    BestProgress = [double]$m.BestProgress
                    CrcMap       = $m.CrcMap
                    DisplayLabel = "$([string]$m.CreatedUtc)  [$($m.Reason)]$(if ($m.Locked) { ' [Locked]' } else { '' })  $($m.BestTitle) ($($m.BestProgress)%)"
                })
            }
        } catch { }
    }
    @($list | Sort-Object -Property CreatedUtc -Descending)
}

function New-ManagedSaveBackup([string]$SavesDir, [string]$Reason = "manual", [int]$MaxSlots = 10, [string]$BackupsDir = "") {
    if ([string]::IsNullOrWhiteSpace($SavesDir) -or -not [IO.Directory]::Exists($SavesDir)) { return $null }
    if ($BackupsDir -eq "") { $BackupsDir = Get-ManagedBackupsDir }
    [void][IO.Directory]::CreateDirectory($BackupsDir)

    $treeSha = Get-FolderTreeSha256 $SavesDir
    if ($treeSha -eq "") { return $null }

    # SHA-256 dedup: skip creating a duplicate backup when saves did not change
    $existing = @(Get-ManagedSaveBackups $BackupsDir)
    if ($existing.Count -gt 0 -and $existing[0].TreeSha256 -eq $treeSha) {
        return [pscustomobject]@{ Skipped = $true; DuplicateOf = $existing[0].Id; Backup = $existing[0] }
    }

    $id = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmmss-fff")
    $zipName = "save-$id.zip"
    $zipPath = [IO.Path]::Combine($BackupsDir, $zipName)
    $metaPath = [IO.Path]::Combine($BackupsDir, "save-$id.meta.json")

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($SavesDir, $zipPath, [System.IO.Compression.CompressionLevel]::Fastest, $false)

    $full = [IO.Path]::GetFullPath($SavesDir).TrimEnd('\')
    $crcMap = [ordered]@{}
    foreach ($f in @(Get-ChildItem -LiteralPath $full -Recurse -File -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($full.Length).TrimStart('\').Replace('\', '/')
        $crcMap[$rel] = Get-FileCrc32Hex $f.FullName
    }

    $slots = @(Get-VodkaSaveSlots $SavesDir "progress")
    $bestTitle = if ($slots.Count -gt 0) { $slots[0].Title } else { "Save Snapshot" }
    $bestProg = if ($slots.Count -gt 0) { $slots[0].Progress } else { 0.0 }

    $meta = [ordered]@{
        Id           = $id
        ZipName      = $zipName
        CreatedUtc   = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss") + "Z"
        Reason       = $Reason
        TreeSha256   = $treeSha
        Locked       = $false
        BestTitle    = $bestTitle
        BestProgress = $bestProg
        CrcMap       = $crcMap
    }
    Write-JsonFile $meta $metaPath

    # Prune unlocked backups beyond MaxSlots (locked backups are never pruned)
    $all = @(Get-ManagedSaveBackups $BackupsDir)
    $unlocked = @($all | Where-Object { -not $_.Locked })
    if ($unlocked.Count -gt $MaxSlots) {
        foreach ($old in ($unlocked | Select-Object -Skip $MaxSlots)) {
            try { [IO.File]::Delete($old.ZipPath) } catch { }
            try { [IO.File]::Delete($old.MetaPath) } catch { }
        }
    }
    [pscustomobject]@{ Skipped = $false; Backup = @(Get-ManagedSaveBackups $BackupsDir | Where-Object { $_.Id -eq $id })[0] }
}

function Set-ManagedBackupLocked([string]$MetaPath, [bool]$Locked) {
    if (-not [IO.File]::Exists($MetaPath)) { return $false }
    $m = Read-JsonFile $MetaPath
    $m.Locked = $Locked
    Write-JsonFile $m $MetaPath
    $true
}

function Restore-ManagedSaveBackup($Backup, [string]$ActiveSavesDir, [string]$BackupsDir = "") {
    if ($null -eq $Backup -or -not [IO.File]::Exists([string]$Backup.ZipPath)) { throw "Backup archive missing." }
    if ([string]::IsNullOrWhiteSpace($ActiveSavesDir)) { throw "Active saves directory is not set." }
    if ($BackupsDir -eq "") { $BackupsDir = Get-ManagedBackupsDir }

    if ([IO.Directory]::Exists($ActiveSavesDir)) {
        [void](New-ManagedSaveBackup $ActiveSavesDir "pre-restore" 10 $BackupsDir)
    }

    $parent = [IO.Path]::GetDirectoryName($ActiveSavesDir)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    $stage = [IO.Path]::Combine($parent, "saves-restore-stage-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory([string]$Backup.ZipPath, $stage)
        if ($null -ne $Backup.CrcMap) {
            foreach ($prop in $Backup.CrcMap.PSObject.Properties) {
                $rel = ([string]$prop.Name).Replace('/', '\')
                $fp = [IO.Path]::Combine($stage, $rel)
                if (-not [IO.File]::Exists($fp)) { throw "Missing file in backup archive: $rel" }
                $actual = Get-FileCrc32Hex $fp
                if (-not $actual.Equals([string]$prop.Value, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Backup integrity check failed on '$rel'. Restore aborted."
                }
            }
        }
        [void](Invoke-FolderSwap $ActiveSavesDir $stage)
    } catch {
        if ([IO.Directory]::Exists($stage)) { try { [IO.Directory]::Delete($stage, $true) } catch { } }
        throw
    }
    $ActiveSavesDir
}

# ---------------------------------------------------------------- Local Library & Curated Story Saves

function Get-LocalSaveLibraryDir {
    [IO.Path]::Combine((Get-RebarHomeDir), "save-library")
}

function Export-SaveToLibrary([string]$SavesDir, [string]$Label, [string]$LibDir = "") {
    if ([string]::IsNullOrWhiteSpace($SavesDir) -or -not [IO.Directory]::Exists($SavesDir)) { throw "Saves folder does not exist." }
    if ($LibDir -eq "") { $LibDir = Get-LocalSaveLibraryDir }
    [void][IO.Directory]::CreateDirectory($LibDir)
    $safe = (($Label -replace '[^A-Za-z0-9._ -]', '_').Trim())
    if ($safe -eq "") { $safe = "save-" + (Get-Date).ToString("yyyyMMdd-HHmmss") }
    $zip = [IO.Path]::Combine($LibDir, "$safe.zip")
    if ([IO.File]::Exists($zip)) { [IO.File]::Delete($zip) }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($SavesDir, $zip, [System.IO.Compression.CompressionLevel]::Optimal, $false)
    $zip
}

function Get-LocalSaveLibrary([string]$LibDir = "") {
    if ($LibDir -eq "") { $LibDir = Get-LocalSaveLibraryDir }
    if (-not [IO.Directory]::Exists($LibDir)) { return @() }
    @(Get-ChildItem -LiteralPath $LibDir -Filter "*.zip" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object {
        [pscustomobject]@{ Name = [IO.Path]::GetFileNameWithoutExtension($_.Name); Path = $_.FullName; SizeKB = [Math]::Ceiling($_.Length / 1KB); Modified = $_.LastWriteTime.ToString("yyyy-MM-dd HH:mm") }
    })
}

function Get-CuratedStorySavesIndexUrl {
    "https://raw.githubusercontent.com/isaac-btw/AmericasLauncher/main/saves/index.json"
}

function Format-CuratedSaveDisplayName([string]$FileName) {
    $base = [IO.Path]::GetFileNameWithoutExtension($FileName).Trim()
    # Turn "%100 Story" into "100% Story"
    if ($base -match '^%(\d+)\s*(.*)$') {
        $rest = $Matches[2].Trim()
        return $(if ($rest -ne "") { "$($Matches[1])% $rest" } else { "$($Matches[1])%" })
    }
    $base
}

function ConvertFrom-CuratedSavesIndexJson([string]$Json) {
    if ([string]::IsNullOrWhiteSpace($Json)) { return @() }
    $raw = $Json | ConvertFrom-Json
    $base = "https://raw.githubusercontent.com/isaac-btw/AmericasLauncher/main/saves/"
    $entries = if ($raw -is [Array]) { $raw } else { @(Get-CatalogProp $raw "saves" @()) }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($e in $entries) {
        if ($null -eq $e) { continue }
        $file = ""
        $name = ""
        $pct = ""
        if ($e -is [string]) {
            $file = $e.Trim()
            if ($file -eq "") { continue }
            $name = Format-CuratedSaveDisplayName $file
            if ($name -match '^(\d+%)') { $pct = $Matches[1] }
        } else {
            $file = [string](Get-CatalogProp $e "file" ([string](Get-CatalogProp $e "filename" "")))
            if ($file -eq "") { continue }
            $name = [string](Get-CatalogProp $e "name" ([string](Get-CatalogProp $e "title" (Format-CuratedSaveDisplayName $file))))
            $pct = [string](Get-CatalogProp $e "percent" ([string](Get-CatalogProp $e "progress" "")))
        }
        $esc = [Uri]::EscapeDataString($file)
        $label = if ($pct -ne "" -and -not $name.StartsWith($pct)) { "$pct  -  $name" } else { $name }
        $out.Add([pscustomobject]@{
            Name    = $name
            File    = $file
            Percent = $pct
            Url     = $base + $esc
            Label   = $label
        })
    }
    $out.ToArray()
}

function Get-CuratedStorySavesLive {
    $resp = Invoke-WebRequest -Uri (Get-CuratedStorySavesIndexUrl) -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
    @(ConvertFrom-CuratedSavesIndexJson ([string]$resp.Content))
}

function Install-SaveZipWithReSave([string]$ZipPath, [string]$ActiveSavesDir, [string]$BackupsDir = "") {
    if (-not [IO.File]::Exists($ZipPath)) { throw "Save zip not found: $ZipPath" }
    if ([string]::IsNullOrWhiteSpace($ActiveSavesDir)) { throw "Active saves directory is not set." }
    $parent = [IO.Path]::GetDirectoryName($ActiveSavesDir)
    $savesOld = [IO.Path]::Combine($parent, "saves.old")
    if ([IO.Directory]::Exists($ActiveSavesDir)) {
        [void](New-ManagedSaveBackup $ActiveSavesDir "pre-switch" 10 $BackupsDir)
        if (-not [IO.Directory]::Exists($savesOld)) {
            [void](Invoke-FolderTransfer $ActiveSavesDir $savesOld $false)
        }
    }
    $stage = [IO.Path]::Combine($parent, "saves-import-stage-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $stage)
        $innerSaves = [IO.Path]::Combine($stage, "saves")
        if ([IO.Directory]::Exists($innerSaves) -and @(Get-ChildItem -LiteralPath $stage).Count -eq 1) {
            $unwrapped = $stage + "-u"
            [IO.Directory]::Move($innerSaves, $unwrapped)
            [IO.Directory]::Delete($stage, $true)
            $stage = $unwrapped
        }
        [void](Invoke-FolderSwap $ActiveSavesDir $stage)
    } catch {
        if ([IO.Directory]::Exists($stage)) { try { [IO.Directory]::Delete($stage, $true) } catch { } }
        throw
    }
    $ActiveSavesDir
}

function Restore-OriginalSavesOld([string]$ActiveSavesDir) {
    $parent = [IO.Path]::GetDirectoryName($ActiveSavesDir)
    $savesOld = [IO.Path]::Combine($parent, "saves.old")
    if (-not [IO.Directory]::Exists($savesOld)) { throw "No original save backup exists to restore." }
    $stage = [IO.Path]::Combine($parent, "saves-resave-stage-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    [void](Invoke-FolderTransfer $savesOld $stage $false)
    [void](Invoke-FolderSwap $ActiveSavesDir $stage)
    $ActiveSavesDir
}

# ---------------------------------------------------------------- UI Handlers for PageSaves Sub-Tabs

function Resolve-ActiveSavesDirForApp($App) {
    Get-SavesDir ([string]$App.Folders.DataDir) (Get-TitleId ([string]$App.Folders.GameDir))
}

function Set-SavesTabButtonStyles($App, [string]$ActiveTab) {
    $e = $App.El
    foreach ($pair in @(
        @{ Key = "SavesTabBtnBackups"; Tab = "Backups" },
        @{ Key = "SavesTabBtnLibrary"; Tab = "Library" },
        @{ Key = "SavesTabBtnFolders"; Tab = "Folders" }
    )) {
        if (-not $e.ContainsKey($pair.Key)) { continue }
        if ($pair.Tab -eq $ActiveTab) { $e[$pair.Key].Style = $App.Root.FindResource("Primary") }
        else { $e[$pair.Key].ClearValue([System.Windows.FrameworkElement]::StyleProperty) }
    }
}

function Show-SavesSubTab($App, [string]$TabName, [ValidateSet("All", "Tab")][string]$Part = "All") {
    if ($TabName -ne "Backups" -and $TabName -ne "Library" -and $TabName -ne "Folders") { $TabName = "Backups" }
    $e = $App.El
    foreach ($t in "Backups", "Library", "Folders") {
        $k = "SavesTab$t"
        if ($e.ContainsKey($k)) { $e[$k].Visibility = if ($t -eq $TabName) { "Visible" } else { "Collapsed" } }
    }
    $App.SavesSubTab = $TabName
    Set-SavesTabButtonStyles $App $TabName
    if ($Part -ne "Tab") { Update-SaveManagerUi $App }
    if ($TabName -eq "Library" -and -not [bool]$App.CuratedSavesLoaded -and -not [bool]$App.CuratedSavesLoading -and -not [bool]$App.Headless) {
        Start-UiCuratedSavesLoad $App
    }
}

function Invoke-UiSavesSubTab($App, $Control, $Info) {
    $tab = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "Backups" }
    Show-SavesSubTab $App $tab
}

function Set-CuratedSavesPickerItems($App, $Items, [string]$EmptyLabel = "No curated saves available") {
    $e = $App.El
    if (-not $e.ContainsKey("CuratedSavesPicker")) { return }
    $list = @($Items)
    $e.CuratedSavesPicker.ItemsSource = $null
    $e.CuratedSavesPicker.Items.Clear()
    $e.CuratedSavesPicker.DisplayMemberPath = ""
    $e.CuratedSavesPicker.SelectedValuePath = ""
    if ($list.Count -eq 0) {
        $cbi = New-Object System.Windows.Controls.ComboBoxItem
        $cbi.Content = $EmptyLabel
        $cbi.Tag = $null
        [void]$e.CuratedSavesPicker.Items.Add($cbi)
        $e.CuratedSavesPicker.SelectedIndex = 0
        $e.CuratedSavesPicker.IsEnabled = $false
        if ($e.ContainsKey("CuratedSaveInstallBtn")) { $e.CuratedSaveInstallBtn.IsEnabled = $false }
    } else {
        foreach ($it in $list) {
            $cbi = New-Object System.Windows.Controls.ComboBoxItem
            $cbi.Content = [string]$it.Label
            $cbi.Tag = $it
            [void]$e.CuratedSavesPicker.Items.Add($cbi)
        }
        $e.CuratedSavesPicker.SelectedIndex = 0
        $e.CuratedSavesPicker.IsEnabled = $true
        if ($e.ContainsKey("CuratedSaveInstallBtn")) { $e.CuratedSaveInstallBtn.IsEnabled = $true }
    }
}

function Update-SaveManagerUi($App, [ValidateSet("All", "Slots", "Lists", "Misc")][string]$Part = "All") {
    # -Part lets the page loader fill the page in pieces, one per turn.
    $e = $App.El
    $savesDir = Resolve-ActiveSavesDirForApp $App
    if (($Part -eq "All" -or $Part -eq "Slots") -and $e.ContainsKey("SaveSlotsSummary")) {
        $slots = @(Get-VodkaSaveSlots $savesDir ([string]$App.Settings.SaveBackupPick))
        if ($slots.Count -eq 0) {
            $e.SaveSlotsSummary.Text = "No story saves found yet."
        } else {
            $top = $slots[0]
            $e.SaveSlotsSummary.Text = "$($slots.Count) save slot(s) found. Latest: $($top.Title) ($($top.Progress)%)"
        }
    }
    if (($Part -eq "All" -or $Part -eq "Lists") -and $e.ContainsKey("ManagedBackupsList")) {
        $bks = @(Get-ManagedSaveBackups)
        $e.ManagedBackupsList.DisplayMemberPath = "DisplayLabel"
        $e.ManagedBackupsList.SelectedValuePath = "Id"
        $e.ManagedBackupsList.ItemsSource = $bks
    }
    if (($Part -eq "All" -or $Part -eq "Lists") -and $e.ContainsKey("LocalSaveLibList")) {
        $lib = @(Get-LocalSaveLibrary)
        $e.LocalSaveLibList.DisplayMemberPath = "Name"
        $e.LocalSaveLibList.SelectedValuePath = "Path"
        $e.LocalSaveLibList.ItemsSource = $lib
    }
    if (($Part -eq "All" -or $Part -eq "Misc") -and $e.ContainsKey("CuratedSavesPicker")) {
        $cur = @($App.CuratedSaves)
        if ($cur.Count -gt 0) {
            Set-CuratedSavesPickerItems $App $cur
        } elseif ([bool]$App.CuratedSavesLoading) {
            Set-CuratedSavesPickerItems $App @() "Loading curated saves..."
        } else {
            Set-CuratedSavesPickerItems $App @() "Click Refresh to load curated saves"
        }
    }
    if (($Part -eq "All" -or $Part -eq "Misc") -and $e.ContainsKey("SavesJunctionStatus")) {
        if (Test-NtfsJunction $savesDir) {
            $e.SavesJunctionStatus.Text = "Linked to: $(Get-NtfsJunctionTarget $savesDir)"
        } else {
            $e.SavesJunctionStatus.Text = "Stored locally. You can move or share your saves folder to another drive."
        }
    }
}

function Start-UiCuratedSavesLoad($App, [switch]$Force) {
    if ([bool]$App.CuratedSavesLoading) { return }
    if (-not $Force -and [bool]$App.CuratedSavesLoaded -and @($App.CuratedSaves).Count -gt 0) {
        Set-CuratedSavesPickerItems $App $App.CuratedSaves
        return
    }
    $App.CuratedSavesLoading = $true
    Set-CuratedSavesPickerItems $App @() "Loading curated saves..."
    if ($App.El.ContainsKey("CuratedSavesRefreshBtn")) { $App.El.CuratedSavesRefreshBtn.IsEnabled = $false }
    if ([bool]$App.Headless) {
        $App.CuratedSavesLoading = $false
        $App.CuratedSavesLoaded = $true
        if ($App.El.ContainsKey("CuratedSavesRefreshBtn")) { $App.El.CuratedSavesRefreshBtn.IsEnabled = $true }
        return
    }
    Set-Status $App "Loading curated story saves..." "info"
    [void](Start-UiJob $App "curated-saves" 'param() [pscustomobject]@{ Items = @(Get-CuratedStorySavesLive) }' @() "Complete-UiCuratedSavesLoad")
}

function Complete-UiCuratedSavesLoad($App, $Result, [string]$ErrorText) {
    $App.CuratedSavesLoading = $false
    $App.CuratedSavesLoaded = $true
    if ($App.El.ContainsKey("CuratedSavesRefreshBtn")) { $App.El.CuratedSavesRefreshBtn.IsEnabled = $true }
    if ($ErrorText -ne "") {
        Set-CuratedSavesPickerItems $App @() "Could not load curated saves"
        Set-Status $App "Could not load curated saves: $ErrorText" "bad"
        return
    }
    $items = if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Items"]) { @($Result.Items) } elseif ($null -ne $Result) { @($Result) } else { @() }
    $App.CuratedSaves = $items
    Set-CuratedSavesPickerItems $App $items
    Set-Status $App "Loaded $($items.Count) curated story saves." "ok"
}

function Invoke-UiManagedBackupNow($App, $Control, $Info) {
    $savesDir = Resolve-ActiveSavesDirForApp $App
    try {
        $res = New-ManagedSaveBackup $savesDir "manual" 10
        Update-SaveManagerUi $App
        if ($null -eq $res) { Set-Status $App "No save files found to back up." "warn" }
        elseif ([bool]$res.Skipped) { Set-Status $App "Saves have not changed since your last backup." "info" }
        else { Set-Status $App "Backed up saves ($($res.Backup.BestTitle) $($res.Backup.BestProgress)%)." "ok" }
    } catch { Set-Status $App "Backup failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiManagedBackupToggleLock($App, $Control, $Info) {
    $sel = $App.El.ManagedBackupsList.SelectedItem
    if ($null -eq $sel) { Set-Status $App "Select a backup first." "warn"; return }
    $next = -not [bool]$sel.Locked
    [void](Set-ManagedBackupLocked $sel.MetaPath $next)
    Update-SaveManagerUi $App
    Set-Status $App $(if ($next) { "Backup locked against automatic cleanup." } else { "Backup unlocked." }) "ok"
}

function Invoke-UiManagedBackupRestore($App, $Control, $Info) {
    $sel = $App.El.ManagedBackupsList.SelectedItem
    if ($null -eq $sel) { Set-Status $App "Select a backup to restore." "warn"; return }
    $savesDir = Resolve-ActiveSavesDirForApp $App
    try {
        [void](Restore-ManagedSaveBackup $sel $savesDir)
        Update-SaveManagerUi $App
        Set-Status $App "Backup restored." "ok"
    } catch { Set-Status $App "Restore failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiSaveExportLibrary($App, $Control, $Info) {
    $savesDir = Resolve-ActiveSavesDirForApp $App
    $label = if ($App.El.ContainsKey("SaveExportNameBox")) { [string]$App.El.SaveExportNameBox.Text } else { "" }
    try {
        $zip = Export-SaveToLibrary $savesDir $label
        Update-SaveManagerUi $App
        Set-Status $App "Exported save to library." "ok"
    } catch { Set-Status $App "Export failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiSaveImportLibrary($App, $Control, $Info) {
    $sel = $App.El.LocalSaveLibList.SelectedItem
    if ($null -eq $sel) { Set-Status $App "Select a saved profile from the library first." "warn"; return }
    $savesDir = Resolve-ActiveSavesDirForApp $App
    try {
        [void](Install-SaveZipWithReSave $sel.Path $savesDir)
        Update-SaveManagerUi $App
        Set-Status $App "Switched to '$($sel.Name)'. Your original saves were backed up." "ok"
    } catch { Set-Status $App "Import failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiCuratedSavesRefresh($App, $Control, $Info) {
    Start-UiCuratedSavesLoad $App -Force
}

function Invoke-UiCuratedSaveInstall($App, $Control, $Info) {
    $selItem = if ($App.El.ContainsKey("CuratedSavesPicker")) { $App.El.CuratedSavesPicker.SelectedItem } else { $null }
    $sel = if ($null -ne $selItem -and $selItem -is [System.Windows.Controls.ComboBoxItem]) { $selItem.Tag } else { $selItem }
    if ($null -eq $sel -or [string]$sel.Url -eq "") { Set-Status $App "Select a curated save first." "warn"; return }
    $savesDir = Resolve-ActiveSavesDirForApp $App
    if ([string]::IsNullOrWhiteSpace($savesDir)) { Set-Status $App "Set your Game folder in Settings first." "warn"; return }
    Set-Status $App "Downloading '$($sel.Label)'..." "info"
    $script = @'
param($Url, $Label, $SavesDir)
$tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-cursave-" + [Guid]::NewGuid().ToString("N") + ".zip")
try {
    Invoke-WebRequest -Uri $Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    [void](Install-SaveZipWithReSave $tmp $SavesDir)
    [pscustomobject]@{ Label = $Label }
} finally {
    if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
}
'@
    [void](Start-UiJob $App "install-curated-save" $script @([string]$sel.Url, [string]$sel.Label, $savesDir) "Complete-UiCuratedSaveInstall")
}

function Complete-UiCuratedSaveInstall($App, $Result, [string]$ErrorText) {
    if ($ErrorText -ne "") {
        Set-Status $App "Could not install save: $ErrorText" "bad"
        return
    }
    Update-SaveManagerUi $App
    Set-Status $App "Installed '$($Result.Label)'. You can restore your original saves anytime." "ok"
}

function Invoke-UiReSaveOriginal($App, $Control, $Info) {
    $savesDir = Resolve-ActiveSavesDirForApp $App
    try {
        [void](Restore-OriginalSavesOld $savesDir)
        Update-SaveManagerUi $App
        Set-Status $App "Restored your original saves." "ok"
    } catch { Set-Status $App "Restore failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiRelocateSavesJunction($App, $Control, $Info) {
    $savesDir = Resolve-ActiveSavesDirForApp $App
    if ([string]::IsNullOrWhiteSpace($savesDir)) { Set-Status $App "Set your Game folder in Settings first." "warn"; return }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Choose a destination folder for your saves"
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $dest = $dlg.SelectedPath
    try {
        if (Test-NtfsJunction $savesDir) { [void](Remove-NtfsJunction $savesDir) }
        elseif ([IO.Directory]::Exists($savesDir)) {
            [void](Invoke-FolderTransfer $savesDir $dest $true)
        }
        [void](New-NtfsJunction $savesDir $dest)
        Update-SaveManagerUi $App
        Set-Status $App "Saves folder linked to $dest." "ok"
    } catch { Set-Status $App "Could not relocate saves: $($_.Exception.Message)" "bad" }
}
