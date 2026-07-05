[CmdletBinding()]
param(
    [string]$GowinRoot = "C:\Gowin\Gowin_V1.9.11.03_Education_x64",
    [string]$Bitstream
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$programmer = Join-Path $GowinRoot "Programmer/bin/programmer_cli.exe"
if ([string]::IsNullOrWhiteSpace($Bitstream)) {
    $Bitstream = Join-Path $root "build/fpga/tang20k-neorv32/impl/pnr/tang-nano-20k.fs"
}

if (-not (Test-Path -LiteralPath $programmer)) {
    throw "Gowin programmer not found: $programmer"
}
$Bitstream = (Resolve-Path -LiteralPath $Bitstream).Path

Write-Host "Scanning Tang Nano 20K..."
& $programmer --cable-index 1 --scan
if ($LASTEXITCODE -ne 0) {
    throw "Tang Nano 20K was not detected."
}

Write-Host "Programming FPGA SRAM only (non-persistent)..."
& $programmer `
    --cable-index 1 `
    --device GW2AR-18C `
    --run 2 `
    --fsFile $Bitstream
if ($LASTEXITCODE -ne 0) {
    throw "SRAM programming failed."
}

Write-Host "SRAM programming complete."
