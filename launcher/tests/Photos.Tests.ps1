# tests/Photos.Tests.ps1: phone GA* JPEG carving, pure-vodka Photo Mode PNG discovery, and PNG export.

$tmp = New-TempDir "photos"
$storage = [IO.Path]::Combine($tmp, "7952987A\storage")
$shots = [IO.Path]::Combine($tmp, "screenshots")
[void][IO.Directory]::CreateDirectory($storage)
[void][IO.Directory]::CreateDirectory($shots)

# Create a valid tiny JPEG using System.Drawing, then wrap it with random prefix/suffix header bytes
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap(16, 16)
$ms = New-Object System.IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Jpeg)
$jpgBytes = $ms.ToArray()
$ms.Dispose(); $bmp.Dispose()

$prefix = [byte[]](0x01, 0x02, 0x03, 0x04, 0x05, 0x06)
$suffix = [byte[]](0x00, 0x00, 0xAA, 0xBB)
$wrapped = New-Object byte[] ($prefix.Length + $jpgBytes.Length + $suffix.Length)
[Array]::Copy($prefix, 0, $wrapped, 0, $prefix.Length)
[Array]::Copy($jpgBytes, 0, $wrapped, $prefix.Length, $jpgBytes.Length)
[Array]::Copy($suffix, 0, $wrapped, $prefix.Length + $jpgBytes.Length, $suffix.Length)

$carved = Extract-EmbeddedJpegBytes $wrapped
Assert-True ($null -ne $carved) "embedded JPEG carved from binary storage blob"
Assert-Equal 0xFF $carved[0] "carved JPEG starts with 0xFF"
Assert-Equal 0xD8 $carved[1] "carved JPEG starts with SOI 0xD8"
Assert-Equal 0xD9 $carved[$carved.Length - 1] "carved JPEG ends with EOI 0xD9"

[IO.File]::WriteAllBytes([IO.Path]::Combine($storage, "GA411_0001"), $wrapped)

# Also create a pure-vodka Photo Mode PNG
$bmp2 = New-Object System.Drawing.Bitmap(16, 16)
$bmp2.Save([IO.Path]::Combine($shots, "photo-0001.png"), [System.Drawing.Imaging.ImageFormat]::Png)
$bmp2.Dispose()

$found = @(Get-RebarPhotos $tmp "7952987A")
Assert-Equal 2 $found.Count "discovers both GA411 phone photo and Photo Mode PNG"

$outDir = [IO.Path]::Combine($tmp, "export")
$n = Export-AllRebarPhotosToPng $found $outDir
Assert-Equal 2 $n "both photos exported cleanly to PNG"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($outDir, "GA411_0001.png"))) "phone JPEG converted to PNG"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($outDir, "photo-0001.png"))) "Photo Mode PNG copied"
