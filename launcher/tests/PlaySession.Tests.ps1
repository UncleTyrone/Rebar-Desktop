# tests/PlaySession.Tests.ps1: playtime tracker sleep-gap clamp, Discord RPC IPC framing, and XInput mapping.

$tmp = New-TempDir "playsess"
$ptPath = [IO.Path]::Combine($tmp, "playtime.json")
$rec = Read-PlaytimeRecord $ptPath
Assert-Equal 0 $rec.TotalSeconds "fresh playtime starts at 0"

$rec = Add-PlaytimeDelta $rec 45.0 120
Assert-Equal 45 $rec.TotalSeconds "45s delta added verbatim"

# Simulate PC sleep (3600s jump) -> clamped to 120s max
$rec = Add-PlaytimeDelta $rec 3600.0 120
Assert-Equal 165 $rec.TotalSeconds "sleep gap clamped to 120s (45 + 120 = 165)"
[void](Save-PlaytimeRecord $rec $ptPath)
$reloaded = Read-PlaytimeRecord $ptPath
Assert-Equal 165 $reloaded.TotalSeconds "playtime persisted and reloaded cleanly"
Assert-Equal "2h 5m" (Format-PlaytimeDuration 7500) "duration formatted as 2h 5m"

# Discord RPC App ID validation & binary IPC frame builder
Assert-True (Test-ValidDiscordAppId "123456789012345678") "18-digit Discord App ID accepted"
Assert-True (Test-ValidDiscordAppId (Get-DefaultDiscordAppId)) "Rebar's Discord application id is accepted"
Assert-False (Test-ValidDiscordAppId "") "empty App ID rejected"
Assert-False (Test-ValidDiscordAppId "abc") "non-numeric App ID rejected"

$frame = Build-DiscordIpcFrame 0 '{"v":1}'
Assert-Equal 15 $frame.Length "IPC frame is 8-byte header + 7-byte payload"
Assert-Equal 0 ([BitConverter]::ToInt32($frame, 0)) "opcode 0 in header"
Assert-Equal 7 ([BitConverter]::ToInt32($frame, 4)) "payload length 7 in header"

# XInput gamepad button -> launcher UI action mapping
Assert-Equal "Activate" (Get-GamepadActionFromButtons 4096 0 0) "A button maps to Activate"
Assert-Equal "Back" (Get-GamepadActionFromButtons 8192 0 0) "B button maps to Back"
Assert-Equal "PrevPage" (Get-GamepadActionFromButtons 256 0 0) "LB maps to PrevPage"
Assert-Equal "NextPage" (Get-GamepadActionFromButtons 512 0 0) "RB maps to NextPage"
Assert-Equal "Up" (Get-GamepadActionFromButtons 0 0 25000) "Left stick up maps to Up"
