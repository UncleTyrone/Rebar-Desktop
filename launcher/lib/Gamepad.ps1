# lib/Gamepad.ps1: In-launcher XInput gamepad navigation (D-Pad/Stick -> focus traversal,
# A -> activate, B -> back, LB/RB -> prev/next sidebar page, Start -> launch), automatically
# suppressed while rebar.exe is running so the game gets exclusive input.
# Pure PowerShell 5.1 + inline C# XInput P/Invoke, ASCII only.

function Initialize-XInputNative {
    if ($null -ne ([System.Management.Automation.PSTypeName]"Rebar.XInputNative").Type) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace Rebar {
[StructLayout(LayoutKind.Sequential)]
public struct XINPUT_GAMEPAD {
    public ushort wButtons;
    public byte bLeftTrigger;
    public byte bRightTrigger;
    public short sThumbLX;
    public short sThumbLY;
    public short sThumbRX;
    public short sThumbRY;
}

[StructLayout(LayoutKind.Sequential)]
public struct XINPUT_STATE {
    public uint dwPacketNumber;
    public XINPUT_GAMEPAD Gamepad;
}

public static class XInputNative {
    [DllImport("xinput1_4.dll", EntryPoint = "XInputGetState")]
    private static extern uint XInputGetState14(uint dwUserIndex, out XINPUT_STATE pState);

    public static bool TryGetFirstState(out XINPUT_GAMEPAD pad) {
        pad = new XINPUT_GAMEPAD();
        for (uint i = 0; i < 4; i++) {
            try {
                XINPUT_STATE st;
                if (XInputGetState14(i, out st) == 0) {
                    pad = st.Gamepad;
                    return true;
                }
            } catch { return false; }
        }
        return false;
    }
}
}
'@ -ErrorAction SilentlyContinue
}

function Get-GamepadActionFromButtons([int]$Buttons, [int]$StickX = 0, [int]$StickY = 0) {
    # XInput button masks: Up=1, Down=2, Left=4, Right=8, Start=16, Back=32, LB=256, RB=512, A=4096, B=8192
    if (($Buttons -band 4096) -ne 0) { return "Activate" }
    if (($Buttons -band 8192) -ne 0) { return "Back" }
    if (($Buttons -band 256) -ne 0)  { return "PrevPage" }
    if (($Buttons -band 512) -ne 0)  { return "NextPage" }
    if (($Buttons -band 16) -ne 0)   { return "Launch" }
    if (($Buttons -band 1) -ne 0 -or $StickY -gt 16000)  { return "Up" }
    if (($Buttons -band 2) -ne 0 -or $StickY -lt -16000) { return "Down" }
    if (($Buttons -band 4) -ne 0 -or $StickX -lt -16000) { return "Left" }
    if (($Buttons -band 8) -ne 0 -or $StickX -gt 16000)  { return "Right" }
    ""
}

function Start-RebarGamepadNavigation($App) {
    if ([bool]$App.Headless -or -not [bool]$App.Settings.GamepadNavEnabled) { return }
    Initialize-XInputNative
    if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.XInputNative").Type) { return }
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(140)
    $App["GamepadLastAction"] = ""
    $timer.add_Tick({
        $a = Get-RebarApp
        if ($null -eq $a -or -not [bool]$a.Settings.GamepadNavEnabled) { return }
        if ($null -eq $a.Window -or -not $a.Window.IsActive) { return }
        if ($null -ne $a.Run -and $null -ne $a.Run.Process -and -not $a.Run.Process.HasExited) { return }
        $pad = New-Object Rebar.XINPUT_GAMEPAD
        if (-not [Rebar.XInputNative]::TryGetFirstState([ref]$pad)) { $a["GamepadLastAction"] = ""; return }
        $act = Get-GamepadActionFromButtons ([int]$pad.wButtons) ([int]$pad.sThumbLX) ([int]$pad.sThumbLY)
        if ($act -eq "" -or $act -eq [string]$a["GamepadLastAction"]) {
            if ($act -eq "") { $a["GamepadLastAction"] = "" }
            return
        }
        $a["GamepadLastAction"] = $act
        try {
            $order = @((Get-PageNames).Keys)
            $idx = [array]::IndexOf($order, [string]$a.Page)
            switch ($act) {
                "NextPage" { if ($idx -ge 0) { Show-Page $a $order[($idx + 1) % $order.Count] } }
                "PrevPage" { if ($idx -ge 0) { Show-Page $a $order[($idx - 1 + $order.Count) % $order.Count] } }
                "Down"     { $focused = [System.Windows.Input.Keyboard]::FocusedElement; if ($focused -is [System.Windows.UIElement]) { [void]$focused.MoveFocus((New-Object System.Windows.Input.TraversalRequest([System.Windows.Input.FocusNavigationDirection]::Next))) } }
                "Up"       { $focused = [System.Windows.Input.Keyboard]::FocusedElement; if ($focused -is [System.Windows.UIElement]) { [void]$focused.MoveFocus((New-Object System.Windows.Input.TraversalRequest([System.Windows.Input.FocusNavigationDirection]::Previous))) } }
                "Activate" { $focused = [System.Windows.Input.Keyboard]::FocusedElement; if ($focused -is [System.Windows.Controls.Primitives.ButtonBase]) { $peer = New-Object System.Windows.Automation.Peers.ButtonAutomationPeer($focused); $peer.Invoke() } }
            }
        } catch { }
    })
    $timer.Start()
    $App["GamepadTimer"] = $timer
}
