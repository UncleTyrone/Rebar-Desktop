# lib/Credits.ps1: the credits shown one at a time on the Play page, read from credits.md next to
# Rebar.ps1. One entry per line, "- **Name**: quote" (or "* " bullets); every other line is
# ignored. A missing, unreadable or non-UTF-8 file gives no credits, never an error, so the window
# always opens. Functions only.

function Get-CreditLimits { [pscustomobject]@{ Name = 60; Quote = 240 } }

function ConvertTo-CreditText([string]$Text, [int]$Max) {
    # One clean line: format characters (zero-width, direction overrides) removed, control
    # characters and runs of white space made one space, trimmed, then cut to $Max characters
    # (never between the two halves of a surrogate pair).
    $clean = [regex]::Replace($Text, '\p{Cf}', '')
    $clean = [regex]::Replace($clean, '[\p{Cc}\s]+', ' ').Trim()
    if ($clean.Length -gt $Max) {
        $cut = $Max
        if ([char]::IsHighSurrogate($clean[$cut - 1])) { $cut-- }
        $clean = $clean.Substring(0, $cut).TrimEnd()
    }
    $clean
}

function Read-RebarCredits([string]$Path) {
    # Every valid entry in $Path as (Name, Quote), in file order; nothing when there is none.
    if ($Path -eq "" -or -not [IO.File]::Exists($Path)) { return }
    try { $bytes = [IO.File]::ReadAllBytes($Path) }
    catch [System.IO.IOException], [System.UnauthorizedAccessException], [System.Security.SecurityException] { return }
    $strict = New-Object System.Text.UTF8Encoding $false, $true
    try { $text = $strict.GetString($bytes) }
    catch [System.Text.DecoderFallbackException] { return }
    $limits = Get-CreditLimits
    # "**Name**: quote", also "**Name:** quote" as Markdown editors tend to write it.
    $entry = '^\s*[-*]\s+\*\*(?<name>[^*]+?)\s*(?:\*\*\s*:|:\s*\*\*)\s*(?<quote>.+)$'
    foreach ($line in ($text.TrimStart([char]0xFEFF) -split "\r?\n")) {
        $m = [regex]::Match($line, $entry)
        if (-not $m.Success) { continue }
        $name = ConvertTo-CreditText $m.Groups["name"].Value $limits.Name
        # The strip adds its own quotation marks.
        $quote = (ConvertTo-CreditText $m.Groups["quote"].Value ([int]::MaxValue)).Trim([char]'"', [char]0x201C, [char]0x201D).Trim()
        $quote = ConvertTo-CreditText $quote $limits.Quote
        if ($name -eq "" -or $quote -eq "") { continue }
        [pscustomobject]@{ Name = $name; Quote = $quote }
    }
}

function Format-CreditLine($Credit) {
    # "Quote." - Name, as the strip shows it and its tooltip holds it in full.
    '"' + $Credit.Quote + '" - ' + $Credit.Name
}
