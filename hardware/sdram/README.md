# Tang Nano 20K SDRAM integration

`tang20k_sdram.v` is derived from the
[nand2mario/sdram-tang-nano-20k](https://github.com/nand2mario/sdram-tang-nano-20k)
low-latency controller by nand2mario. The upstream project and this derivative
are provided under the Apache License 2.0; see `LICENSE-Apache-2.0.txt`.

This derivative changes the logic-side interface to native 32-bit data with
four byte enables, adds explicit reset behavior and open-row tracking, and
connects it to the NEORV32 XBUS through `neorv32_xbus_sdram_bridge.v`.

The 8 MiB memory is mapped at `0x90000000`–`0x907fffff`. The bridge issues an
auto-refresh at least once every 15 microseconds, preserves XBUS strobes that
arrive during refresh, and uses the phase-shifted 54 MHz SDRAM clock produced
by the board rPLL. Sequential accesses to the same SDRAM row skip redundant
precharge/activate commands.
