# lib/Shortcuts.ps1: Binary Steam shortcuts.vdf reader/writer with byte-for-byte round-trip
# verification, CRC-32 AppID computation, local Steam grid/ artwork generator from user's own
# GameDir splash/logo PNGs, local .ico builder, and Desktop / Start Menu .lnk creators.
# Pure PowerShell 5.1, ASCII only.

function Get-SteamShortcutAppId([string]$ExeQuoted, [string]$AppName) {
    # Steam non-Steam shortcut AppID: (CRC32(exe + appName) | 0x80000000)
    $raw = [System.Text.Encoding]::UTF8.GetBytes($ExeQuoted + $AppName)
    $crc = [uint64](Get-BytesCrc32 $raw)
    [uint32]($crc -bor [uint64]2147483648)
}

function Read-BinaryVdfNode([System.IO.BinaryReader]$Reader) {
    $map = [ordered]@{}
    while ($Reader.BaseStream.Position -lt $Reader.BaseStream.Length) {
        $type = $Reader.ReadByte()
        if ($type -eq 0x08) { break } # End of map
        $keyBytes = New-Object System.Collections.Generic.List[byte]
        while ($Reader.BaseStream.Position -lt $Reader.BaseStream.Length) {
            $b = $Reader.ReadByte()
            if ($b -eq 0) { break }
            $keyBytes.Add($b)
        }
        $key = [System.Text.Encoding]::UTF8.GetString($keyBytes.ToArray())
        if ($type -eq 0x00) {
            $map[$key] = Read-BinaryVdfNode $Reader
        } elseif ($type -eq 0x01) {
            $valBytes = New-Object System.Collections.Generic.List[byte]
            while ($Reader.BaseStream.Position -lt $Reader.BaseStream.Length) {
                $b = $Reader.ReadByte()
                if ($b -eq 0) { break }
                $valBytes.Add($b)
            }
            $map[$key] = [System.Text.Encoding]::UTF8.GetString($valBytes.ToArray())
        } elseif ($type -eq 0x02) {
            $map[$key] = [uint32]$Reader.ReadUInt32()
        } else {
            throw "Unsupported binary VDF field type 0x$($type.ToString('X2')) at key '$key'."
        }
    }
    $map
}

function Write-BinaryVdfNode([System.IO.BinaryWriter]$Writer, $Map) {
    foreach ($k in @($Map.Keys)) {
        $v = $Map[$k]
        $kb = [System.Text.Encoding]::UTF8.GetBytes([string]$k)
        if ($v -is [System.Collections.IDictionary]) {
            $Writer.Write([byte]0x00)
            $Writer.Write($kb); $Writer.Write([byte]0)
            Write-BinaryVdfNode $Writer $v
        } elseif ($v -is [uint32] -or $v -is [int]) {
            $Writer.Write([byte]0x02)
            $Writer.Write($kb); $Writer.Write([byte]0)
            $Writer.Write([uint32]$v)
        } else {
            $Writer.Write([byte]0x01)
            $Writer.Write($kb); $Writer.Write([byte]0)
            $vb = [System.Text.Encoding]::UTF8.GetBytes([string]$v)
            $Writer.Write($vb); $Writer.Write([byte]0)
        }
    }
    $Writer.Write([byte]0x08)
}

function ConvertFrom-SteamShortcutsVdf([byte[]]$Bytes) {
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return [ordered]@{ shortcuts = [ordered]@{} } }
    $ms = New-Object System.IO.MemoryStream(, $Bytes)
    $br = New-Object System.IO.BinaryReader($ms)
    try { Read-BinaryVdfNode $br } finally { $br.Dispose(); $ms.Dispose() }
}

function ConvertTo-SteamShortcutsVdf($Root) {
    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    try {
        Write-BinaryVdfNode $bw $Root
        $bw.Flush()
        $ms.ToArray()
    } finally { $bw.Dispose(); $ms.Dispose() }
}

function Test-SteamShortcutsRoundTrip([byte[]]$OriginalBytes) {
    if ($null -eq $OriginalBytes -or $OriginalBytes.Length -eq 0) { return $true }
    $parsed = ConvertFrom-SteamShortcutsVdf $OriginalBytes
    $rebuilt = ConvertTo-SteamShortcutsVdf $parsed
    if ($rebuilt.Length -ne $OriginalBytes.Length) { return $false }
    for ($i = 0; $i -lt $OriginalBytes.Length; $i++) {
        if ($rebuilt[$i] -ne $OriginalBytes[$i]) { return $false }
    }
    $true
}

function Test-SteamRunning {
    (@(Get-Process -Name "steam" -ErrorAction SilentlyContinue).Count -gt 0)
}

function Add-RebarSteamShortcut([string]$VdfPath, [string]$RebarExe, [string]$AppName = "Grand Theft Auto VI (Rebar)", [string]$Console = "series-s", [string]$IconPath = "") {
    if (Test-SteamRunning) { throw "Close Steam before modifying shortcuts.vdf." }
    $root = [ordered]@{ shortcuts = [ordered]@{} }
    if ([IO.File]::Exists($VdfPath)) {
        $orig = [IO.File]::ReadAllBytes($VdfPath)
        if (-not (Test-SteamShortcutsRoundTrip $orig)) {
            throw "Refusing to modify shortcuts.vdf: binary round-trip verification failed."
        }
        $bak = "$VdfPath.bak-" + (Get-Date).ToString("yyyyMMdd-HHmmss")
        [IO.File]::Copy($VdfPath, $bak, $true)
        $root = ConvertFrom-SteamShortcutsVdf $orig
    }
    if (-not $root.Contains("shortcuts")) { $root["shortcuts"] = [ordered]@{} }
    $sc = $root["shortcuts"]
    $quotedExe = "`"$RebarExe`""
    $appId = Get-SteamShortcutAppId $quotedExe $AppName
    $idx = [string]$sc.Count
    $sc[$idx] = [ordered]@{
        appid               = [uint32]$appId
        AppName             = $AppName
        Exe                 = $quotedExe
        StartDir            = "`"$([IO.Path]::GetDirectoryName($RebarExe))`""
        icon                = $IconPath
        LaunchOptions       = "launcher --play --console $Console --exit-on-close"
        IsHidden            = [uint32]0
        AllowDesktopConfig  = [uint32]1
        AllowOverlay        = [uint32]1
        OpenVR              = [uint32]0
        Devkit              = [uint32]0
        LastPlayTime        = [uint32]0
        tags                = [ordered]@{ "0" = "Rebar" }
    }
    $bytes = ConvertTo-SteamShortcutsVdf $root
    $parent = [IO.Path]::GetDirectoryName($VdfPath)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    $tmp = "$VdfPath.tmp-$PID"
    [IO.File]::WriteAllBytes($tmp, $bytes)
    if ([IO.File]::Exists($VdfPath)) { [IO.File]::Replace($tmp, $VdfPath, [NullString]::Value) } else { [IO.File]::Move($tmp, $VdfPath) }
    [pscustomobject]@{ VdfPath = $VdfPath; AppId = $appId; AppName = $AppName }
}

function Save-ResizedPngLocal([string]$SrcPng, [string]$DestPng, [int]$W, [int]$H) {
    Add-Type -AssemblyName System.Drawing
    $src = [System.Drawing.Image]::FromFile($SrcPng)
    $bmp = New-Object System.Drawing.Bitmap($W, $H)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($src, 0, 0, $W, $H)
        $bmp.Save($DestPng, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $g.Dispose(); $bmp.Dispose(); $src.Dispose() }
}

function Install-SteamGridArtwork([string]$GridDir, [uint32]$AppId, [string]$GameDir) {
    # Generates local Steam grid artwork from the user's own GameDir splash/logo PNGs (never committed).
    if ([string]::IsNullOrWhiteSpace($GridDir) -or [string]::IsNullOrWhiteSpace($GameDir)) { return @() }
    $splash = [IO.Path]::Combine($GameDir, "xbs_splash.png")
    $logo = [IO.Path]::Combine($GameDir, "xbs_logo_480.png")
    if (-not [IO.File]::Exists($splash) -and -not [IO.File]::Exists($logo)) { return @() }
    [void][IO.Directory]::CreateDirectory($GridDir)
    $written = New-Object System.Collections.Generic.List[string]
    $baseImg = if ([IO.File]::Exists($splash)) { $splash } else { $logo }
    $targets = @(
        @{ File = "${AppId}p.png";     W = 600;  H = 900; Src = $baseImg }
        @{ File = "${AppId}_hero.png"; W = 1920; H = 620; Src = $baseImg }
        @{ File = "${AppId}.png";      W = 920;  H = 430; Src = $baseImg }
    )
    if ([IO.File]::Exists($logo)) {
        $targets += @{ File = "${AppId}_logo.png"; W = 640; H = 360; Src = $logo }
    }
    foreach ($t in $targets) {
        $dest = [IO.Path]::Combine($GridDir, $t.File)
        Save-ResizedPngLocal $t.Src $dest $t.W $t.H
        $written.Add($dest)
    }
    $written.ToArray()
}

function New-LocalIcoFromPng([string]$PngPath, [string]$OutIcoPath) {
    # Wraps a 256x256 PNG into a standard Windows Vista+ PNG-encoded .ico file locally.
    if (-not [IO.File]::Exists($PngPath)) { throw "Source PNG not found: $PngPath" }
    $tmpPng = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-ico-" + [Guid]::NewGuid().ToString("N") + ".png")
    try {
        Save-ResizedPngLocal $PngPath $tmpPng 256 256
        $pngBytes = [IO.File]::ReadAllBytes($tmpPng)
        $ms = New-Object System.IO.MemoryStream
        $bw = New-Object System.IO.BinaryWriter($ms)
        $bw.Write([uint16]0) # Reserved
        $bw.Write([uint16]1) # Type = ICO
        $bw.Write([uint16]1) # Image count = 1
        $bw.Write([byte]0)   # Width 256 -> 0
        $bw.Write([byte]0)   # Height 256 -> 0
        $bw.Write([byte]0)   # Palette
        $bw.Write([byte]0)   # Reserved
        $bw.Write([uint16]1) # Planes
        $bw.Write([uint16]32)# BPP
        $bw.Write([uint32]$pngBytes.Length)
        $bw.Write([uint32]22)# Offset (6 + 16)
        $bw.Write($pngBytes)
        $bw.Flush()
        $parent = [IO.Path]::GetDirectoryName($OutIcoPath)
        if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
        [IO.File]::WriteAllBytes($OutIcoPath, $ms.ToArray())
        $bw.Dispose(); $ms.Dispose()
    } finally {
        if ([IO.File]::Exists($tmpPng)) { try { [IO.File]::Delete($tmpPng) } catch { } }
    }
    $OutIcoPath
}

function New-RebarWindowsShortcut([string]$LnkPath, [string]$RebarExe, [string]$Arguments = "launcher --play --exit-on-close", [string]$IconPath = "") {
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($LnkPath)
    $sc.TargetPath = $RebarExe
    $sc.Arguments = $Arguments
    $sc.WorkingDirectory = [IO.Path]::GetDirectoryName($RebarExe)
    if ($IconPath -ne "" -and [IO.File]::Exists($IconPath)) { $sc.IconLocation = "$IconPath,0" }
    $sc.Description = "Launch Grand Theft Auto VI via Rebar"
    $sc.Save()
    $LnkPath
}
