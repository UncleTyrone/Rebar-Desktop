# lib/DiscordRpc.ps1: Zero-dependency Discord Rich Presence client over
# \\.\pipe\discord-ipc-0..9 via inline C# NamedPipeClientStream. This is Rebar's fallback
# presence, used when GTA VI Rich Presence is not installed. Settings -> Integrations can
# turn the fallback on and set the application id.
# Pure PowerShell 5.1, ASCII only.

function Initialize-DiscordIpcNative {
    if ($null -ne ([System.Management.Automation.PSTypeName]"Rebar.DiscordIpc").Type) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.IO.Pipes;
using System.Text;

namespace Rebar {
public static class DiscordIpc {
    private static NamedPipeClientStream _pipe;

    public static byte[] BuildFrame(int opCode, string json) {
        byte[] payload = Encoding.UTF8.GetBytes(json ?? "");
        byte[] frame = new byte[8 + payload.Length];
        Array.Copy(BitConverter.GetBytes(opCode), 0, frame, 0, 4);
        Array.Copy(BitConverter.GetBytes(payload.Length), 0, frame, 4, 4);
        Array.Copy(payload, 0, frame, 8, payload.Length);
        return frame;
    }

    public static bool Connect(string appId) {
        Disconnect();
        if (string.IsNullOrWhiteSpace(appId)) return false;
        for (int i = 0; i < 10; i++) {
            try {
                var p = new NamedPipeClientStream(".", "discord-ipc-" + i, PipeDirection.InOut);
                p.Connect(150);
                byte[] hs = BuildFrame(0, "{\"v\":1,\"client_id\":\"" + appId.Trim() + "\"}");
                p.Write(hs, 0, hs.Length);
                p.Flush();
                _pipe = p;
                return true;
            } catch { }
        }
        return false;
    }

    public static bool SetActivity(int pid, string details, string state, long startUnix) {
        if (_pipe == null || !_pipe.IsConnected) return false;
        try {
            string escD = (details ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"");
            string escS = (state ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"");
            string nonce = Guid.NewGuid().ToString("N");
            string json = "{\"cmd\":\"SET_ACTIVITY\",\"args\":{\"pid\":" + pid +
                ",\"activity\":{\"details\":\"" + escD + "\",\"state\":\"" + escS +
                "\",\"timestamps\":{\"start\":" + startUnix + "}}},\"nonce\":\"" + nonce + "\"}";
            byte[] frame = BuildFrame(1, json);
            _pipe.Write(frame, 0, frame.Length);
            _pipe.Flush();
            return true;
        } catch {
            Disconnect();
            return false;
        }
    }

    public static void Disconnect() {
        try { if (_pipe != null) { _pipe.Dispose(); _pipe = null; } } catch { _pipe = null; }
    }
}
}
'@ -ErrorAction SilentlyContinue
}

function Test-ValidDiscordAppId([string]$AppId) {
    ([string]$AppId).Trim() -match '^\d{17,20}$'
}

function Build-DiscordIpcFrame([int]$OpCode, [string]$Json) {
    Initialize-DiscordIpcNative
    [Rebar.DiscordIpc]::BuildFrame($OpCode, $Json)
}

function Start-RebarDiscordPresence($Settings, [string]$StateText = "In Rebar Launcher", [string]$DetailsText = "") {
    if (-not [bool]$Settings.DiscordRpcEnabled) { return $false }
    $appId = ([string]$Settings.DiscordAppId).Trim()
    if (-not (Test-ValidDiscordAppId $appId)) { return $false }
    Initialize-DiscordIpcNative
    if (-not [Rebar.DiscordIpc]::Connect($appId)) { return $false }
    $det = if ($DetailsText -ne "") { $DetailsText } elseif ([bool]$Settings.DiscordShowBuild) { "Rebar $(Get-RebarVersion) (pure vodka)" } else { "Playing" }
    $nowUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    [Rebar.DiscordIpc]::SetActivity($PID, $det, $StateText, $nowUnix)
}

function Stop-RebarDiscordPresence {
    if ($null -ne ([System.Management.Automation.PSTypeName]"Rebar.DiscordIpc").Type) {
        [Rebar.DiscordIpc]::Disconnect()
    }
}

# ---------------------------------------------------------------- GTA VI Rich Presence (PortWatch)

function Get-GtaViRichPresenceHome {
    if (-not [string]::IsNullOrWhiteSpace($env:REBAR_GTA6_RPC_HOME)) { return [string]$env:REBAR_GTA6_RPC_HOME }
    [IO.Path]::Combine([Environment]::GetFolderPath("LocalApplicationData"), "GTA6-Discord-RPC")
}

function Get-GtaViRichPresenceStartupPath {
    if (-not [string]::IsNullOrWhiteSpace($env:REBAR_GTA6_RPC_STARTUP)) { return [string]$env:REBAR_GTA6_RPC_STARTUP }
    [IO.Path]::Combine([Environment]::GetFolderPath("Startup"), "GTA6-Discord-RPC.vbs")
}

function Get-GtaViRichPresenceStatus([string]$RebarExe = "") {
    $homeDir = Get-GtaViRichPresenceHome
    $bridge = [IO.Path]::Combine($homeDir, "gta6_rpc.exe")
    $bridgePresent = [IO.File]::Exists($bridge) -or [IO.File]::Exists($bridge + ".off")
    $exeDir = if ($RebarExe -ne "" -and [IO.File]::Exists($RebarExe)) { [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($RebarExe)) } else { "" }
    $storeScript = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "discord_rpc.luau")
    $exeScript = if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "scripts", "discord_rpc.luau") } else { "" }
    $scriptInstalled = ([IO.File]::Exists($storeScript)) -or [IO.File]::Exists($storeScript + ".off") -or ($exeScript -ne "" -and ([IO.File]::Exists($exeScript) -or [IO.File]::Exists($exeScript + ".off")))
    $prereq = Get-ModPrerequisitesStatus $RebarExe
    $viseInstalled = [bool]$prereq.ViseInstalled
    # The AppData bridge can outlive an uninstall. Rich Presence is installed when
    # that bridge, the VISE script in Rebar\mods, and VISE itself are present.
    $installed = ($bridgePresent -and $scriptInstalled -and $viseInstalled)
    $running = $false
    try { $running = @(Get-Process -Name "gta6_rpc" -ErrorAction SilentlyContinue).Count -gt 0 } catch { $running = $false }
    [pscustomobject]@{
        Installed       = $installed
        BridgePresent   = $bridgePresent
        BridgePath      = $bridge
        HomeDir         = $homeDir
        ViseInstalled   = $viseInstalled
        ScriptInstalled = $scriptInstalled
        Running         = $running
        NeedsBuild      = ($exeDir -eq "")
        ProjectUrl      = "https://portwatch-vi.xyz/mods/#gta-vi-rich-presence"
        SourceUrl       = "https://github.com/michaelpopi1/GTA-VI-Rich-Presence"
    }
}

function Test-GtaViRichPresenceInstalled([string]$RebarExe = "") {
    [bool](Get-GtaViRichPresenceStatus $RebarExe).Installed
}

function Stop-GtaViRichPresenceBridge {
    try {
        Get-Process -Name "gta6_rpc" -ErrorAction SilentlyContinue | ForEach-Object {
            try { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue } catch { }
        }
    } catch { }
}

function Start-GtaViRichPresenceBridge {
    $bridge = [IO.Path]::Combine((Get-GtaViRichPresenceHome), "gta6_rpc.exe")
    if (-not [IO.File]::Exists($bridge)) { return $false }
    if (@(Get-Process -Name "gta6_rpc" -ErrorAction SilentlyContinue).Count -gt 0) { return $true }
    try {
        Start-Process -FilePath $bridge -WorkingDirectory (Get-GtaViRichPresenceHome) -WindowStyle Hidden | Out-Null
        return $true
    } catch { return $false }
}

function Set-GtaViRichPresenceConfig([string]$ConfigPath, [string]$ViseJson, [string]$DataDir) {
    $cfg = $null
    if ([IO.File]::Exists($ConfigPath)) {
        try { $cfg = [IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json } catch { $cfg = $null }
    }
    if ($null -eq $cfg) { $cfg = [pscustomobject]@{} }
    if ($null -eq $cfg.paths) { $cfg | Add-Member -NotePropertyName paths -NotePropertyValue ([pscustomobject]@{}) -Force }
    $cfg.paths | Add-Member -NotePropertyName vise_json -NotePropertyValue $ViseJson -Force
    if ($DataDir -ne "") { $cfg.paths | Add-Member -NotePropertyName larp_data_dir -NotePropertyValue $DataDir -Force }
    $names = @()
    if ($null -ne $cfg.process_names) { $names = @($cfg.process_names | ForEach-Object { [string]$_ }) }
    if ($names -notcontains "rebar.exe") { $names += "rebar.exe" }
    $cfg | Add-Member -NotePropertyName process_names -NotePropertyValue $names -Force
    $json = ($cfg | ConvertTo-Json -Depth 8) + [Environment]::NewLine
    [IO.File]::WriteAllText($ConfigPath, $json, (New-Object System.Text.UTF8Encoding $false))
}

function Install-GtaViRichPresenceFromPackage([string]$PackagePath, [string]$RebarExe, [string]$DataDir = "", [string]$Version = "", [switch]$NoStart) {
    if (-not [IO.File]::Exists($PackagePath)) { throw "GTA VI Rich Presence package not found." }
    if ([string]::IsNullOrWhiteSpace($RebarExe) -or -not [IO.File]::Exists($RebarExe)) {
        throw "Select a Rebar build first so GTA VI Rich Presence and VISE know where to install."
    }
    $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($RebarExe))
    $scriptsDir = Get-RebarScriptsStoreDir
    $homeDir = Get-GtaViRichPresenceHome
    [void][IO.Directory]::CreateDirectory($homeDir)
    [void][IO.Directory]::CreateDirectory($scriptsDir)
    Stop-GtaViRichPresenceBridge

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)
    $installed = New-Object System.Collections.Generic.List[string]
    $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-gta6rpc-" + [Guid]::NewGuid().ToString("N"))
    [void][IO.Directory]::CreateDirectory($stage)
    try {
        $wanted = @{
            "gta6_rpc.exe" = [IO.Path]::Combine($homeDir, "gta6_rpc.exe")
            "places.json" = [IO.Path]::Combine($homeDir, "places.json")
            "map_regions.json" = [IO.Path]::Combine($homeDir, "map_regions.json")
            "vehicles.json" = [IO.Path]::Combine($homeDir, "vehicles.json")
            "radio_tracks.json" = [IO.Path]::Combine($homeDir, "radio_tracks.json")
            "config.json" = [IO.Path]::Combine($homeDir, "config.json")
            "discord_rpc.luau" = [IO.Path]::Combine($scriptsDir, "discord_rpc.luau")
        }
        foreach ($entry in $zip.Entries) {
            if ([string]::IsNullOrEmpty($entry.Name)) { continue }
            if (-not (Test-SafeZipEntryName $entry.FullName $false)) { throw "Blocked unsafe archive entry: $($entry.FullName)" }
            $leaf = $entry.Name
            if (-not $wanted.ContainsKey($leaf)) { continue }
            if ($leaf -eq "config.json" -and [IO.File]::Exists($wanted[$leaf])) { continue }
            $tmpOut = [IO.Path]::Combine($stage, $leaf)
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
            if ($leaf -eq "gta6_rpc.exe" -and -not (Test-Pe64Binary $tmpOut)) { throw "The Rich Presence package did not contain a valid Windows program." }
            [IO.File]::Copy($tmpOut, $wanted[$leaf], $true)
            $installed.Add($wanted[$leaf])
        }
    } finally {
        $zip.Dispose()
        try { [IO.Directory]::Delete($stage, $true) } catch { }
    }
    if (-not [IO.File]::Exists([IO.Path]::Combine($homeDir, "gta6_rpc.exe"))) { throw "The Rich Presence package did not contain gta6_rpc.exe." }
    if (-not [IO.File]::Exists([IO.Path]::Combine($scriptsDir, "discord_rpc.luau"))) { throw "The Rich Presence package did not contain the VISE script." }

    $viseJson = [IO.Path]::Combine($exeDir, "scripts", ".data", "discord_rpc.json")
    Set-GtaViRichPresenceConfig ([IO.Path]::Combine($homeDir, "config.json")) $viseJson $DataDir

    $startup = Get-GtaViRichPresenceStartupPath
    $startupDir = [IO.Path]::GetDirectoryName($startup)
    if ($startupDir -ne "") { [void][IO.Directory]::CreateDirectory($startupDir) }
    $bridgeQuoted = '"' + [IO.Path]::Combine($homeDir, "gta6_rpc.exe") + '"'
    $vbs = "Set WshShell = CreateObject(""WScript.Shell"")`r`nWshShell.Run $bridgeQuoted, 0, False`r`n"
    [IO.File]::WriteAllText($startup, $vbs, [System.Text.Encoding]::ASCII)
    $installed.Add($startup)

    [void](Save-ModManifest "gta-vi-rich-presence" "GTA VI Rich Presence" $Version "portwatch" $installed.ToArray() $homeDir $false)
    Sync-RebarManagedMods $RebarExe
    if (-not $NoStart) { [void](Start-GtaViRichPresenceBridge) }
    [pscustomobject]@{ HomeDir = $homeDir; Files = $installed.ToArray(); Version = $Version }
}

function Install-GtaViRichPresence([string]$RebarExe, [string]$DataDir = "") {
    if ([string]::IsNullOrWhiteSpace($RebarExe) -or -not [IO.File]::Exists($RebarExe)) {
        throw "Select a Rebar build first so GTA VI Rich Presence and VISE know where to install."
    }
    [void](Install-VisePrerequisite $RebarExe)
    $mod = [pscustomobject]@{
        Repo = "michaelpopi1/GTA-VI-Rich-Presence"
        Host = "github.com"
        ApiType = "github"
        AssetPattern = '(?i)^gta6-discord-rpc-windows-x64\.zip$'
    }
    $asset = Get-ModReleaseAsset $mod
    if ($null -eq $asset) { throw "No Windows package was found for GTA VI Rich Presence." }
    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-gta6rpc-" + [Guid]::NewGuid().ToString("N") + ".zip")
    try {
        Invoke-WebRequest -Uri $asset.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        if ([string]$asset.Sha256 -ne "") {
            $actual = Get-RebarFileSha256 $tmp
            if (-not $actual.Equals([string]$asset.Sha256, [StringComparison]::OrdinalIgnoreCase)) { throw "SHA-256 mismatch for GTA VI Rich Presence." }
        }
        return (Install-GtaViRichPresenceFromPackage $tmp $RebarExe $DataDir ([string]$asset.Tag))
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function Uninstall-GtaViRichPresence {
    Stop-GtaViRichPresenceBridge
    $removed = Remove-InstalledModByManifest "gta-vi-rich-presence"
    $startup = Get-GtaViRichPresenceStartupPath
    if ([IO.File]::Exists($startup)) { try { [IO.File]::Delete($startup); $removed++ } catch { } }
    $storeScript = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "discord_rpc.luau")
    if ([IO.File]::Exists($storeScript)) { try { [IO.File]::Delete($storeScript); $removed++ } catch { } }
    try {
        $app = Get-RebarApp
        if ($null -ne $app -and $null -ne $app.Settings) {
            $exe = [string]$app.Settings.Exe
            if ($exe -ne "" -and [IO.File]::Exists($exe)) {
                $deployed = [IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($exe)), "scripts", "discord_rpc.luau")
                if ([IO.File]::Exists($deployed)) { try { [IO.File]::Delete($deployed); $removed++ } catch { } }
            }
        }
    } catch { }
    $removed
}
