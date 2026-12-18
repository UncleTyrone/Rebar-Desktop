# tests/Shortcuts.Tests.ps1: binary Steam shortcuts.vdf round-trip, CRC-32 AppID,
# local Steam grid artwork generator, local .ico builder, and Windows .lnk creation.

$tmp = New-TempDir "shortcuts"
$fakeExe = [IO.Path]::Combine($tmp, "rebar.exe")
[IO.File]::WriteAllText($fakeExe, "stub")

# Steam CRC-32 AppID always has high bit 0x80000000 set
$appId = Get-SteamShortcutAppId "`"$fakeExe`"" "GTA VI"
Assert-True (([uint64]$appId -band [uint64]2147483648) -ne 0) "Steam shortcut AppID sets high bit 0x80000000"

# Binary shortcuts.vdf serialization + byte-for-byte round-trip verification
$sample = [ordered]@{
    shortcuts = [ordered]@{
        "0" = [ordered]@{
            appid = [uint32]$appId
            AppName = "GTA VI (Rebar)"
            Exe = "`"$fakeExe`""
            IsHidden = [uint32]0
            tags = [ordered]@{ "0" = "Rebar" }
        }
    }
}
$bytes = ConvertTo-SteamShortcutsVdf $sample
Assert-True (Test-SteamShortcutsRoundTrip $bytes) "binary shortcuts.vdf passes byte-for-byte round-trip check"
$parsed = ConvertFrom-SteamShortcutsVdf $bytes
Assert-Equal "GTA VI (Rebar)" $parsed["shortcuts"]["0"]["AppName"] "parsed AppName matches"
Assert-Equal ([uint32]$appId) $parsed["shortcuts"]["0"]["appid"] "parsed uint32 appid matches"

# Local .ico & Steam grid artwork generation from a local PNG
Add-Type -AssemblyName System.Drawing
$gameDir = [IO.Path]::Combine($tmp, "game")
[void][IO.Directory]::CreateDirectory($gameDir)
$bmp = New-Object System.Drawing.Bitmap(64, 64)
$bmp.Save([IO.Path]::Combine($gameDir, "xbs_splash.png"), [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Save([IO.Path]::Combine($gameDir, "xbs_logo_480.png"), [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()

$icoPath = [IO.Path]::Combine($tmp, "game.ico")
[void](New-LocalIcoFromPng ([IO.Path]::Combine($gameDir, "xbs_logo_480.png")) $icoPath)
Assert-True ([IO.File]::Exists($icoPath)) "local .ico built from PNG"
$icoHdr = [IO.File]::ReadAllBytes($icoPath)
Assert-Equal 1 $icoHdr[2] "ICO header type byte = 1"

$gridDir = [IO.Path]::Combine($tmp, "grid")
$art = @(Install-SteamGridArtwork $gridDir $appId $gameDir)
Assert-Equal 4 $art.Count "all 4 Steam grid PNGs generated locally"

# Desktop .lnk creation
$lnk = [IO.Path]::Combine($tmp, "RebarTest.lnk")
[void](New-RebarWindowsShortcut $lnk $fakeExe "launcher --play --exit-on-close" $icoPath)
Assert-True ([IO.File]::Exists($lnk)) "Windows .lnk shortcut created"
