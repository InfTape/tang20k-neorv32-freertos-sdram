[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [string]$GowinRoot = "C:\Gowin\Gowin_V1.9.11.03_Education_x64",
    [int]$ObservationSeconds = 30
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$programmer = Join-Path $GowinRoot "Programmer/bin/programmer_cli.exe"
$transcript = ""

if (-not (Test-Path -LiteralPath $programmer)) {
    throw "Gowin programmer not found: $programmer"
}

$serial = [System.IO.Ports.SerialPort]::new(
    $Port,
    19200,
    [System.IO.Ports.Parity]::None,
    8,
    [System.IO.Ports.StopBits]::One
)
$serial.Handshake = [System.IO.Ports.Handshake]::None
$serial.ReadTimeout = 200

$serial.Open()
try {
    $serial.DiscardInBuffer()

    Write-Host "Reloading the FPGA configuration from persistent flash..."
    & $programmer --cable-index 1 --device GW2AR-18C --run 1
    if ($LASTEXITCODE -ne 0) {
        throw "FPGA reprogram command failed."
    }

    $deadline = [DateTime]::UtcNow.AddSeconds($ObservationSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 40
        $chunk = $serial.ReadExisting()
        if ($chunk) {
            $transcript += $chunk
            Write-Host -NoNewline $chunk
        }
    }
}
finally {
    $serial.Close()
    $serial.Dispose()
}

$log = Join-Path $root "build/persistent-boot-test.log"
[System.IO.File]::WriteAllText(
    $log,
    $transcript,
    (New-Object System.Text.UTF8Encoding($false))
)

if ($transcript -notmatch "Loading from SPI flash @0x00400000\.\.\. OK") {
    throw "Boot ROM did not load Stage 1 from persistent flash."
}
if ($transcript -notmatch "\[STAGE1\] SDRAM image verified; jumping") {
    throw "Stage 1 did not verify and launch the SDRAM image."
}
if ($transcript -notmatch "NEORV32 running FreeRTOS") {
    throw "FreeRTOS banner was not observed."
}
if ($transcript -notmatch "\[EXEC\] PC=0x90[0-7][0-9a-f]{5} SP=0x90[0-8][0-9a-f]{5} \(SDRAM\)") {
    throw "Code and stack were not proven to execute from SDRAM."
}
if ($transcript -notmatch "\[SDRAM\] PASS: 6291456 bytes") {
    throw "The persistent boot did not pass the 6 MiB SDRAM test."
}
if ($transcript -notmatch "\[PI\] throughput:") {
    throw "The Pi benchmark did not complete after persistent boot."
}
if ($transcript -notmatch "GPTMR IRQ Tick") {
    throw "The FreeRTOS timer task was not observed after persistent boot."
}

Write-Host "`nPersistent cold-boot path passed. Transcript: $log"
