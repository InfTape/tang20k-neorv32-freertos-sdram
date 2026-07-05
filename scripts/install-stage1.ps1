[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [string]$Firmware,
    [switch]$ConfirmPersistentWrite
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot

if (-not $ConfirmPersistentWrite) {
    throw "This writes Stage 1 to board flash. Re-run with -ConfirmPersistentWrite."
}
if ([string]::IsNullOrWhiteSpace($Firmware)) {
    $Firmware = Join-Path $root "build/stage3/stage1-loader.bin"
}

$Firmware = (Resolve-Path -LiteralPath $Firmware).Path
$image = [System.IO.File]::ReadAllBytes($Firmware)
$transcript = ""

& (Join-Path $PSScriptRoot "program-sram.ps1")

$serial = [System.IO.Ports.SerialPort]::new(
    $Port,
    19200,
    [System.IO.Ports.Parity]::None,
    8,
    [System.IO.Ports.StopBits]::One
)
$serial.Handshake = [System.IO.Ports.Handshake]::None
$serial.ReadTimeout = 200
$serial.WriteTimeout = 15000

function Read-SerialUntil {
    param(
        [string]$Pattern,
        [int]$TimeoutSeconds
    )

    $text = ""
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 40
        $chunk = $serial.ReadExisting()
        if ($chunk) {
            $text += $chunk
            Write-Host -NoNewline $chunk
            if ($text -match $Pattern) {
                break
            }
        }
    }
    return $text
}

$serial.Open()
try {
    $serial.DiscardInBuffer()
    $serial.Write(" ")

    $text = Read-SerialUntil -Pattern "CMD:>" -TimeoutSeconds 6
    $transcript += $text
    if ($text -notmatch "CMD:>") {
        throw "Bootloader prompt not found."
    }

    $serial.Write("u")
    $text = Read-SerialUntil -Pattern "Awaiting neorv32_exe\.bin" -TimeoutSeconds 4
    $transcript += $text
    if ($text -notmatch "Awaiting neorv32_exe\.bin") {
        throw "Bootloader did not enter upload mode."
    }

    $serial.Write($image, 0, $image.Length)
    $text = Read-SerialUntil -Pattern "OK\s+CMD:>" -TimeoutSeconds 15
    $transcript += $text
    if ($text -notmatch "OK\s+CMD:>") {
        throw "Bootloader did not accept the Stage-1 image."
    }

    $serial.Write("s")
    $text = Read-SerialUntil -Pattern "to flash @0x00400000\? \(y/n\)" -TimeoutSeconds 6
    $transcript += $text
    if ($text -notmatch "to flash @0x00400000\? \(y/n\)") {
        throw "Bootloader did not request confirmation for flash 0x00400000."
    }

    $serial.Write("y")
    $text = Read-SerialUntil -Pattern "Flashing\.\.\.\s+OK\s+CMD:>" -TimeoutSeconds 30
    $transcript += $text
    if ($text -notmatch "Flashing\.\.\.\s+OK\s+CMD:>") {
        throw "Bootloader did not confirm the persistent Stage-1 write."
    }
}
finally {
    $serial.Close()
    $serial.Dispose()
}

$log = Join-Path $root "build/stage1-flash-install.log"
[System.IO.File]::WriteAllText(
    $log,
    $transcript,
    (New-Object System.Text.UTF8Encoding($false))
)

Write-Host "`nStage 1 installed persistently at flash 0x00400000. Transcript: $log"
