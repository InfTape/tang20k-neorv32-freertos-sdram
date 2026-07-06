[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [int]$ObservationSeconds = 60,
    [int]$MinimumStressPass = 40
)

$ErrorActionPreference = "Stop"

& (Join-Path $PSScriptRoot "test-persistent-boot.ps1") `
    -Port $Port `
    -ObservationSeconds $ObservationSeconds `
    -MinimumStressPass $MinimumStressPass

if ($LASTEXITCODE -ne 0) {
    throw "SDRAM stress test failed."
}

Write-Host (
    "SDRAM stress test passed for {0} seconds (at least {1} passes)." -f
    $ObservationSeconds,
    $MinimumStressPass
)
