# lib/Photos.ps1: In-game Photo Gallery & PNG Exporter supporting BOTH Xbox phone storage
# (7952987A\storage\GA411_*, GA412_*, GA811_*, GA812_* embedded JPEGs) AND pure vodka's
# Photo Mode screenshots (<data>\screenshots\photo-*.png). Pure PowerShell 5.1, ASCII only.

function Extract-EmbeddedJpegBytes([byte[]]$Raw) {
    if ($null -eq $Raw -or $Raw.Length -lt 6) { return $null }
    $start = -1
    for ($i = 0; $i -le ($Raw.Length - 3); $i++) {
        if ($Raw[$i] -eq 0xFF -and $Raw[$i + 1] -eq 0xD8 -and $Raw[$i + 2] -eq 0xFF) {
            $start = $i
            break
        }
    }
    if ($start -lt 0) { return $null }
    $end = -1
    for ($j = $Raw.Length - 2; $j -ge ($start + 3); $j--) {
        if ($Raw[$j] -eq 0xFF -and $Raw[$j + 1] -eq 0xD9) {
            $end = $j + 2
            break
        }
    }
    if ($end -le $start) { return $null }
    $len = $end - $start
    $out = New-Object byte[] $len
    [Array]::Copy($Raw, $start, $out, 0, $len)
    $out
}

function Get-RebarPhotos([string]$DataDir, [string]$TitleId = "7952987A") {
    $items = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($DataDir) -or -not [IO.Directory]::Exists($DataDir)) { return @() }
    if ([string]::IsNullOrWhiteSpace($TitleId)) { $TitleId = "7952987A" }

    # 1. Phone camera storage blobs (GA411_*, GA412_*, GA811_*, GA812_*)
    $storageDir = [IO.Path]::Combine($DataDir, "$TitleId\storage")
    if ([IO.Directory]::Exists($storageDir)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $storageDir -File -ErrorAction SilentlyContinue)) {
            if ($f.Name -notmatch '^(?i)GA(411|412|811|812)_') { continue }
            $raw = [IO.File]::ReadAllBytes($f.FullName)
            $jpg = Extract-EmbeddedJpegBytes $raw
            if ($null -eq $jpg) { continue }
            $items.Add([pscustomobject]@{
                Name       = $f.Name
                Kind       = "Phone Photo"
                Format     = "jpg"
                Path       = $f.FullName
                TakenUtc   = $f.LastWriteTimeUtc
                TakenLabel = $f.LastWriteTime.ToString("yyyy-MM-dd HH:mm")
                SizeKB     = [Math]::Ceiling($jpg.Length / 1KB)
                Display    = "$($f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))  [Phone]  $($f.Name) ($([Math]::Ceiling($jpg.Length / 1KB)) KB)"
            })
        }
    }

    # 2. Pure vodka Photo Mode screenshots (<DataDir>\screenshots\photo-*.png)
    $shotDir = [IO.Path]::Combine($DataDir, "screenshots")
    if ([IO.Directory]::Exists($shotDir)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $shotDir -Filter "photo-*.png" -File -ErrorAction SilentlyContinue)) {
            $items.Add([pscustomobject]@{
                Name       = $f.Name
                Kind       = "Photo Mode"
                Format     = "png"
                Path       = $f.FullName
                TakenUtc   = $f.LastWriteTimeUtc
                TakenLabel = $f.LastWriteTime.ToString("yyyy-MM-dd HH:mm")
                SizeKB     = [Math]::Ceiling($f.Length / 1KB)
                Display    = "$($f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))  [Photo Mode]  $($f.Name) ($([Math]::Ceiling($f.Length / 1KB)) KB)"
            })
        }
    }

    @($items | Sort-Object -Property TakenUtc -Descending)
}

function Export-RebarPhotoToPng($Photo, [string]$DestPngPath) {
    if ($null -eq $Photo -or -not [IO.File]::Exists([string]$Photo.Path)) { throw "Photo file not found." }
    $parent = [IO.Path]::GetDirectoryName($DestPngPath)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    if ($Photo.Format -eq "png") {
        [IO.File]::Copy([string]$Photo.Path, $DestPngPath, $true)
        return $DestPngPath
    }
    $jpg = Extract-EmbeddedJpegBytes ([IO.File]::ReadAllBytes([string]$Photo.Path))
    if ($null -eq $jpg) { throw "No embedded JPEG found in $($Photo.Name)." }
    Add-Type -AssemblyName System.Drawing
    $ms = New-Object System.IO.MemoryStream(, $jpg)
    try {
        $img = [System.Drawing.Image]::FromStream($ms)
        try { $img.Save($DestPngPath, [System.Drawing.Imaging.ImageFormat]::Png) }
        finally { $img.Dispose() }
    } finally { $ms.Dispose() }
    $DestPngPath
}

function Export-AllRebarPhotosToPng($Photos, [string]$OutDir) {
    [void][IO.Directory]::CreateDirectory($OutDir)
    $count = 0
    foreach ($p in @($Photos)) {
        $base = [IO.Path]::GetFileNameWithoutExtension([string]$p.Name)
        $dest = [IO.Path]::Combine($OutDir, "$base.png")
        try { [void](Export-RebarPhotoToPng $p $dest); $count++ } catch { }
    }
    $count
}

function Update-PhotosPage($App) {
    $e = $App.El
    if (-not $e.ContainsKey("PhotosList")) { return }
    $tid = Get-TitleId ([string]$App.Folders.GameDir)
    $photos = @(Get-RebarPhotos ([string]$App.Folders.DataDir) $tid)
    $App["PhotoItems"] = $photos
    $e.PhotosList.DisplayMemberPath = "Display"
    $e.PhotosList.SelectedValuePath = "Path"
    $e.PhotosList.ItemsSource = $photos
    if ($photos.Count -gt 0 -and $null -eq $e.PhotosList.SelectedItem) {
        $e.PhotosList.SelectedIndex = 0
        Invoke-UiPhotoSelected $App $e.PhotosList $null
    }
    if ($e.ContainsKey("PhotosSummary")) {
        $e.PhotosSummary.Text = if ($photos.Count -eq 0) {
            "No in-game photos found yet."
        } else {
            "$($photos.Count) photo(s) found. Select one to preview or export."
        }
    }
}

function Invoke-UiPhotoSelected($App, $Control, $Info) {
    $e = $App.El
    $sel = $e.PhotosList.SelectedItem
    if ($null -eq $sel -or -not $e.ContainsKey("PhotoPreviewImage")) { return }
    try {
        $bytes = if ($sel.Format -eq "png") { [IO.File]::ReadAllBytes($sel.Path) } else { Extract-EmbeddedJpegBytes ([IO.File]::ReadAllBytes($sel.Path)) }
        if ($null -eq $bytes) { return }
        $ms = New-Object System.IO.MemoryStream(, $bytes)
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.StreamSource = $ms
        $bmp.EndInit()
        $bmp.Freeze()
        $ms.Dispose()
        $e.PhotoPreviewImage.Source = $bmp
    } catch { }
}

function Invoke-UiPhotoExportOne($App, $Control, $Info) {
    $sel = $App.El.PhotosList.SelectedItem
    if ($null -eq $sel) { Set-Status $App "Select a photo first." "warn"; return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = "PNG Image (*.png)|*.png"
    $dlg.FileName = [IO.Path]::GetFileNameWithoutExtension([string]$sel.Name) + ".png"
    if ($dlg.ShowDialog($App.Window) -ne $true) { return }
    try {
        [void](Export-RebarPhotoToPng $sel $dlg.FileName)
        Set-Status $App "Exported photo to $($dlg.FileName)." "ok"
    } catch { Set-Status $App "Photo export failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiPhotoExportAll($App, $Control, $Info) {
    $photos = if ($App.ContainsKey("PhotoItems")) { @($App["PhotoItems"]) } else { @() }
    if ($photos.Count -eq 0) { Set-Status $App "No photos to export." "warn"; return }
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Choose a folder to export all photos as PNG"
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $n = Export-AllRebarPhotosToPng $photos $dlg.SelectedPath
    Set-Status $App "Exported $n photo(s) to $($dlg.SelectedPath)." "ok"
}
