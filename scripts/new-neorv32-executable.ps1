[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InputPath,

    [Parameter(Mandatory = $true)]
    [string]$OutputPath,

    [uint32]$BaseAddress = 0
)

$ErrorActionPreference = "Stop"
$inputFile = (Resolve-Path -LiteralPath $InputPath).Path
$outputFile = [System.IO.Path]::GetFullPath($OutputPath)
$data = [System.IO.File]::ReadAllBytes($inputFile)
$paddedLength = [int](($data.Length + 3) -band (-bnot 3))
$padded = New-Object byte[] $paddedLength
[Array]::Copy($data, $padded, $data.Length)

[uint64]$sum = 0
for ($offset = 0; $offset -lt $paddedLength; $offset += 4) {
    [uint32]$word =
        [uint32]$padded[$offset] -bor
        ([uint32]$padded[$offset + 1] -shl 8) -bor
        ([uint32]$padded[$offset + 2] -shl 16) -bor
        ([uint32]$padded[$offset + 3] -shl 24)
    $sum = ($sum + $word) -band 0xffffffffL
}

[uint32]$checksum = [uint32](0xffffffffL - $sum)
$outputDirectory = Split-Path -Parent $outputFile
New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null

$stream = [System.IO.File]::Open(
    $outputFile,
    [System.IO.FileMode]::Create,
    [System.IO.FileAccess]::Write,
    [System.IO.FileShare]::None
)
$writer = New-Object System.IO.BinaryWriter($stream)
try {
    $writer.Write([uint32]0x214f454e)
    $writer.Write($BaseAddress)
    $writer.Write([uint32]$paddedLength)
    $writer.Write($checksum)
    $writer.Write($padded)
}
finally {
    $writer.Dispose()
    $stream.Dispose()
}

Write-Host ("NEORV32 executable: {0} bytes @ 0x{1:x8}, checksum 0x{2:x8}" -f
    $paddedLength, $BaseAddress, $checksum)
