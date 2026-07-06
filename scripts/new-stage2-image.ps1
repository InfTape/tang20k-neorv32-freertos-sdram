[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InputPath,

    [Parameter(Mandatory = $true)]
    [string]$OutputPath,

    [uint32]$BaseAddress = [Convert]::ToUInt32("90000000", 16),
    [uint32]$ImageVersion = 0
)

$ErrorActionPreference = "Stop"
$stage2Magic = [uint32]0x32474D49 # "IMG2" in little-endian byte order
$formatVersion = [uint32]1
$headerSize = [uint32]36
$flags = [uint32]0

if (-not ("Stage2Crc32" -as [type])) {
    Add-Type -TypeDefinition @"
using System;

public static class Stage2Crc32 {
    public static UInt32 Compute(byte[] data, int offset, int count) {
        UInt32 crc = 0xffffffffU;
        for (int i = 0; i < count; i++) {
            crc ^= data[offset + i];
            for (int bit = 0; bit < 8; bit++) {
                crc = ((crc & 1U) != 0U)
                    ? ((crc >> 1) ^ 0xedb88320U)
                    : (crc >> 1);
            }
        }
        return crc ^ 0xffffffffU;
    }
}
"@
}

$inputFile = (Resolve-Path -LiteralPath $InputPath).Path
$outputFile = [System.IO.Path]::GetFullPath($OutputPath)
$payload = [System.IO.File]::ReadAllBytes($inputFile)
$paddedLength = [int](($payload.Length + 3) -band (-bnot 3))
$padded = New-Object byte[] $paddedLength
[Array]::Copy($payload, $padded, $payload.Length)
$payloadCrc = [Stage2Crc32]::Compute($padded, 0, $padded.Length)

$headerPrefixStream = [System.IO.MemoryStream]::new()
$headerPrefixWriter = [System.IO.BinaryWriter]::new($headerPrefixStream)
try {
    $headerPrefixWriter.Write($stage2Magic)
    $headerPrefixWriter.Write($formatVersion)
    $headerPrefixWriter.Write($headerSize)
    $headerPrefixWriter.Write($ImageVersion)
    $headerPrefixWriter.Write($BaseAddress)
    $headerPrefixWriter.Write([uint32]$paddedLength)
    $headerPrefixWriter.Write($payloadCrc)
    $headerPrefixWriter.Write($flags)
    $headerPrefixWriter.Flush()
    $headerPrefix = $headerPrefixStream.ToArray()
}
finally {
    $headerPrefixWriter.Dispose()
    $headerPrefixStream.Dispose()
}

$headerCrc = [Stage2Crc32]::Compute(
    $headerPrefix,
    0,
    $headerPrefix.Length
)
$outputDirectory = Split-Path -Parent $outputFile
New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null

$stream = [System.IO.File]::Open(
    $outputFile,
    [System.IO.FileMode]::Create,
    [System.IO.FileAccess]::Write,
    [System.IO.FileShare]::None
)
$writer = [System.IO.BinaryWriter]::new($stream)
try {
    $writer.Write($headerPrefix)
    $writer.Write($headerCrc)
    $writer.Write($padded)
}
finally {
    $writer.Dispose()
    $stream.Dispose()
}

$summary = (
    "Stage-2 image: {0} bytes @ 0x{1:x8}, payload CRC32 0x{2:x8}, " +
    "header CRC32 0x{3:x8}, requested version {4}"
) -f $paddedLength, $BaseAddress, $payloadCrc, $headerCrc, $ImageVersion
Write-Host $summary
