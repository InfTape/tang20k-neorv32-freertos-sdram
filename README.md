# Tang Nano 20K + NEORV32 + FreeRTOS

这个工程在 Tang Nano 20K 上实现 54 MHz NEORV32 RV32IMC，并完成第三阶段启动：

1. FPGA 从板载 SPI Flash 加载硬件配置。
2. NEORV32 Boot ROM 从 `0x00400000` 把 Stage1 加载到 16 KiB IMEM。
3. Stage1 从 `0x00410000` 把 FreeRTOS 镜像复制到 SDRAM `0x90000000`。
4. 校验通过后，CPU 从 SDRAM 执行 FreeRTOS；代码、数据、heap 和栈都在 SDRAM。

板载 8 MiB SDRAM 映射为 `0x90000000`–`0x907fffff`。当前划分：

| 地址范围 | 用途 |
| --- | --- |
| `0x90000000`–`0x900fffff` | FreeRTOS 代码/只读数据 |
| `0x90100000`–`0x901fffff` | `.data`、`.bss`、heap、栈 |
| `0x90200000`–`0x907fffff` | 6 MiB 测试缓存/大数组 |

硬件还保留 16 KiB IMEM 和 8 KiB DMEM，供 Boot ROM、Stage1 和 UART 恢复使用。

## 配置

- NEORV32 `rv32imc_zicsr_zifencei`，54 MHz
- FPGA 内部 rPLL：27 MHz 输入，54 MHz 系统时钟，864 MHz VCO
- FreeRTOS V11.1.0+
- CLINT/MTIME、GPTMR、UART0、GPIO、SPI、XBUS
- UART0：19200 baud，8N1
- LED1：FreeRTOS 队列每 5000 ms 触发一次翻转
- GPTMR：每 4 秒输出一次 `GPTMR IRQ Tick`

## 构建

在 PowerShell 中执行：

```powershell
.\scripts\bootstrap-tools.ps1
.\scripts\build-stage3.ps1
.\scripts\build-fpga.ps1
```

主要输出：

- `build/stage3/stage1-loader.bin`：Flash → SDRAM 加载器
- `build/stage3/stage1-installer.bin`：包含 Stage2 的一次性安装器
- `build/stage3/freertos-sdram.bin`：链接到 `0x90000000` 的 FreeRTOS 镜像
- `build/fpga/tang20k-neorv32/impl/pnr/tang-nano-20k.fs`：FPGA 位流

## 仅在 SRAM 中测试

这不会改写持久配置：

```powershell
.\scripts\program-sram.ps1
.\scripts\upload-and-test.ps1 `
  -Port COM8 `
  -Firmware .\build\stage3\stage1-loader.bin `
  -ObservationSeconds 20
```

## 安装第三阶段到 Flash

这些命令会改写板载 Flash：

```powershell
# FPGA 配置写入 Flash 0x000000
.\scripts\program-fpga-flash.ps1 -ConfirmPersistentWrite

# Stage2 FreeRTOS 写入 Flash 0x00410000
.\scripts\program-sram.ps1
.\scripts\upload-and-test.ps1 `
  -Port COM8 `
  -Firmware .\build\stage3\stage1-installer.bin `
  -ObservationSeconds 20

# Stage1 写入 Flash 0x00400000
.\scripts\install-stage1.ps1 -Port COM8 -ConfirmPersistentWrite

# 不经 UART 上传，重新从 Flash 启动并验证
.\scripts\test-persistent-boot.ps1 -Port COM8
```

只改 FreeRTOS 时，重新运行 Stage2 installer 即可；只改 Stage1 时，重新运行
`install-stage1.ps1`；硬件 RTL 变化后才需要重写 FPGA 配置。

## 实板结果

2026-07-05 的持久冷启动测试：

```text
Loading from SPI flash @0x00400000... OK
[STAGE1] Copying 12088 bytes to 0x90000000
[STAGE1] SDRAM image verified; jumping to 0x90000000
<<< NEORV32 running FreeRTOS V11.1.0+ >>>
[SDRAM] PASS: 6291456 bytes, 4422 ms, 2778 KiB/s aggregate
[EXEC] PC=0x900005f2 SP=0x901fffc0 (SDRAM)
[PI] time: 1675 ms
[PI] throughput: 597000 iterations/s
GPTMR IRQ Tick
```

`PC` 和 `SP` 同时位于 `0x90xxxxxx`，证明代码和任务栈都在 SDRAM。完整串口记录位于
`build/persistent-boot-test.log`。

## SDRAM bridge

SDRAM 控制器支持 32 位读写、4 路字节使能、自动预充电和周期刷新：

- `hardware/sdram/neorv32_xbus_sdram_bridge.v`
- `hardware/sdram/tang20k_sdram.v`

bridge 会在刷新占用 SDRAM 时保留 NEORV32 XBUS 的 pending cycle，并在刷新结束后
完成原请求；同时按 `STB` 边沿处理连续取指，避免随机 load/store timeout。

## 时钟、时序和资源

最终 Gowin PnR 结果：

- 目标时钟：54.000 MHz
- 实际 Fmax：68.827 MHz
- 最差 setup 裕量：3.989 ns
- 最差 hold 裕量：0.325 ns
- setup/hold 违例：0/0
- Logic：3981 / 20736（20%）
- BSRAM：16 / 46（35%）
- rPLL：1 / 2（50%）

圆周率测试的说明和历史对比见 [`BENCHMARK.md`](BENCHMARK.md)。

## 版本与依据

- [Tang Nano 20K NEORV32 上游工程](https://github.com/stnolting/neorv32-setups/tree/main/gowineda/tang-nano-20k)
- [NEORV32 FreeRTOS 移植](https://github.com/stnolting/neorv32-freertos)
- [nand2mario Tang Nano 20K SDRAM 控制器](https://github.com/nand2mario/sdram-tang-nano-20k)
- [JP 的 Tang Nano 20K 教程](https://www.jpfau.org/blog/tang20k-neorv32/)
