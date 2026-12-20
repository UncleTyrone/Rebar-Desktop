# tests/Bindings.Tests.ps1: pure-vodka bindings.ini defaults, round-trip read/write,
# legacy MouseSensitivity alias mapping, and WPF-to-vodka key token conversion.

$defs = Get-DefaultVodkaBindings
Assert-Equal "W" $defs["MoveUp"] "default MoveUp is W"
Assert-Equal "0.0015" $defs["AimSensitivity"] "default AimSensitivity matches mnk.rs"
Assert-Equal "tap" $defs["SprintMode"] "default SprintMode is tap"
Assert-Equal "auto" $defs["VehicleAutoCenter"] "default VehicleAutoCenter is auto"
Assert-Equal "auto" $defs["Prompts"] "default Prompts is auto"
Assert-Equal "1" $defs["NativeAim"] "default NativeAim is on, as vodka"
Assert-Equal "1" $defs["NativeActions"] "default NativeActions is on, as vodka"
Assert-Equal "1" $defs["AutoPadLayout"] "default AutoPadLayout is on, as vodka"
Assert-Equal "1" $defs["WheelWeaponSwitch"] "default WheelWeaponSwitch is on, as vodka"
$editor = [IO.File]::ReadAllText((Join-Path $RebarAppRoot "lib\Bindings.ps1"))
foreach ($k in "NativeAim", "NativeActions", "AutoPadLayout", "WheelWeaponSwitch", "SprintMode") {
    Assert-True ($editor.Contains("Key = `"$k`"")) "the keybindings editor shows $k"
}
Assert-False ($editor -match 'TextBox; \$tb\.Text = \[string\]\$vals\[[^\]]+\]; \$tb\.Height = 2[0-9]') "keybinding text boxes are not shorter than a full line of letters"
Assert-True (([regex]::Matches($editor, '\$tb\.Height = 36')).Count -ge 2) "keybinding text boxes are tall enough for the letters"

$tmp = New-TempDir "bindings"
$ini = [IO.Path]::Combine($tmp, "bindings.ini")
[IO.File]::WriteAllText($ini, "Enabled = 1`r`nMouseSensitivity = 0.0022`r`nMoveUp = Z`r`nSprintMode = hold`r`n")
$parsed = Read-VodkaBindingsIni $ini
Assert-True $parsed.Exists "existing bindings.ini flagged Exists"
Assert-Equal "0.0022" $parsed.Values["AimSensitivity"] "legacy MouseSensitivity mapped to AimSensitivity"
Assert-Equal "Z" $parsed.Values["MoveUp"] "custom MoveUp preserved"
Assert-Equal "hold" $parsed.Values["SprintMode"] "custom SprintMode preserved"
Assert-Equal "S" $parsed.Values["MoveDown"] "unset action falls back to stock default"

# Atomic write & reload round-trip
$parsed.Values["MoveUp"] = "Up"
[void](Write-VodkaBindingsIni $ini $parsed.Values)
$reloaded = Read-VodkaBindingsIni $ini
Assert-Equal "Up" $reloaded.Values["MoveUp"] "written MoveUp reloads identically"

# WPF Key -> pure vodka token conversion
Assert-Equal "Shift" (Convert-WpfKeyToVodkaToken "LeftShift") "LeftShift -> Shift"
Assert-Equal "Ctrl" (Convert-WpfKeyToVodkaToken "LeftCtrl") "LeftCtrl -> Ctrl"
Assert-Equal "Esc" (Convert-WpfKeyToVodkaToken "Escape") "Escape -> Esc"
Assert-Equal "CapsLock" (Convert-WpfKeyToVodkaToken "Capital") "Capital -> CapsLock"
Assert-Equal "1" (Convert-WpfKeyToVodkaToken "D1") "D1 -> 1"
