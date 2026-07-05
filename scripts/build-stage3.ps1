[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$loaderProject = Join-Path $root "stage1_loader"
$artifactDirectory = Join-Path $root "build/stage3"
$gccBin = Join-Path $root ".tools/xpack-riscv-none-elf-gcc-14.2.0-3/bin"
$makeBin = Join-Path $root ".tools/xpack-windows-build-tools-4.4.1-3/bin"
$stage1Base = [uint32]0

& (Join-Path $PSScriptRoot "build-firmware.ps1")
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

    Copy-Item `
        -LiteralPath (Join-Path $root "build/firmware/neorv32_exe.bin") `
        -Destination "stage2_payload.bin" `
        -Force
    riscv-none-elf-objcopy `
        -I binary `
        -O elf32-littleriscv `
        -B riscv `
        --rename-section .data=.rodata,alloc,load,readonly,data,contents `
        stage2_payload.bin `
        stage2_payload.o
    if ($LASTEXITCODE -ne 0) {
        throw "Unable to create the embedded stage-2 payload object."
    }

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

Copy-Item `
    -LiteralPath (Join-Path $root "build/firmware/neorv32_exe.bin") `
    -Destination $stage2Image `
    -Force

$stage1Length = (Get-Item -LiteralPath $stage1Image).Length
$installerLength = (Get-Item -LiteralPath $installerImage).Length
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
    $signature = $reader.ReadUInt32()
    $baseAddress = $reader.ReadUInt32()
    $payloadSize = $reader.ReadUInt32()
}
finally {
    $reader.Dispose()
}

if ($signature -ne [uint32]0x214F454E) {
    throw "Stage-2 image has an invalid NEORV32 signature."
}
if ($baseAddress -ne [Convert]::ToUInt32("90000000", 16)) {
    throw ("Stage-2 image has an unexpected load address: 0x{0:x8}" -f $baseAddress)
}
if ($payloadSize -gt 1MB) {
    throw "Stage-2 image exceeds the reserved 1 MiB SDRAM code partition."
}

Write-Host ("Stage 1: {0} bytes -> flash 0x00400000 -> IMEM 0x00000000" -f $stage1Length)
Write-Host ("Installer: {0} bytes -> UART -> stage-2 flash 0x00410000" -f $installerLength)
Write-Host ("Stage 2: {0} bytes -> flash 0x00410000 -> SDRAM 0x{1:x8}" -f
    $payloadSize, $baseAddress)
Write-Host "Stage-3 artifacts: $artifactDirectory"
