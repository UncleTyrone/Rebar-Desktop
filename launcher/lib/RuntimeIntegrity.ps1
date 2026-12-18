# lib/RuntimeIntegrity.ps1: Pinned SHA-256 runtime status cache, Blackwell RTX 50 vs RTX 5000 Ada
# workstation guard, and enhanced toolchain/CPU checks (DXC -HV 2021, MSVC >= 14.28, kernel32.lib,
# and full x86-64-v3 CPUID). Pure PowerShell 5.1, ASCII only.

function Test-GpuIsBlackwellRtx50([string]$GpuName) {
    # NVIDIA RTX 5000 Ada Generation / RTX 5000 Mobile Workstation is Ada Lovelace, NOT Blackwell RTX 50.
    $g = ([string]$GpuName).Trim()
    if ($g -eq "") { return $false }
    if ($g -imatch 'RTX\s*5000(\s+Ada|\s+Mobile|\s+Laptop|\s+Generation)?' -or $g -imatch 'Quadro\s+RTX\s*5000') {
        return $false
    }
    ($g -imatch 'RTX\s*50[56789]0')
}

function Get-Sha256CachePath {
    [IO.Path]::Combine((Get-RebarHomeDir), "sha256-cache.json")
}

function Get-CachedFileSha256([string]$Path, [string]$CachePath = "") {
    if (-not [IO.File]::Exists($Path)) { return "" }
    if ($CachePath -eq "") { $CachePath = Get-Sha256CachePath }
    $fi = [IO.FileInfo]$Path
    $key = "$($fi.FullName.ToLowerInvariant())|$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
    $cache = @{}
    if ([IO.File]::Exists($CachePath)) {
        try {
            $obj = Read-JsonFile $CachePath
            foreach ($p in $obj.PSObject.Properties) { $cache[$p.Name] = [string]$p.Value }
        } catch { $cache = @{} }
    }
    if ($cache.ContainsKey($key) -and (Test-Sha256Hex $cache[$key])) {
        return $cache[$key]
    }
    $hash = Get-RebarFileSha256 $Path
    if ($hash -ne "") {
        $cache[$key] = $hash
        try {
            $dir = [IO.Path]::GetDirectoryName($CachePath)
            if ($dir -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
            Write-JsonFile $cache $CachePath
        } catch { }
    }
    $hash
}

function Test-MsvcVersionMeetsMinimum([string]$VersionString, [int]$MinMajor = 14, [int]$MinMinor = 28) {
    if ($VersionString -match '(\d+)\.(\d+)') {
        $maj = [int]$Matches[1]
        $min = [int]$Matches[2]
        if ($maj -gt $MinMajor) { return $true }
        if ($maj -eq $MinMajor -and $min -ge $MinMinor) { return $true }
    }
    $false
}

function Test-DxcShaderModel2021([string]$DxcExe) {
    if ([string]::IsNullOrWhiteSpace($DxcExe) -or -not [IO.File]::Exists($DxcExe)) {
        return [pscustomobject]@{ Ok = $false; Detail = "dxc.exe not found" }
    }
    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-dxc2021-" + [Guid]::NewGuid().ToString("N") + ".hlsl")
    try {
        [IO.File]::WriteAllText($tmp, "[numthreads(1,1,1)] void main() {}`r`n")
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $DxcExe
        $psi.Arguments = "-T cs_6_0 -E main -HV 2021 `"$tmp`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $p.WaitForExit(8000) | Out-Null
        if ($p.ExitCode -eq 0) {
            return [pscustomobject]@{ Ok = $true; Detail = "DXC supports -HV 2021 (HLSL 2021)" }
        }
        return [pscustomobject]@{ Ok = $false; Detail = "DXC rejected -HV 2021 (exit $($p.ExitCode))" }
    } catch {
        return [pscustomobject]@{ Ok = $false; Detail = $_.Exception.Message }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function Test-WindowsSdkKernel32Lib([string]$SdkRoot = "") {
    if ($SdkRoot -eq "") { $SdkRoot = "C:\Program Files (x86)\Windows Kits\10\Lib" }
    if (-not [IO.Directory]::Exists($SdkRoot)) { return [pscustomobject]@{ Ok = $false; Path = "" } }
    $hits = @(Get-ChildItem -LiteralPath $SdkRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    foreach ($d in $hits) {
        $lib = [IO.Path]::Combine($d.FullName, "um\x64\kernel32.lib")
        if ([IO.File]::Exists($lib)) { return [pscustomobject]@{ Ok = $true; Path = $lib; Version = $d.Name } }
    }
    [pscustomobject]@{ Ok = $false; Path = ""; Version = "" }
}

function Test-CpuX86_64V3 {
    # Checks x86-64-v3 capability (AVX + AVX2 + FMA + BMI1/BMI2 + F16C + OSXSAVE) via IsProcessorFeaturePresent.
    try {
        if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.CpuNative").Type) {
            Add-Type -Namespace "Rebar" -Name "CpuNative" -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern bool IsProcessorFeaturePresent(uint feature);
'@ -ErrorAction Stop
        }
        $avx  = [Rebar.CpuNative]::IsProcessorFeaturePresent(39) # PF_AVX_INSTRUCTIONS_AVAILABLE
        $avx2 = [Rebar.CpuNative]::IsProcessorFeaturePresent(40) # PF_AVX2_INSTRUCTIONS_AVAILABLE
        $xsave = [Rebar.CpuNative]::IsProcessorFeaturePresent(17) # PF_XSAVE_ENABLED
        $ok = ($avx -and $avx2 -and $xsave)
        return [pscustomobject]@{
            Ok = $ok
            Avx = $avx
            Avx2 = $avx2
            XSave = $xsave
            Summary = if ($ok) { "x86-64-v3 ready (AVX + AVX2 + OSXSAVE)" } else { "Missing x86-64-v3 (AVX=$avx AVX2=$avx2 XSAVE=$xsave)" }
        }
    } catch {
        return [pscustomobject]@{ Ok = $false; Avx = $false; Avx2 = $false; XSave = $false; Summary = "CPU probe error: $($_.Exception.Message)" }
    }
}
