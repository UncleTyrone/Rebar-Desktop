# tests/FolderOps.Tests.ps1: non-admin NTFS junctions, atomic folder swap, and SHA-256 verified transfer.

$tmp = New-TempDir "folderops"
$target = [IO.Path]::Combine($tmp, "real-target")
$link = [IO.Path]::Combine($tmp, "junc-link")
[void][IO.Directory]::CreateDirectory($target)
[IO.File]::WriteAllText([IO.Path]::Combine($target, "save.bin"), "story-data-123")

# Non-admin NTFS junction create / inspect / safe delete
[void](New-NtfsJunction $link $target)
Assert-True (Test-NtfsJunction $link) "junction detected as reparse point"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($link, "save.bin"))) "files accessible through junction"
Assert-True (Remove-NtfsJunction $link) "junction removed cleanly"
Assert-False ([IO.Directory]::Exists($link)) "junction path removed"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($target, "save.bin"))) "target files untouched after junction removal"

# Atomic same-volume folder swap
$active = [IO.Path]::Combine($tmp, "active")
$incoming = [IO.Path]::Combine($tmp, "incoming")
[void][IO.Directory]::CreateDirectory($active)
[void][IO.Directory]::CreateDirectory($incoming)
[IO.File]::WriteAllText([IO.Path]::Combine($active, "state.txt"), "old")
[IO.File]::WriteAllText([IO.Path]::Combine($incoming, "state.txt"), "new")
[void](Invoke-FolderSwap $active $incoming)
Assert-Equal "new" ([IO.File]::ReadAllText([IO.Path]::Combine($active, "state.txt"))) "atomic swap puts incoming contents in active"
Assert-False ([IO.Directory]::Exists($incoming)) "incoming folder moved cleanly"

# Cross-volume verified folder transfer
$moved = [IO.Path]::Combine($tmp, "moved")
$tx = Invoke-FolderTransfer $active $moved $true
Assert-Equal 1 $tx.FilesVerified "1 file verified by SHA-256"
Assert-False ([IO.Directory]::Exists($active)) "source deleted after verified transfer"
Assert-Equal "new" ([IO.File]::ReadAllText([IO.Path]::Combine($moved, "state.txt"))) "transferred file intact"
