# common.ps1 - shared helpers for the Rebar .bat launcher (dot-sourced by the
# other scripts in this folder). Windows PowerShell 5.1, ASCII only.

function Get-FullDir {
    # Normalised folder path without a trailing backslash (a drive root keeps one).
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $p = $Path.Trim().Trim('"').Trim()
    if ($p -eq '') { return '' }
    try { $p = [IO.Path]::GetFullPath($p) } catch { return $p.TrimEnd('\') }
    if ($p.Length -gt 3) { $p = $p.TrimEnd('\') }
    return $p
}

function ConvertTo-SetLine {
    # One line of a temp .cmd that sets (or, with a $null/empty value, clears)
    # an environment variable. The file is read by cmd.exe as a batch file with
    # delayed expansion OFF, so only the percent sign needs doubling. Everything
    # sits inside set "NAME=value", so & ^ ( ) and spaces are literal.
    param([string]$Name, [AllowNull()][string]$Value)
    if ($Name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw "bad variable name: $Name" }
    if ($null -eq $Value) { $Value = '' }
    if ($Value -match '["\r\n]') { throw "value of $Name contains a quote or a line break" }
    return ('set "' + $Name + '=' + $Value.Replace('%', '%%') + '"')
}

function Write-SetCmd {
    # $Pairs: a list of @{ Name = ..; Value = .. }. UTF-8 without BOM, CRLF.
    # The .bat switches the console to code page 65001 while it calls the file,
    # so non-ASCII folder names survive.
    param([string]$Path, $Pairs)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('@echo off')
    foreach ($p in $Pairs) {
        try { $lines.Add((ConvertTo-SetLine $p.Name $p.Value)) }
        catch { Write-Host ('WARNING: ' + $_.Exception.Message + ' (not applied)') }
    }
    $text = ($lines -join "`r`n") + "`r`n"
    [IO.File]::WriteAllText($Path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Split-ArgString {
    # Splits a command-line fragment into tokens: spaces separate, double
    # quotes group (and are removed).
    param([string]$Text)
    $out = New-Object System.Collections.Generic.List[string]
    $cur = New-Object System.Text.StringBuilder
    $inq = $false
    $has = $false
    foreach ($ch in $Text.ToCharArray()) {
        if ($ch -eq '"') { $inq = -not $inq; $has = $true; continue }
        if ((-not $inq) -and ($ch -eq ' ' -or $ch -eq "`t")) {
            if ($has -or $cur.Length -gt 0) { $out.Add($cur.ToString()); [void]$cur.Clear(); $has = $false }
            continue
        }
        [void]$cur.Append($ch)
    }
    if ($has -or $cur.Length -gt 0) { $out.Add($cur.ToString()) }
    return , $out.ToArray()
}

function Read-GameDirFile {
    # Reads game-dir.txt tolerantly: BOM (UTF-8 / UTF-16), CRLF or LF, blank
    # lines, trailing spaces, surrounding quotes, a trailing backslash.
    # Returns $null when the file is missing or holds no path.
    param([string]$File)
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return $null }
    $bytes = [IO.File]::ReadAllBytes($File)
    if ($bytes.Length -eq 0) { return '' }
    $enc = $null
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = New-Object System.Text.UTF8Encoding($false); $bytes = $bytes[3..($bytes.Length - 1)] }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = [Text.Encoding]::Unicode; $bytes = $bytes[2..($bytes.Length - 1)] }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $enc = [Text.Encoding]::BigEndianUnicode; $bytes = $bytes[2..($bytes.Length - 1)] }
    else {
        # No BOM: UTF-8 when it decodes cleanly, else the ANSI code page.
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        try { [void]$strict.GetString($bytes); $enc = New-Object System.Text.UTF8Encoding($false) }
        catch { $enc = [Text.Encoding]::Default }
    }
    $text = $enc.GetString($bytes)
    foreach ($line in ($text -split "`r?`n")) {
        $t = $line.Trim().Trim([char]0xFEFF).Trim()
        $t = $t.Trim('"').Trim()
        if ($t -ne '') {
            if ($t.Length -gt 3) { $t = $t.TrimEnd('\') }
            return $t
        }
    }
    return ''
}

function Invoke-Capture {
    # Runs a program, returns @{ Code; Out } (stdout + stderr). Kills it after
    # $TimeoutMs. Never throws.
    param([string]$Exe, [string[]]$ArgList = @(), [int]$TimeoutMs = 20000)
    $res = @{ Code = -1; Out = '' }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $psi.Arguments = (($ArgList | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $so = $p.StandardOutput.ReadToEndAsync()
        $se = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) { try { $p.Kill() } catch { } ; $res.Out = 'timed out'; return $res }
        $p.WaitForExit()
        $res.Code = $p.ExitCode
        $res.Out = (($so.Result + "`n" + $se.Result).Trim())
    } catch {
        $res.Out = $_.Exception.Message
    }
    return $res
}

function Get-NvState {
    # Asks "rebar.exe nv-profile" (read only, needs no admin) for the shader
    # heap status. State: set | notset | unavailable.
    param([string]$Exe)
    $r = @{ State = 'unavailable'; Line = ''; Mb = 0 }
    if (-not $Exe -or -not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $r }
    $c = Invoke-Capture -Exe $Exe -ArgList @('nv-profile') -TimeoutMs 20000
    $first = ''
    foreach ($l in ($c.Out -split "`r?`n")) { if ($l.Trim() -ne '') { $first = $l.Trim(); break } }
    $r.Line = ($first -replace '"', "'")
    if ($c.Code -eq 2) { $r.State = 'notset'; return $r }
    if ($c.Code -ne 0) { $r.State = 'unavailable'; return $r }
    if ($c.Out -match 'not set|needs administrator rights') { $r.State = 'notset'; return $r }
    if ($c.Out -match 'shader heap\s+(\d+)\s*MiB') { $r.State = 'set'; $r.Mb = [int]$Matches[1]; return $r }
    if ($c.Out -match 'shader heap setting (?:is set|written)') { $r.State = 'set'; $r.Mb = 2048; return $r }
    $r.State = 'notset'
    return $r
}

function Test-IsAdmin {
    if ($env:RBAT_TEST_ADMIN -eq '1') { return $true }
    if ($env:RBAT_TEST_ADMIN -eq '0') { return $false }
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}
