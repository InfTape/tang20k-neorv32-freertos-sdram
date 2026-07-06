[CmdletBinding()]
param(
    [string]$Application = "blinky.c"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$firmwareProject = Join-Path $root "firmware"
$hardwareNeorv32 = Join-Path $root "third_party/neorv32-setups/neorv32"
$firmwareNeorv32 = Join-Path $root "third_party/neorv32-freertos/neorv32"
$gccBin = Join-Path $root ".tools/xpack-riscv-none-elf-gcc-14.2.0-3/bin"
$makeBin = Join-Path $root ".tools/xpack-windows-build-tools-4.4.1-3/bin"
$artifactDirectory = Join-Path $root "build/firmware"
$applicationBase = [Convert]::ToUInt32("90000000", 16)
$applicationSource = Join-Path $firmwareProject $Application

if (-not (Test-Path -LiteralPath $applicationSource)) {
    throw "Application source not found: $applicationSource"
}

foreach ($required in @(
    (Join-Path $gccBin "riscv-none-elf-gcc.exe"),
    (Join-Path $makeBin "make.exe"),
    (Join-Path $firmwareProject "makefile")
)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Missing dependency: $required. Run scripts/bootstrap-tools.ps1 first."
    }
}

$hardwareRevision = (git -C $hardwareNeorv32 rev-parse HEAD).Trim()
$firmwareRevision = (git -C $firmwareNeorv32 rev-parse HEAD).Trim()
if ($hardwareRevision -ne $firmwareRevision) {
    throw "NEORV32 RTL/software revision mismatch: $hardwareRevision vs $firmwareRevision"
}
Write-Host "NEORV32 revision: $hardwareRevision"

$env:Path = "$gccBin;$makeBin;$env:Path"
Push-Location $firmwareProject
try {
    make clean
    if ($LASTEXITCODE -ne 0) {
        throw "Firmware clean failed."
    }
    # On Windows, creating this explicitly avoids a short remove/recreate race
    # between BusyBox rm/mkdir and GCC opening dependency files.
    New-Item -ItemType Directory -Force -Path "build" | Out-Null

    make "APPLICATION=$Application" ./main.elf ./elf.bin
    if ($LASTEXITCODE -ne 0) {
        throw "Firmware compile/link failed."
    }

    & (Join-Path $PSScriptRoot "new-neorv32-executable.ps1") `
        -InputPath (Join-Path $firmwareProject "elf.bin") `
        -OutputPath (Join-Path $firmwareProject "neorv32_exe.bin") `
        -BaseAddress $applicationBase

    New-Item -ItemType Directory -Force -Path $artifactDirectory | Out-Null
    Copy-Item -LiteralPath "main.elf" -Destination $artifactDirectory -Force
    Copy-Item -LiteralPath "elf.bin" -Destination $artifactDirectory -Force
    Copy-Item -LiteralPath "neorv32_exe.bin" -Destination $artifactDirectory -Force

    riscv-none-elf-size main.elf
    if ($LASTEXITCODE -ne 0) {
        throw "Unable to inspect firmware size."
    }
}
finally {
    Pop-Location
}

Write-Host "Firmware artifacts: $artifactDirectory"
