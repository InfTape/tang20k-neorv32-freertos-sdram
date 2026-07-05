[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [string]$Firmware,
    [int]$ObservationSeconds = 20
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($Firmware)) {
    $Firmware = Join-Path $root "build/firmware/neorv32_exe.bin"
}
$Firmware = (Resolve-Path -LiteralPath $Firmware).Path
$image = [System.IO.File]::ReadAllBytes($Firmware)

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

$transcript = ""
$serial.Open()
try {
    $serial.DiscardInBuffer()

    # Abort the bootloader countdown. Run program-sram.ps1 immediately before
    # this script so the processor is guaranteed to be in the bootloader.
    $serial.Write(" ")
    $bootText = Read-SerialUntil -Pattern "CMD:>" -TimeoutSeconds 6
    $transcript += $bootText
    if ($bootText -notmatch "CMD:>") {
        throw "Bootloader prompt not found. Run scripts/program-sram.ps1 and retry immediately."
    }

    $serial.Write("u")
    $uploadPrompt = Read-SerialUntil -Pattern "Awaiting neorv32_exe\.bin" -TimeoutSeconds 4
    $transcript += $uploadPrompt
    if ($uploadPrompt -notmatch "Awaiting neorv32_exe\.bin") {
        throw "Bootloader did not enter upload mode."
    }

    $serial.Write($image, 0, $image.Length)
    $uploadResult = Read-SerialUntil -Pattern "OK\s+CMD:>" -TimeoutSeconds 15
    $transcript += $uploadResult
    if ($uploadResult -notmatch "OK\s+CMD:>") {
        throw "Bootloader did not confirm the firmware image."
    }

    $serial.Write("e")
    $runText = Read-SerialUntil -Pattern "(?!)" -TimeoutSeconds $ObservationSeconds
    $transcript += $runText
}
finally {
    $serial.Close()
    $serial.Dispose()
}

$log = Join-Path $root "build/hardware-test.log"
[System.IO.File]::WriteAllText(
    $log,
    $transcript,
    (New-Object System.Text.UTF8Encoding($false))
)

if ($transcript -notmatch "NEORV32 running FreeRTOS") {
    throw "FreeRTOS banner was not observed."
}
if ($transcript -match "Incorrect 'configCPU_CLOCK_HZ'") {
    throw "Firmware and hardware clock configurations do not match."
}
if ($transcript -notmatch "GPTMR IRQ Tick") {
    throw "The GPTMR interrupt did not fire while FreeRTOS was running."
}
if ($transcript -notmatch "\[EXEC\] PC=0x90[0-7][0-9a-f]{5} SP=0x90[0-8][0-9a-f]{5} \(SDRAM\)") {
    throw "The application did not prove that code and stack are executing from SDRAM."
}
if ($transcript -notmatch "\[SDRAM\] PASS: 6291456 bytes") {
    throw "The external 6 MiB SDRAM test buffer did not pass."
}
if ($transcript -notmatch "\[PI\] throughput:") {
    throw "The Pi benchmark did not complete during the observation window."
}

Write-Host "`nHardware test passed. Transcript: $log"
