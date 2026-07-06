[CmdletBinding()]
param(
    [string]$Application = "blinky.c"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$loaderProject = Join-Path $root "stage1_loader"
$artifactDirectory = Join-Path $root "build/stage3"
$gccBin = Join-Path $root ".tools/xpack-riscv-none-elf-gcc-14.2.0-3/bin"
$makeBin = Join-Path $root ".tools/xpack-windows-build-tools-4.4.1-3/bin"
$stage1Base = [uint32]0
$stage2HeaderSize = 36
$stage2SlotSize = 1MB

& (Join-Path $PSScriptRoot "build-firmware.ps1") -Application $Application
if ($LASTEXITCODE -ne 0) {
    throw "Stage-2 FreeRTOS build failed."
}

$env:Path = "$gccBin;$makeBin;$env:Path"
Push-Location $loaderProject
try {
    make clean
    if ($LASTEXITCODE -ne 0) {
        throw "Stage-1 loader clean failed."
    }
    New-Item -ItemType Directory -Force -Path "build" | Out-Null

    make INSTALLER=1 ./stage1.elf ./stage1-flat.bin
    if ($LASTEXITCODE -ne 0) {
        throw "Stage-1 installer build failed."
    }

    New-Item -ItemType Directory -Force -Path $artifactDirectory | Out-Null
    & (Join-Path $PSScriptRoot "new-neorv32-executable.ps1") `
        -InputPath "stage1-flat.bin" `
        -OutputPath (Join-Path $artifactDirectory "stage1-installer.bin") `
        -BaseAddress $stage1Base

    make clean
    if ($LASTEXITCODE -ne 0) {
        throw "Stage-1 loader clean failed."
    }
    New-Item -ItemType Directory -Force -Path "build" | Out-Null
    make ./stage1.elf ./stage1-flat.bin
    if ($LASTEXITCODE -ne 0) {
        throw "Stage-1 loader build failed."
    }
}
finally {
    Pop-Location
}

New-Item -ItemType Directory -Force -Path $artifactDirectory | Out-Null
$stage1Image = Join-Path $artifactDirectory "stage1-loader.bin"
$installerImage = Join-Path $artifactDirectory "stage1-installer.bin"
$stage2Image = Join-Path $artifactDirectory "freertos-sdram.bin"

& (Join-Path $PSScriptRoot "new-neorv32-executable.ps1") `
    -InputPath (Join-Path $loaderProject "stage1-flat.bin") `
    -OutputPath $stage1Image `
    -BaseAddress $stage1Base

& (Join-Path $PSScriptRoot "new-stage2-image.ps1") `
    -InputPath (Join-Path $root "build/firmware/elf.bin") `
    -OutputPath $stage2Image

$stage1Length = (Get-Item -LiteralPath $stage1Image).Length
$installerLength = (Get-Item -LiteralPath $installerImage).Length
$stage2Length = (Get-Item -LiteralPath $stage2Image).Length
if ($stage1Length -gt 16KB) {
    throw "Stage-1 loader exceeds the 16 KiB IMEM: $stage1Length bytes."
}
if ($installerLength -gt 16KB) {
    throw "Stage-1 installer exceeds the 16 KiB IMEM: $installerLength bytes."
}

$reader = [System.IO.BinaryReader]::new(
    [System.IO.File]::OpenRead($stage2Image)
)
try {
    $magic = $reader.ReadUInt32()
    $formatVersion = $reader.ReadUInt32()
    $headerSize = $reader.ReadUInt32()
    $requestedVersion = $reader.ReadUInt32()
    $baseAddress = $reader.ReadUInt32()
    $payloadSize = $reader.ReadUInt32()
    $payloadCrc = $reader.ReadUInt32()
    $flags = $reader.ReadUInt32()
    $headerCrc = $reader.ReadUInt32()
}
finally {
    $reader.Dispose()
}

if ($magic -ne [uint32]0x32474D49) {
    throw "Stage-2 image has an invalid IMG2 signature."
}
if (($formatVersion -ne 1) -or ($headerSize -ne $stage2HeaderSize)) {
    throw "Stage-2 image has an unsupported header format."
}
if ($baseAddress -ne [Convert]::ToUInt32("90000000", 16)) {
    throw ("Stage-2 image has an unexpected load address: 0x{0:x8}" -f $baseAddress)
}
if (($headerSize + $payloadSize) -ne $stage2Length) {
    throw "Stage-2 image header size does not match the file length."
}
if (($requestedVersion -ne 0) -or ($flags -ne 0)) {
    throw "Stage-2 build image must request automatic versioning with no flags."
}
if ($stage2Length -gt $stage2SlotSize) {
    throw "Stage-2 image exceeds its reserved 1 MiB flash slot."
}

Write-Host ("Stage 1: {0} bytes -> flash 0x00400000 -> IMEM 0x00000000" -f $stage1Length)
Write-Host ("Installer: {0} bytes -> UART -> stage-2 flash 0x00410000" -f $installerLength)
$stage2Summary = (
    "Stage 2: {0} bytes ({1}-byte payload, CRC32 0x{2:x8}) -> " +
    "A/B flash slots -> SDRAM 0x{3:x8}"
) -f $stage2Length, $payloadSize, $payloadCrc, $baseAddress
Write-Host $stage2Summary
Write-Host "Stage-3 artifacts: $artifactDirectory"
