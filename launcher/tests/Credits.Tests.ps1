# tests/Credits.Tests.ps1: reading credits.md: valid entries in order, both bullet kinds, lines
# that are not entries, cleaning and caps, and every file that gives no credits (missing, empty,
# headings only, unreadable, not UTF-8). Temp files with made-up names only.

$dir = New-TempDir "credits [c]"
function Write-Credits([string]$Name, [string]$Text) {
    $path = [IO.Path]::Combine($dir, $Name)
    [IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding $false))
    $path
}
function Get-Credits([string]$Path) { , @(Read-RebarCredits $Path) }

# ---------------------------------------------------------------- valid entries

$path = Write-Credits "valid.md" ("# Credits`r`n`r`nOne line per person: ``- **Name**: one-sentence quote```r`n`r`n" +
    "- **Test Person A**: First quote.`r`n* **Test Person B**: Second quote.`n  - **Test Person C:** Third quote.`r`n")
$got = Get-Credits $path
Assert-Equal 3 $got.Count "three entries are read (dash, star and indented bullets)"
Assert-Equal @("Test Person A", "Test Person B", "Test Person C") @($got | ForEach-Object { $_.Name }) "in file order"
Assert-Equal @("First quote.", "Second quote.", "Third quote.") @($got | ForEach-Object { $_.Quote }) "with their quotes"
Assert-Equal '"First quote." - Test Person A' (Format-CreditLine $got[0]) "the display line is the quote in plain quotation marks, a hyphen and the name"

$one = Get-Credits (Write-Credits "one.md" "- **Only Person**: The one quote.")
Assert-True ($one.Count -eq 1 -and $one[0].Name -eq "Only Person") "a single entry with no newline at the end is read"

$bom = [IO.Path]::Combine($dir, "bom.md")
[IO.File]::WriteAllText($bom, "- **Bom Person**: Starts the file.`r`n", (New-Object System.Text.UTF8Encoding $true))
Assert-Equal "Bom Person" (Get-Credits $bom)[0].Name "a UTF-8 byte order mark does not hide the first entry"

$accents = Get-Credits (Write-Credits "accents.md" ("- **Zo" + [char]0x00EB + " Test**: Caf" + [char]0x00E9 + " quote."))
Assert-Equal ("Zo" + [char]0x00EB + " Test") $accents[0].Name "non-ASCII names come through as written"

$quoted = Get-Credits (Write-Credits "quoted.md" ("- **Q Person**: `"Already quoted.`"`n- **R Person**: " + [char]0x201C + "Curly quoted." + [char]0x201D))
Assert-Equal @("Already quoted.", "Curly quoted.") @($quoted | ForEach-Object { $_.Quote }) "quotation marks around a quote are dropped (the strip adds its own)"

# ---------------------------------------------------------------- lines that are not entries

$bad = Get-Credits (Write-Credits "bad.md" (@(
    "# Credits", "## - **Heading**: not an entry", "One line per person: - **Name**: quote", "**No Bullet**: missing the dash",
    "- No Bold: plain text", "- **No Colon** just text", "- **Empty Quote**:", "- **Blank Quote**:    ", "- ****: no name",
    "-**Tight**: no space after the dash", "+ **Plus**: not a bullet we accept", "1. **Numbered**: not a bullet we accept",
    "- **Good Person**: The only good line.") -join "`n"))
Assert-Equal 1 $bad.Count "only the one valid line is an entry ($(@($bad | ForEach-Object { $_.Name }) -join ', '))"
Assert-Equal "Good Person" $bad[0].Name "and it is the valid one"

# ---------------------------------------------------------------- cleaning and caps

$dirty = Get-Credits (Write-Credits "dirty.md" ("- **  Ctrl" + [char]0x0007 + "Person" + [char]0x200B + "  **:  Tab`there," + [char]0x202E + " bell" + [char]0x0007 + "  and   spaces.  "))
Assert-Equal "Ctrl Person" $dirty[0].Name "control characters become a space, format characters go, and the name is trimmed"
Assert-Equal "Tab here, bell and spaces." $dirty[0].Quote "the quote is cleaned the same way and runs of spaces collapse"
$onlyControl = Get-Credits (Write-Credits "control.md" ("- **" + [char]0x200B + "**: quote`n- **Name**: " + [char]0x0001 + [char]0x200E))
Assert-Equal 0 $onlyControl.Count "a name or quote that is only control or format characters is not an entry"

$limits = Get-CreditLimits
$long = Get-Credits (Write-Credits "long.md" ("- **" + ("N" * 100) + "**: " + ("q" * 500)))
Assert-Equal $limits.Name $long[0].Name.Length "a long name is cut to $($limits.Name) characters"
Assert-Equal $limits.Quote $long[0].Quote.Length "a long quote is cut to $($limits.Quote) characters"
$emoji = [char]::ConvertFromUtf32(0x1F600)
$pair = Get-Credits (Write-Credits "pair.md" ("- **Pair Person**: " + ("q" * ($limits.Quote - 1)) + $emoji + "tail"))
Assert-False ([char]::IsHighSurrogate($pair[0].Quote[$pair[0].Quote.Length - 1])) "the cut never leaves half a surrogate pair"

# ---------------------------------------------------------------- files that give no credits

Assert-NoThrow { Read-RebarCredits ([IO.Path]::Combine($dir, "no such file.md")) } "a missing file does not throw"
Assert-Equal 0 (Get-Credits ([IO.Path]::Combine($dir, "no such file.md"))).Count "and gives no credits"
Assert-Equal 0 (Get-Credits "").Count "no path gives no credits"
Assert-Equal 0 (Get-Credits (Write-Credits "empty.md" "")).Count "an empty file gives no credits"
Assert-Equal 0 (Get-Credits (Write-Credits "heading.md" "# Credits`r`n`r`nOne line per person: ``- **Name**: one-sentence quote```r`n")).Count "the heading and format line alone give no credits"

$latin1 = [IO.Path]::Combine($dir, "latin1.md")
[IO.File]::WriteAllBytes($latin1, [byte[]](@([Text.Encoding]::ASCII.GetBytes("- **Caf")) + 0xE9 + @([Text.Encoding]::ASCII.GetBytes("**: not UTF-8."))))
Assert-Equal 0 (Get-Credits $latin1).Count "a file that is not UTF-8 gives no credits"
$utf16 = [IO.Path]::Combine($dir, "utf16.md")
[IO.File]::WriteAllText($utf16, "- **Wide Person**: UTF-16 text.", [Text.Encoding]::Unicode)
Assert-Equal 0 (Get-Credits $utf16).Count "a UTF-16 file (Notepad's 'Unicode') gives no credits"

$locked = Write-Credits "locked.md" "- **Locked Person**: Cannot be read."
$stream = [IO.File]::Open($locked, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
try {
    Assert-NoThrow { Read-RebarCredits $locked } "a file another program holds open does not throw"
    Assert-Equal 0 (Get-Credits $locked).Count "and gives no credits"
} finally { $stream.Dispose() }
$folder = [IO.Path]::Combine($dir, "folder.md")
[void][IO.Directory]::CreateDirectory($folder)
Assert-Equal 0 (Get-Credits $folder).Count "a folder named credits.md gives no credits"

# ---------------------------------------------------------------- the shipped file

$shipped = [IO.Path]::Combine($RebarAppRoot, "credits.md")
Assert-True ([IO.File]::Exists($shipped)) "credits.md ships next to Rebar.ps1"
$lines = @([IO.File]::ReadAllLines($shipped))
Assert-Equal "# Credits" $lines[0] "it starts with its heading"
Assert-True (@($lines | Where-Object { $_ -like "One line per person*" }).Count -eq 1) "and says the format in one line"
$shippedCredits = Get-Credits $shipped
Assert-Equal 12 $shippedCredits.Count "shipped credits.md loads 12 team entries"
Assert-Equal "hash" $shippedCredits[0].Name "first credit entry is hash"
Assert-Equal "Nozy" $shippedCredits[11].Name "last credit entry is Nozy"
