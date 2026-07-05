[CmdletBinding()]
param(
    [string]$GowinRoot = "C:\Gowin\Gowin_V1.9.11.03_Education_x64"
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$gwsh = Join-Path $GowinRoot "IDE/bin/gw_sh.exe"
$setupDirectory = Join-Path $root "third_party/neorv32-setups/gowineda/tang-nano-20k"
$createScript = Join-Path $setupDirectory "create_project.tcl"
$projectParent = Join-Path $root "build/fpga"
$projectName = "tang20k-neorv32"
$projectDirectory = Join-Path $projectParent $projectName
$projectFile = Join-Path $projectDirectory "$projectName.gprj"
$runScript = Join-Path $PSScriptRoot "gowin-run-all.tcl"
$timingConstraint = Join-Path $root "constraints/tang-nano-20k.sdc"
$pinConstraint = Join-Path $root "constraints/tang-nano-20k.cst"
$topTemplate = Join-Path $root "hardware/neorv32_test_setup_bootloader_54mhz.vhd"
$pllSource = Join-Path $root "hardware/tang20k_pll_54mhz.v"
$sdramController = Join-Path $root "hardware/sdram/tang20k_sdram.v"
$sdramBridge = Join-Path $root "hardware/sdram/neorv32_xbus_sdram_bridge.v"

if (-not (Test-Path -LiteralPath $gwsh)) {
    throw "Gowin shell not found: $gwsh"
}
if (-not (Test-Path -LiteralPath $createScript)) {
    throw "Tang Nano 20K setup missing. Run scripts/bootstrap-tools.ps1 first."
}
foreach ($requiredSource in @($topTemplate, $pinConstraint, $timingConstraint)) {
    if (-not (Test-Path -LiteralPath $requiredSource)) {
        throw "Required FPGA source missing: $requiredSource"
    }
}
foreach ($hardwareSource in @($pllSource, $sdramController, $sdramBridge)) {
    if (-not (Test-Path -LiteralPath $hardwareSource)) {
        throw "Required hardware source missing: $hardwareSource"
    }
}

if (-not (Test-Path -LiteralPath $projectFile)) {
    New-Item -ItemType Directory -Force -Path $projectParent | Out-Null
    $projectParentTcl = $projectParent.Replace("\", "/")

    Push-Location $setupDirectory
    try {
        & $gwsh $createScript `
            --project-name $projectName `
            --project-path $projectParentTcl
        if ($LASTEXITCODE -ne 0) {
            throw "Gowin project generation failed."
        }
    }
    finally {
        Pop-Location
    }
}
else {
    Write-Host "Reusing generated Gowin project: $projectFile"
}

$topFile = Join-Path $projectDirectory "src/neorv32_test_setup_bootloader.vhd"
$pinFile = Join-Path $projectDirectory "src/tang-nano-20k_test_setup_bootloader.cst"
Copy-Item -LiteralPath $topTemplate -Destination $topFile -Force
Copy-Item -LiteralPath $pinConstraint -Destination $pinFile -Force

& $gwsh $runScript `
    $projectFile `
    $timingConstraint `
    $pllSource `
    $sdramController `
    $sdramBridge
if ($LASTEXITCODE -ne 0) {
    throw "Gowin synthesis/place-and-route failed."
}

$bitstream = Join-Path $projectDirectory "impl/pnr/tang-nano-20k.fs"
if (-not (Test-Path -LiteralPath $bitstream)) {
    throw "Gowin completed without the expected bitstream: $bitstream"
}

Write-Host "FPGA bitstream: $bitstream"
