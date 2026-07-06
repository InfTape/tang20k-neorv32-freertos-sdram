[CmdletBinding()]
param(
    [string]$Port = "COM8",
    [string]$GowinRoot = "C:\Gowin\Gowin_V1.9.11.03_Education_x64",
    [int]$ObservationSeconds = 30,
    [int]$MinimumStressPass = 1
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$programmer = Join-Path $GowinRoot "Programmer/bin/programmer_cli.exe"
$transcript = ""
$runtimeBaud = 115200
$baudSwitched = $false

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
            if (
                (-not $baudSwitched) -and
                ($transcript -match "\[UART\] SWITCH $runtimeBaud")
            ) {
                while ($serial.BytesToRead -gt 0) {
                    $tail = $serial.ReadExisting()
                    $transcript += $tail
                    Write-Host -NoNewline $tail
                }
                $serial.BaudRate = $runtimeBaud
                $baudSwitched = $true
                Write-Host "[HOST] UART switched to $runtimeBaud"
            }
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
if ($transcript -notmatch "\[STAGE1\] Slot [AB] image verified in SDRAM") {
    throw "Stage 1 did not verify and launch the SDRAM image."
}
if ($transcript -notmatch "\[STAGE1\] Flash-to-SDRAM: [0-9]+ ms") {
    throw "Stage 1 did not report the optimized streaming SPI load."
}
if ($transcript -notmatch "NEORV32 running FreeRTOS") {
    throw "FreeRTOS banner was not observed."
}
if (-not $baudSwitched) {
    throw "The application did not switch its runtime UART to 115200 baud."
}
if ($transcript -notmatch "\[ICACHE\] 4 blocks x 64 bytes enabled") {
    throw "The application did not detect the configured instruction cache."
}
if ($transcript -notmatch "\[EXEC\] PC=0x90[0-7][0-9a-f]{5} SP=0x90[0-8][0-9a-f]{5} \(SDRAM\)") {
    throw "Code and stack were not proven to execute from SDRAM."
}
if ($transcript -notmatch "\[SDRAM\] PASS: 6291456 bytes") {
    throw "The persistent boot did not pass the 6 MiB SDRAM test."
}
if ($transcript -notmatch "\[HEAP\] after tasks: [1-9][0-9]*/262144 bytes free") {
    throw "The persistent boot did not expose the 256 KiB SDRAM heap."
}
if ($transcript -notmatch "\[PI\] throughput:") {
    throw "The Pi benchmark did not complete after persistent boot."
}
if ($transcript -notmatch "\[MUL\] 500000 multiplies:") {
    throw "The DSP-backed multiplication benchmark did not complete."
}
if ($transcript -notmatch "\[WDT\] available") {
    throw "The hardware watchdog was not detected."
}
$stressMatches = [regex]::Matches(
    $transcript,
    "\[SDRAM-STRESS\] pass ([0-9]+)"
)
$maximumStressPass = 0
foreach ($match in $stressMatches) {
    $pass = [int]$match.Groups[1].Value
    if ($pass -gt $maximumStressPass) {
        $maximumStressPass = $pass
    }
}
if ($maximumStressPass -lt $MinimumStressPass) {
    throw (
        "Background SDRAM stress reached pass {0}; pass {1} was required." -f
        $maximumStressPass,
        $MinimumStressPass
    )
}
if ($transcript -match "(FreeRTOS_FAULT|\[SDRAM(-STRESS)?\].*(FAIL|mismatch))") {
    throw "A FreeRTOS or SDRAM fault appeared during the observation window."
}
if ($transcript -notmatch "GPTMR IRQ Tick") {
    throw "The FreeRTOS timer task was not observed after persistent boot."
}

Write-Host "`nPersistent cold-boot path passed. Transcript: $log"
