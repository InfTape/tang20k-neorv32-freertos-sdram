[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [string]$Firmware,
    [string]$Installer,
    [int]$ObservationSeconds = 20,
    [switch]$TestRollback,
    [switch]$ConfirmPersistentWrite
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$stage2SlotBytes = 1MB
$stage2HeaderBytes = 36
$flashPageBytes = 256
$installBaud = 115200
$runtimeBaud = 19200
$applicationBaud = 115200
$applicationBaudSwitched = $false

if (-not $ConfirmPersistentWrite) {
    throw "This writes Stage 2 to board flash. Re-run with -ConfirmPersistentWrite."
}

if ([string]::IsNullOrWhiteSpace($Firmware)) {
    $Firmware = Join-Path $root "build/stage3/freertos-sdram.bin"
}
if ([string]::IsNullOrWhiteSpace($Installer)) {
    $Installer = Join-Path $root "build/stage3/stage1-installer.bin"
}

$Firmware = (Resolve-Path -LiteralPath $Firmware).Path
$Installer = (Resolve-Path -LiteralPath $Installer).Path
$image = [System.IO.File]::ReadAllBytes($Firmware)
$installerImage = [System.IO.File]::ReadAllBytes($Installer)

if ($image.Length -lt $stage2HeaderBytes) {
    throw "Stage-2 image is too small to contain an IMG2 header."
}

$magic = [BitConverter]::ToUInt32($image, 0)
$formatVersion = [BitConverter]::ToUInt32($image, 4)
$headerSize = [BitConverter]::ToUInt32($image, 8)
$requestedVersion = [BitConverter]::ToUInt32($image, 12)
$baseAddress = [BitConverter]::ToUInt32($image, 16)
$payloadSize = [BitConverter]::ToUInt32($image, 20)
$flags = [BitConverter]::ToUInt32($image, 28)
if ($magic -ne [uint32]0x32474D49) {
    throw "Stage-2 image has an invalid IMG2 signature."
}
if (($formatVersion -ne 1) -or ($headerSize -ne $stage2HeaderBytes)) {
    throw "Stage-2 image has an unsupported header format."
}
if ($baseAddress -ne [Convert]::ToUInt32("90000000", 16)) {
    throw ("Stage-2 image has an unexpected load address: 0x{0:x8}" -f $baseAddress)
}
if (($requestedVersion -ne 0) -or ($flags -ne 0)) {
    throw "Stage-2 image must request automatic A/B versioning."
}
if (($payloadSize + $stage2HeaderBytes) -ne $image.Length) {
    throw "Stage-2 header size does not match the file length."
}
if ($image.Length -gt $stage2SlotBytes) {
    throw "Stage-2 image exceeds its 1 MiB flash slot."
}

& (Join-Path $PSScriptRoot "program-sram.ps1")

$serial = [System.IO.Ports.SerialPort]::new(
    $Port,
    $runtimeBaud,
    [System.IO.Ports.Parity]::None,
    8,
    [System.IO.Ports.StopBits]::One
)
$serial.Handshake = [System.IO.Ports.Handshake]::None
$serial.ReadTimeout = 10000
$serial.WriteTimeout = 15000
$transcript = ""

function Read-SerialUntil {
    param(
        [string]$Pattern,
        [int]$TimeoutSeconds
    )

    $text = ""
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 20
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

function Read-SerialFor {
    param([int]$Seconds)

    $text = ""
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 40
        $chunk = $serial.ReadExisting()
        if ($chunk) {
            $text += $chunk
            Write-Host -NoNewline $chunk
            if (
                (-not $script:applicationBaudSwitched) -and
                ($text -match "\[UART\] SWITCH $applicationBaud")
            ) {
                $serial.BaudRate = $applicationBaud
                $script:applicationBaudSwitched = $true
                Write-Host "[HOST] UART switched to $applicationBaud"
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

    $serial.Write($installerImage, 0, $installerImage.Length)
    $text = Read-SerialUntil -Pattern "OK\s+CMD:>" -TimeoutSeconds 15
    $transcript += $text
    if ($text -notmatch "OK\s+CMD:>") {
        throw "Bootloader did not accept the Stage-2 installer."
    }

    $serial.Write("e")
    $text = Read-SerialUntil `
        -Pattern "\[INSTALL\] SWITCH $installBaud" `
        -TimeoutSeconds 6
    $transcript += $text
    if ($text -notmatch "\[INSTALL\] SWITCH $installBaud") {
        throw "Stage-2 installer did not request the high-speed UART."
    }

    $serial.BaudRate = $installBaud
    $serial.Write("U")
    $text = Read-SerialUntil -Pattern "\[INSTALL\] READY HEADER" -TimeoutSeconds 6
    $transcript += $text
    if ($text -notmatch "\[INSTALL\] READY HEADER") {
        throw "Stage-2 installer did not request the image header."
    }

    $serial.Write($image, 0, $stage2HeaderBytes)
    $readyPattern = "\[INSTALL\] READY DATA $payloadSize"
    $text = Read-SerialUntil -Pattern $readyPattern -TimeoutSeconds 30
    $transcript += $text
    if ($text -notmatch $readyPattern) {
        throw "Stage-2 installer did not finish erasing the flash slot."
    }

    Write-Host ("Transferring {0} payload bytes..." -f $payloadSize)
    $imageOffset = $stage2HeaderBytes
    $flashAddress = $stage2HeaderBytes
    $remaining = [int]$payloadSize
    $nextProgress = 65536

    while ($remaining -gt 0) {
        $pageRoom = $flashPageBytes - ($flashAddress -band ($flashPageBytes - 1))
        $chunkBytes = [Math]::Min($remaining, $pageRoom)
        $serial.Write($image, $imageOffset, $chunkBytes)

        $ack = $serial.ReadByte()
        if ($ack -ne [int][char]'K') {
            throw ("Unexpected installer acknowledgement: 0x{0:x2}" -f $ack)
        }

        $imageOffset += $chunkBytes
        $flashAddress += $chunkBytes
        $remaining -= $chunkBytes
        $sent = [int]$payloadSize - $remaining
        if (($sent -ge $nextProgress) -or ($remaining -eq 0)) {
            Write-Host ("  {0}/{1} bytes" -f $sent, $payloadSize)
            while ($nextProgress -le $sent) {
                $nextProgress += 65536
            }
        }
    }

    $text = Read-SerialUntil `
        -Pattern "\[INSTALL\] SWITCH $runtimeBaud" `
        -TimeoutSeconds 10
    $transcript += $text
    if ($text -notmatch "\[INSTALL\] Stage-2 flash installation complete") {
        throw "Stage-2 installer did not commit the image header."
    }
    if ($text -notmatch "\[INSTALL\] SWITCH $runtimeBaud") {
        throw "Stage-2 installer did not restore the runtime UART baud rate."
    }

    $serial.BaudRate = $runtimeBaud
    $serial.Write($(if ($TestRollback) { "X" } else { "R" }))
    $text = Read-SerialFor -Seconds $ObservationSeconds
    $transcript += $text
}
finally {
    $serial.Close()
    $serial.Dispose()
}

$log = Join-Path $root "build/stage2-flash-install.log"
[System.IO.File]::WriteAllText(
    $log,
    $transcript,
    (New-Object System.Text.UTF8Encoding($false))
)

if ($transcript -notmatch "NEORV32 running FreeRTOS") {
    throw "FreeRTOS banner was not observed after installing Stage 2."
}
if (-not $applicationBaudSwitched) {
    throw "The application did not switch its runtime UART to 115200 baud."
}
if ($transcript -notmatch "\[ICACHE\] 4 blocks x 64 bytes enabled") {
    throw "The application did not detect the configured instruction cache."
}
if ($transcript -notmatch "\[EXEC\] PC=0x90[0-7][0-9a-f]{5} SP=0x90[0-8][0-9a-f]{5} \(SDRAM\)") {
    throw "The installed application did not prove SDRAM execution."
}
if ($transcript -notmatch "\[SDRAM\] PASS: 6291456 bytes") {
    throw "The installed application did not pass the 6 MiB SDRAM test."
}
if ($transcript -notmatch "\[HEAP\] after tasks: [1-9][0-9]*/262144 bytes free") {
    throw "The installed application did not expose the 256 KiB SDRAM heap."
}
if ($transcript -notmatch "\[PI\] throughput:") {
    throw "The Pi benchmark did not complete after installing Stage 2."
}
if ($transcript -notmatch "\[MUL\] 500000 multiplies:") {
    throw "The DSP-backed multiplication benchmark did not complete."
}
if ($transcript -notmatch "GPTMR IRQ Tick") {
    throw "The FreeRTOS timer task was not observed after installing Stage 2."
}
if ($transcript -notmatch "\[WDT\] available") {
    throw "The hardware watchdog was not detected."
}
if ($transcript -notmatch "\[SDRAM-STRESS\] pass 1") {
    throw "The background SDRAM stress task did not complete a pass."
}
if ($TestRollback) {
    if ($transcript -notmatch "\[INSTALL\] TEST: corrupting newest slot") {
        throw "The installer did not inject the requested Stage-2 fault."
    }
    if ($transcript -notmatch "payload CRC32 mismatch") {
        throw "Stage 1 did not detect the intentionally corrupted payload."
    }
    if ($transcript -notmatch "\[STAGE1\] Booting slot [AB]") {
        throw "Stage 1 did not boot the older rollback slot."
    }
}

if ($TestRollback) {
    Write-Host "`nA/B CRC rollback verified. The newest slot remains intentionally invalid."
} else {
    Write-Host "`nStage 2 installed and verified."
}
Write-Host "Transcript: $log"
