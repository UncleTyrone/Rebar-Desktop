# tests/Strings.Tests.ps1: a "$name?" in a double-quoted string reads a variable called "name?" (PowerShell allows
# ? in variable names). It is never set, so the dialog or message that holds it throws when it is shown (the
# Uninstall mod dialog did). It has to be written "${name}?". No launcher file may do it.

$appRoot = Split-Path -Parent $PSScriptRoot
$bad = New-Object System.Collections.Generic.List[string]
foreach ($f in @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($appRoot, "lib")) -Filter "*.ps1" -File)) {
    $tokens = $null
    $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
    if ($null -eq $ast) { continue }
    $vars = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -match '^\w+\?$' }, $true)
    foreach ($v in @($vars)) { [void]$bad.Add("$($f.Name):$($v.Extent.StartLineNumber) $($v.Extent.Text)") }
}
Assert-Equal 0 $bad.Count ("no launcher string reads a variable named 'x?': " + ($bad -join "; "))

# The check itself sees the mistake.
$sample = '$where = "x"; $m = "Remove from $where?"'
$sTokens = $null
$sErrs = $null
$sAst = [System.Management.Automation.Language.Parser]::ParseInput($sample, [ref]$sTokens, [ref]$sErrs)
$hit = @($sAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -match '^\w+\?$' }, $true))
Assert-Equal 1 $hit.Count "the check finds an unbraced `$name? in a string"
