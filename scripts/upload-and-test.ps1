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
$runtimeBaud = 115200
$baudSwitched = $false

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
            if (
                (-not $script:baudSwitched) -and
                ($text -match "\[UART\] SWITCH $runtimeBaud")
            ) {
                $serial.BaudRate = $runtimeBaud
                $script:baudSwitched = $true
                Write-Host "[HOST] UART switched to $runtimeBaud"
            }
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
if (-not $baudSwitched) {
    throw "The application did not switch its runtime UART to 115200 baud."
}
if ($transcript -notmatch "\[ICACHE\] 4 blocks x 64 bytes enabled") {
    throw "The application did not detect the configured instruction cache."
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
if ($transcript -notmatch "\[HEAP\] after tasks: [1-9][0-9]*/262144 bytes free") {
    throw "The application did not expose the 256 KiB SDRAM heap."
}
if ($transcript -notmatch "\[PI\] throughput:") {
    throw "The Pi benchmark did not complete during the observation window."
}
if ($transcript -notmatch "\[MUL\] 500000 multiplies:") {
    throw "The DSP-backed multiplication benchmark did not complete."
}
if ($transcript -notmatch "\[WDT\] available") {
    throw "The hardware watchdog was not detected."
}
if ($transcript -notmatch "\[SDRAM-STRESS\] pass 1") {
    throw "The background SDRAM stress task did not complete a pass."
}

Write-Host "`nHardware test passed. Transcript: $log"
