# tests/Localizer.Tests.ps1: 19-language support, table loading, placeholders, and RTL isolates.

$langs = @(Get-SupportedLanguages)
Assert-Equal 19 $langs.Count "all 19 languages supported"
Assert-True (Test-RtlLanguage "ar") "Arabic is RTL"
Assert-True (Test-RtlLanguage "fa") "Persian is RTL"
Assert-False (Test-RtlLanguage "es") "Spanish is LTR"
Assert-Equal "zh-Hans" (Resolve-LanguageCode "zh-CN") "zh-CN resolves to zh-Hans"
Assert-Equal "zh-Hant" (Resolve-LanguageCode "zh-TW") "zh-TW resolves to zh-Hant"
Assert-Equal "en" (Resolve-LanguageCode "xx-ZZ") "unknown code falls back to en"

# Verify all 18 non-English i18n tables exist and load cleanly
$appRoot = Split-Path -Parent $PSScriptRoot
foreach ($l in $langs) {
    if ($l.Code -eq "en") { continue }
    $tbl = Read-LocaleTable $appRoot $l.Code
    Assert-True ($tbl.Exact.Count -gt 500) "i18n table $($l.Code) has >500 entries (got $($tbl.Exact.Count))"
}

# Exact match + whitespace preservation
$es = Read-LocaleTable $appRoot "es"
$trSettings = Get-LocalizedText "  Settings  " $es
Assert-Equal "  Ajustes  " $trSettings "Spanish exact match preserves outer whitespace"

# RTL isolate wrapping
$iso = Format-RtlIsolate "v0.7.7" $true
Assert-Equal (([char]0x2068) + "v0.7.7" + ([char]0x2069)) $iso "RTL wraps embedded LTR values with FSI/PDI"
Assert-Equal "v0.7.7" (Format-RtlIsolate "v0.7.7" $false) "LTR leaves value untouched"
