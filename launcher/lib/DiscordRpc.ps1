# lib/DiscordRpc.ps1: Zero-dependency configurable Discord Rich Presence client over
# \\.\pipe\discord-ipc-0..9 via inline C# NamedPipeClientStream. Disabled by default until
# the user provides their own Discord Application ID in Settings -> Social & Shortcuts.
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
