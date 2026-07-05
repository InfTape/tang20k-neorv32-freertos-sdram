[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$toolsRoot = Join-Path $root ".tools"
$downloads = Join-Path $toolsRoot "downloads"

$packages = @(
    @{
        Name = "xpack-riscv-none-elf-gcc-14.2.0-3-win32-x64.zip"
        Url = "https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v14.2.0-3/xpack-riscv-none-elf-gcc-14.2.0-3-win32-x64.zip"
        Sha256 = "9bb15efdeca256532c4a83ce6462c7dc1f9cfebe1f1f43d581b2ad7d077209b6"
        Directory = "xpack-riscv-none-elf-gcc-14.2.0-3"
    },
    @{
        Name = "xpack-windows-build-tools-4.4.1-3-win32-x64.zip"
        Url = "https://github.com/xpack-dev-tools/windows-build-tools-xpack/releases/download/v4.4.1-3/xpack-windows-build-tools-4.4.1-3-win32-x64.zip"
        Sha256 = "113d4dfdbbc56dc9b865c9f75d38cd0da82f0d7094187e6f7a803fe6eef1d218"
        Directory = "xpack-windows-build-tools-4.4.1-3"
    }
)

New-Item -ItemType Directory -Force -Path $downloads | Out-Null

foreach ($package in $packages) {
    $archive = Join-Path $downloads $package.Name
    $destination = Join-Path $toolsRoot $package.Directory

    if (-not (Test-Path -LiteralPath $archive)) {
        Write-Host "Downloading $($package.Name)..."
        Invoke-WebRequest -Uri $package.Url -OutFile $archive
    }

    $actualHash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $package.Sha256) {
        throw "SHA-256 mismatch for $($package.Name): $actualHash"
    }

    if (-not (Test-Path -LiteralPath $destination)) {
        Write-Host "Extracting $($package.Name)..."
        Expand-Archive -LiteralPath $archive -DestinationPath $toolsRoot -Force
    }
}

Push-Location $root
try {
    git submodule update --init --recursive
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to initialize Git submodules."
    }
}
finally {
    Pop-Location
}

$gcc = Join-Path $toolsRoot "xpack-riscv-none-elf-gcc-14.2.0-3/bin/riscv-none-elf-gcc.exe"
$make = Join-Path $toolsRoot "xpack-windows-build-tools-4.4.1-3/bin/make.exe"

& $gcc --version | Select-Object -First 1
& $make --version | Select-Object -First 1
Write-Host "Tool bootstrap complete."
