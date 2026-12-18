<#
.SYNOPSIS
  Tells which kind of gamepad is connected: Xbox, PlayStation, both, other, none.

.DESCRIPTION
  Exit codes: 0 none found, 10 Xbox, 11 PlayStation, 12 both, 13 other/unknown.

  Looks at the devices that are PRESENT now, by hardware id first (vendor and
  product ids do not depend on the Windows display language), then by name as a
  second clue:
    * Sony      VID 054C: DualSense 0CE6, DualSense Edge 0DF2, DualShock 4
                05C4 / 09CC, USB wireless adapter 0BA0; USB, HID and Bluetooth
                forms (VID_054C and VID&0002054C).
    * Microsoft VID 045E game controllers (known product ids, or XInput /
                Xbox / controller in the name or an IG_ XInput interface).
    * XInput    slots 0-3 (xinput1_4.dll) and the winmm joystick list (it reports
                vendor and product id of every connected game controller).
  Headsets, keyboards, mice, hubs, receivers and radios are ignored. When the
  PnP module or WMI is missing, the next source is tried (Get-PnpDevice,
  Get-CimInstance, Get-WmiObject, pnputil, the registry's USB / HID keys).

  Third-party pads (8BitDo, Logitech, ...) are reported as "other": they are not
  guessed. A pad that only shows up as XInput with a non-Microsoft id is "other
  (XInput)", normally fine as Xbox.

  -Json <file>   writes the devices and the result as JSON.
  -Quiet         prints nothing but the verdict line.
  Test hook: the environment variable RBAT_TEST_DEVICES (or -FakeDevices) names
  a text file that replaces the real scan. One device per line, tab separated:
    PNP <tab> InstanceId <tab> Name <tab> Class
    JOY <tab> VIDhex <tab> PIDhex <tab> Name
    XINPUT <tab> slot
    NOPNP        (pretend no PnP source works)
#>
param(
    [string]$FakeDevices = $env:RBAT_TEST_DEVICES,
    [string]$Json,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'

# ---- classification --------------------------------------------------------

$sonyPads = @{ '0CE6' = 'DualSense'; '0DF2' = 'DualSense Edge'; '05C4' = 'DualShock 4'; '09CC' = 'DualShock 4'; '0BA0' = 'DualShock 4 USB wireless adapter' }
$msPads = @('028E', '028F', '02A0', '02A1', '02D1', '02DD', '02E0', '02E3', '02EA', '02FD', '02FF', '0B00', '0B05', '0B0A', '0B12', '0B13', '0B20', '0B21', '0B22')
# Microsoft receivers / dongles: present without any pad, so not a pad.
$msDongles = @('0291', '02C6', '02E6', '02FE', '0719', '0B1A')
$notPadName = 'headset|headphone|pulse|keyboard|mouse|mice|hub|receiver|dongle|radio|speaker|microphone|audio|camera|webcam|adapter|dock|printer|storage|chat|virtual|emulation|synthetic|enumerator|\bbus\b|driver|enhanced|vigem|nefarius|vibeshine|dummy'
$notPadClass = '^(Keyboard|Mouse|USB|Bluetooth|AudioEndpoint|MEDIA|Camera|Image|Net|SoftwareDevice|System|Monitor|DiskDrive|Printer)$'
$padClass = '^(HIDClass|HID|XnaComposite|XboxComposite|XboxGip|Joystick|)$'
$padName = 'game ?controller|gamepad|game ?pad|joystick|8bitdo|steam controller|wireless controller|pro controller|xbox|xinput|dualsense|dualshock'

function Get-Ids([string]$text) {
    $r = @{ Vid = $null; Pid = $null; Xi = $false }
    if ($text -match '(?i)VID[_&](?:0002)?([0-9A-F]{4})') { $r.Vid = $Matches[1].ToUpperInvariant() }
    if ($text -match '(?i)PID[_&]([0-9A-F]{4})') { $r.Pid = $Matches[1].ToUpperInvariant() }
    if ($text -match '(?i)&IG_[0-9A-F]{2}') { $r.Xi = $true }
    return $r
}

function Get-Kind([string]$Vid, [string]$Prod, [string]$Name, [string]$Class, [bool]$Xi) {
    # returns @{ Kind = xbox|playstation|other|ignore; Label = .. }
    $nm = if ($Name) { $Name } else { '' }
    $cl = if ($Class) { $Class } else { '' }
    $ign = @{ Kind = 'ignore'; Label = $nm }
    if ($Vid -eq '054C') {
        # Sony: known pad ids first (the id is what counts, not the name).
        if ($Prod -and $sonyPads.ContainsKey($Prod)) { return @{ Kind = 'playstation'; Label = $sonyPads[$Prod] } }
        if ($nm -match "(?i)$notPadName" -or $cl -match $notPadClass) { return $ign }
        if ($nm -match '(?i)wireless controller|dualsense|dualshock|gamepad|game controller') { return @{ Kind = 'playstation'; Label = $nm } }
        return $ign
    }
    if ($Vid -eq '045E') {
        if ($Prod -and ($msDongles -contains $Prod)) { return $ign }
        if ($Prod -and ($msPads -contains $Prod)) { return @{ Kind = 'xbox'; Label = $(if ($nm) { $nm } else { 'Xbox controller' }) } }
        if ($nm -match "(?i)$notPadName" -and $nm -notmatch '(?i)controller') { return $ign }
        if ($cl -match $notPadClass -and $cl -ne 'USB') { return $ign }
        if ($Xi -or $nm -match '(?i)xbox|xinput|game controller|gamepad' -or $cl -match '^(XnaComposite|XboxComposite|XboxGip)') {
            return @{ Kind = 'xbox'; Label = $(if ($nm) { $nm } else { 'Xbox controller' }) }
        }
        return $ign
    }
    # Other vendors: only things that look like a game controller.
    if ($nm -match '(?i)\bxbox\b' -and $nm -notmatch "(?i)$notPadName" -and $cl -notmatch $notPadClass) { return @{ Kind = 'xbox'; Label = $nm } }
    if ($Xi) { return @{ Kind = 'other'; Label = $(if ($nm) { $nm } else { 'XInput controller' }) + ' (XInput)' } }
    if ($nm -match "(?i)$padName" -and $cl -match $padClass -and $nm -notmatch "(?i)$notPadName") { return @{ Kind = 'other'; Label = $nm } }
    return $ign
}
# ---- sources ---------------------------------------------------------------

$devices = New-Object System.Collections.Generic.List[object]
$pnpOk = $false
$xinputSlots = 0

function Add-Pnp([string]$InstanceId, [string]$Name, [string]$Class) {
    # A paired Bluetooth pad keeps its BTHENUM service nodes while switched off:
    # only its HID node (or USB node, or XInput / winmm) proves it is connected.
    if ($InstanceId -match '(?i)^(BTHENUM|BTH|BTHLE|BTHLEDEVICE)\\') { return }
    $ids = Get-Ids $InstanceId
    if (-not $ids.Vid) { $ids2 = Get-Ids $Name; if ($ids2.Vid) { $ids = $ids2 } }
    $k = Get-Kind $ids.Vid $ids.Pid $Name $Class $ids.Xi
    if ($k.Kind -ne 'ignore') {
        $devices.Add([pscustomobject]@{ Kind = $k.Kind; Source = 'pnp'; Id = $InstanceId; Name = $k.Label; Vid = $ids.Vid; Pid = $ids.Pid })
    }
}

function Read-PnpDevices {
    # Present devices only. Returns $true when some source answered.
    $got = $false
    try {
        if (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue) {
            $list = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
            foreach ($d in $list) { Add-Pnp ([string]$d.InstanceId) ([string]$d.FriendlyName) ([string]$d.Class) }
            if ($list.Count -gt 0) { return $true }
        }
    } catch { }
    try {
        if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
            $list = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop)
            foreach ($d in $list) {
                if ($d.Status -eq 'Unknown') { continue }
                Add-Pnp ([string]$d.PNPDeviceID) ([string]$d.Name) ([string]$d.PNPClass)
            }
            if ($list.Count -gt 0) { return $true }
        }
    } catch { }
    try {
        if (Get-Command Get-WmiObject -ErrorAction SilentlyContinue) {
            $list = @(Get-WmiObject -Class Win32_PnPEntity -ErrorAction Stop)
            foreach ($d in $list) {
                if ($d.Status -eq 'Unknown') { continue }
                Add-Pnp ([string]$d.PNPDeviceID) ([string]$d.Name) ([string]$d.PNPClass)
            }
            if ($list.Count -gt 0) { return $true }
        }
    } catch { }
    try {
        # pnputil (Windows 10 2004 and later): the labels are localised, the ids are not.
        $out = & pnputil.exe /enum-devices /connected 2>$null
        if ($LASTEXITCODE -eq 0 -and $out) {
            $seen = @{}
            foreach ($l in $out) {
                foreach ($mm in [regex]::Matches([string]$l, '(?i)[A-Z]+\\[^\s]*VID[_&][0-9A-F]{4,8}[^\s]*')) {
                    $id = $mm.Value
                    if (-not $seen.ContainsKey($id)) { $seen[$id] = $true; Add-Pnp $id '' '' }
                }
            }
            return $true
        }
    } catch { }
    return $got
}

function Read-Winmm {
    $code = @'
using System;
using System.Runtime.InteropServices;
public static class RbatWinmm {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct JOYCAPS {
    public ushort wMid; public ushort wPid;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szPname;
    public uint wXmin, wXmax, wYmin, wYmax, wZmin, wZmax, wNumButtons, wPeriodMin, wPeriodMax, wRmin, wRmax, wUmin, wUmax, wVmin, wVmax, wCaps, wMaxAxes, wNumAxes, wMaxButtons;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szRegKey;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szOEMVxD;
  }
  [StructLayout(LayoutKind.Sequential)]
  public struct JOYINFOEX { public uint dwSize, dwFlags, dwXpos, dwYpos, dwZpos, dwRpos, dwUpos, dwVpos, dwButtons, dwButtonNumber, dwPOV, dwReserved1, dwReserved2; }
  [DllImport("winmm.dll")] public static extern uint joyGetNumDevs();
  [DllImport("winmm.dll", CharSet = CharSet.Unicode)] public static extern uint joyGetDevCapsW(UIntPtr id, ref JOYCAPS caps, uint size);
  [DllImport("winmm.dll")] public static extern uint joyGetPosEx(uint id, ref JOYINFOEX info);
  public static string[] List() {
    var res = new System.Collections.Generic.List<string>();
    uint n = joyGetNumDevs(); if (n > 16) n = 16;
    for (uint i = 0; i < n; i++) {
      JOYINFOEX info = new JOYINFOEX(); info.dwSize = (uint)Marshal.SizeOf(typeof(JOYINFOEX)); info.dwFlags = 0xFF;
      if (joyGetPosEx(i, ref info) != 0) continue;
      JOYCAPS caps = new JOYCAPS();
      if (joyGetDevCapsW((UIntPtr)i, ref caps, (uint)Marshal.SizeOf(typeof(JOYCAPS))) != 0) continue;
      res.Add(caps.wMid.ToString("X4") + "|" + caps.wPid.ToString("X4") + "|" + caps.szPname);
    }
    return res.ToArray();
  }
}
public static class RbatXInput {
  [StructLayout(LayoutKind.Sequential)] public struct STATE { public uint packet; public ushort buttons; public byte lt, rt; public short lx, ly, rx, ry; }
  [DllImport("xinput1_4.dll", EntryPoint = "XInputGetState")] static extern uint Get14(uint i, ref STATE s);
  [DllImport("xinput9_1_0.dll", EntryPoint = "XInputGetState")] static extern uint Get91(uint i, ref STATE s);
  public static int Count() {
    int c = 0;
    for (uint i = 0; i < 4; i++) {
      STATE s = new STATE(); uint r;
      try { r = Get14(i, ref s); } catch { try { r = Get91(i, ref s); } catch { return c; } }
      if (r == 0) c++;
    }
    return c;
  }
}
'@
    try {
        if (-not ('RbatWinmm' -as [type])) { Add-Type -TypeDefinition $code -Language CSharp -ErrorAction Stop }
        foreach ($e in [RbatWinmm]::List()) {
            $p = $e.Split('|', 3)
            $k = Get-Kind $p[0] $p[1] $p[2] 'Joystick' $false
            if ($k.Kind -eq 'ignore' -and $p[0] -ne '054C' -and $p[0] -ne '045E') { $k = @{ Kind = 'other'; Label = $p[2] } }
            if ($k.Kind -ne 'ignore') {
                $devices.Add([pscustomobject]@{ Kind = $k.Kind; Source = 'winmm'; Id = ('VID_' + $p[0] + '&PID_' + $p[1]); Name = $k.Label; Vid = $p[0]; Pid = $p[1] })
            }
        }
        $script:xinputSlots = [RbatXInput]::Count()
    } catch { }
}

if ($FakeDevices) {
    if (-not (Test-Path -LiteralPath $FakeDevices)) { Write-Host ('ERROR: test device list not found: ' + $FakeDevices); exit 1 }
    $pnpOk = $true
    foreach ($l in [IO.File]::ReadAllLines($FakeDevices)) {
        if ($l.Trim() -eq '' -or $l.StartsWith('#')) { continue }
        $f = $l.Split("`t")
        switch ($f[0]) {
            'PNP' { Add-Pnp $f[1] $f[2] $(if ($f.Count -gt 3) { $f[3] } else { '' }) }
            'JOY' {
                $k = Get-Kind $f[1] $f[2] $f[3] 'Joystick' $false
                if ($k.Kind -eq 'ignore' -and $f[1] -ne '054C' -and $f[1] -ne '045E') { $k = @{ Kind = 'other'; Label = $f[3] } }
                if ($k.Kind -ne 'ignore') { $devices.Add([pscustomobject]@{ Kind = $k.Kind; Source = 'winmm'; Id = ('VID_' + $f[1] + '&PID_' + $f[2]); Name = $k.Label; Vid = $f[1]; Pid = $f[2] }) }
            }
            'XINPUT' { $xinputSlots++ }
            'NOPNP' { $pnpOk = $false }
        }
    }
} else {
    $pnpOk = Read-PnpDevices
    Read-Winmm
}

# An XInput pad with no PnP match: an unknown XInput pad (or, when no PnP
# source worked at all, most likely an Xbox pad).
$hasKnown = ($devices | Where-Object { $_.Kind -in @('xbox', 'playstation') } | Measure-Object).Count -gt 0
$hasXboxish = ($devices | Where-Object { $_.Kind -eq 'xbox' } | Measure-Object).Count -gt 0
if ($xinputSlots -gt 0 -and -not $hasXboxish) {
    if ($pnpOk) {
        if (-not (($devices | Where-Object { $_.Kind -eq 'other' } | Measure-Object).Count -gt 0)) {
            $devices.Add([pscustomobject]@{ Kind = 'other'; Source = 'xinput'; Id = 'XInput'; Name = 'XInput controller (not identified)'; Vid = $null; Pid = $null })
        }
    } else {
        $devices.Add([pscustomobject]@{ Kind = 'xbox'; Source = 'xinput'; Id = 'XInput'; Name = 'XInput controller'; Vid = $null; Pid = $null })
    }
}

# De-duplicate by kind + name + vid/pid (the same pad shows up in several sources).
$uniq = @{}
$final = New-Object System.Collections.Generic.List[object]
foreach ($d in $devices) {
    $key = $d.Kind + '|' + $d.Vid + '|' + $d.Pid + '|' + $(if ($d.Vid) { '' } else { $d.Name })
    if (-not $uniq.ContainsKey($key)) { $uniq[$key] = $true; $final.Add($d) }
}

$xbox = @($final | Where-Object { $_.Kind -eq 'xbox' }).Count
$ps = @($final | Where-Object { $_.Kind -eq 'playstation' }).Count
$other = @($final | Where-Object { $_.Kind -eq 'other' }).Count

$code = 0; $verdict = 'none'
if ($xbox -gt 0 -and $ps -gt 0) { $code = 12; $verdict = 'both' }
elseif ($xbox -gt 0) { $code = 10; $verdict = 'xbox' }
elseif ($ps -gt 0) { $code = 11; $verdict = 'playstation' }
elseif ($other -gt 0) { $code = 13; $verdict = 'other' }

if (-not $Quiet) {
    foreach ($d in $final) {
        $kindLabel = switch ($d.Kind) { 'xbox' { 'Xbox' } 'playstation' { 'PlayStation' } default { 'other' } }
        Write-Host ('  found: ' + $kindLabel + ' - ' + $d.Name + $(if ($d.Vid) { ' [' + $d.Vid + ':' + $d.Pid + ']' } else { '' }))
    }
    if (-not $pnpOk -and -not $FakeDevices) { Write-Host '  (the Windows device list could not be read; only XInput / game controller probes were used)' }
}
Write-Host ('RESULT: ' + $verdict)

if ($Json) {
    $obj = [ordered]@{ result = $verdict; code = $code; devices = @($final | ForEach-Object { [ordered]@{ kind = $_.Kind; source = $_.Source; id = $_.Id; name = $_.Name; vid = $_.Vid; pid = $_.Pid } }) }
    [IO.File]::WriteAllText($Json, ($obj | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
}
exit $code
