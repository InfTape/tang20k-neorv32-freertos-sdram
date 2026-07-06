[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [int]$TimeoutSeconds = 45
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$applicationBaud = 115200
$bootBaud = 19200
$transcript = ""
$returnedToBootBaud = $false
$returnedToApplicationBaud = $false

$serial = [System.IO.Ports.SerialPort]::new(
    $Port,
    $applicationBaud,
    [System.IO.Ports.Parity]::None,
    8,
    [System.IO.Ports.StopBits]::One
)
$serial.Handshake = [System.IO.Ports.Handshake]::None
$serial.ReadTimeout = 200
$serial.WriteTimeout = 2000

$serial.Open()
try {
    $serial.DiscardInBuffer()
    $serial.Write("W")

    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 20
        $chunk = $serial.ReadExisting()
        if ($chunk) {
            $transcript += $chunk
            Write-Host -NoNewline $chunk
            if ($transcript -match "\[WDT-TEST\] feeding stopped") {
                break
            }
        }
    }
    if ($transcript -notmatch "\[WDT-TEST\] feeding stopped") {
        throw "The running application did not accept the WDT test command."
    }

    # No more feeds: the 15-second hardware timeout returns execution to the
    # Boot ROM, whose recovery console deliberately remains at 19200 baud.
    $serial.BaudRate = $bootBaud
    $returnedToBootBaud = $true
    Write-Host "[HOST] Waiting at $bootBaud baud for the watchdog reset..."

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 40
        $chunk = $serial.ReadExisting()
        if ($chunk) {
            $transcript += $chunk
            Write-Host -NoNewline $chunk
            if (
                (-not $returnedToApplicationBaud) -and
                ($transcript -match "\[UART\] SWITCH $applicationBaud")
            ) {
                $serial.BaudRate = $applicationBaud
                $returnedToApplicationBaud = $true
                Write-Host "[HOST] UART switched back to $applicationBaud"
            }
            if ($transcript -match "\[WDT\] available, previous reset cause=2") {
                break
            }
        }
    }
}
finally {
    $serial.Close()
    $serial.Dispose()
}

$log = Join-Path $root "build/watchdog-test.log"
[System.IO.File]::WriteAllText(
    $log,
    $transcript,
    (New-Object System.Text.UTF8Encoding($false))
)

if (-not $returnedToBootBaud) {
    throw "The host did not return to the Boot ROM baud rate."
}
if ($transcript -notmatch "Loading from SPI flash @0x00400000\.\.\. OK") {
    throw "The Boot ROM did not restart after the watchdog timeout."
}
if ($transcript -notmatch "\[STAGE1\] Booting slot [AB]") {
    throw "Stage 1 did not restart a valid Stage-2 slot."
}
if (-not $returnedToApplicationBaud) {
    throw "The restarted application did not request 115200 baud."
}
if ($transcript -notmatch "\[WDT\] available, previous reset cause=2") {
    throw "The WDT did not report a timeout reset cause."
}

Write-Host "`nHardware watchdog timeout/reset passed. Transcript: $log"
