# tests/TestHelpers.ps1: a small test runner and assertions for Rebar.ps1 -SelfTest, so the
# tests need no Pester. Each tests\*.Tests.ps1 is a plain script run in its own scope; it calls
# the Assert-* functions below and New-TempDir for scratch folders (removed after each file).
#
# The runner keeps its results in $RebarTestLog and $RebarTestTemp, local to
# Invoke-RebarTests; the assertions find them through PowerShell's dynamic scoping because
# every test file runs below that function.

function Invoke-RebarTests([string]$TestsDir, [string]$AppRoot) {
    # Runs every *.Tests.ps1 in $TestsDir in name order and prints the results. Returns
    # Passed, Failed and the failure lines.
    $RebarTestLog = New-Object System.Collections.Generic.List[object]
    $RebarTestTemp = New-Object System.Collections.Generic.List[string]
    $RebarAppRoot = $AppRoot
    $prevModsRoot = $env:REBAR_MODS_ROOT
    $testModsRoot = Join-Path $env:TEMP ("rebar-selftest-mods-" + [guid]::NewGuid().ToString("n"))
    [void][IO.Directory]::CreateDirectory($testModsRoot)
    $env:REBAR_MODS_ROOT = $testModsRoot
    $files = @(Get-ChildItem -LiteralPath $TestsDir -Filter "*.Tests.ps1" -File | Sort-Object Name)
    foreach ($file in $files) {
        $RebarTestFile = $file.Name
        # The same results on any PC: hardware facts that recommend nothing of their own (a test
        # that needs others sets $Global:RebarHardwareFacts itself).
        $Global:RebarHardwareFacts = [pscustomobject]@{ Gpu = "Test GPU"; VramGb = 0.0; RamGb = 0.0; Cores = 0 }
        $before = $RebarTestLog.Count
        try { & $file.FullName | Out-Host }
        catch {
            $RebarTestLog.Add([pscustomobject]@{ File = $file.Name; Ok = $false; What = "crashed: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim()))" })
        } finally {
            foreach ($dir in $RebarTestTemp) {
                if ([IO.Directory]::Exists($dir)) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
            }
            $RebarTestTemp.Clear()
        }
        $mine = @($RebarTestLog | Select-Object -Skip $before)
        Write-Host ("{0}: {1} passed, {2} failed" -f $file.Name, @($mine | Where-Object { $_.Ok }).Count, @($mine | Where-Object { -not $_.Ok }).Count)
    }
    if ($null -eq $prevModsRoot -or [string]$prevModsRoot -eq "") { Remove-Item Env:REBAR_MODS_ROOT -ErrorAction SilentlyContinue }
    else { $env:REBAR_MODS_ROOT = $prevModsRoot }
    if ([IO.Directory]::Exists($testModsRoot)) { Remove-Item -LiteralPath $testModsRoot -Recurse -Force -ErrorAction SilentlyContinue }
    $failed = @($RebarTestLog | Where-Object { -not $_.Ok })
    $passed = $RebarTestLog.Count - $failed.Count
    if ($files.Count -eq 0) { $failed = @([pscustomobject]@{ File = "(none)"; Ok = $false; What = "no *.Tests.ps1 in $TestsDir" }) }
    if ($failed.Count -eq 0) {
        Write-Host "SELFTEST OK ($passed checks in $($files.Count) files)"
    } else {
        Write-Host "SELFTEST FAILED ($($failed.Count) of $($passed + $failed.Count) checks):"
        foreach ($f in $failed) { Write-Host "  - [$($f.File)] $($f.What)" }
    }
    [pscustomobject]@{ Passed = $passed; Failed = $failed.Count; Failures = @($failed | ForEach-Object { "[$($_.File)] $($_.What)" }) }
}

function Add-TestResult([bool]$Ok, [string]$What) {
    $RebarTestLog.Add([pscustomobject]@{ File = $RebarTestFile; Ok = $Ok; What = $What })
}

function Assert-True([bool]$Condition, [string]$What) {
    Add-TestResult $Condition $What
}

function Assert-False([bool]$Condition, [string]$What) {
    Add-TestResult (-not $Condition) $What
}

function Assert-Equal($Expected, $Actual, [string]$What) {
    # Case-sensitive. Collections are compared as compact JSON, so order and every item count.
    $isList = { param($v) $null -ne $v -and $v -isnot [string] -and $v -is [System.Collections.IEnumerable] }
    if ((& $isList $Expected) -or (& $isList $Actual)) {
        $e = ConvertTo-Json -InputObject @($Expected) -Compress -Depth 6
        $a = ConvertTo-Json -InputObject @($Actual) -Compress -Depth 6
        $ok = $e -ceq $a
    } elseif ($null -eq $Expected -or $null -eq $Actual) {
        $ok = $null -eq $Expected -and $null -eq $Actual
    } else {
        $ok = $Expected -ceq $Actual
    }
    if ($ok) { Add-TestResult $true $What } else { Add-TestResult $false "$What (expected '$Expected', got '$Actual')" }
}

function Assert-Throws([scriptblock]$Block, [string]$What) {
    $threw = $false
    try { [void](& $Block) } catch { $threw = $true }
    Add-TestResult $threw $What
}

function Assert-NoThrow([scriptblock]$Block, [string]$What) {
    try { [void](& $Block); Add-TestResult $true $What }
    catch { Add-TestResult $false "$What (threw: $($_.Exception.Message))" }
}

function New-TempDir([string]$Name = "t") {
    # A new empty folder under %TEMP%, removed after the test file. $Name may hold [ and ] to test
    # that paths are taken literally.
    $dir = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-test-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))-$Name")
    [void][IO.Directory]::CreateDirectory($dir)
    $RebarTestTemp.Add($dir)
    $dir
}
