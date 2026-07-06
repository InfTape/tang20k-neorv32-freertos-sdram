# Tang Nano 20K + NEORV32 + FreeRTOS

这个工程在 Tang Nano 20K 上实现 54 MHz NEORV32 RV32IMC，并让完整的
FreeRTOS V11.1.0+ 从板载 Flash 加载到 8 MiB SDRAM 后运行。

启动链如下：

1. FPGA 从板载 SPI Flash 加载硬件配置。
2. NEORV32 Boot ROM 从 Flash `0x00400000` 把 Stage1 加载到 16 KiB IMEM。
3. Stage1 检查 Stage2 A/B 槽的 IMG2 头、版本号和 CRC32，优先加载较新版本。
4. Stage1 以 6.75 MHz 连续 SPI 读取，把镜像搬到 SDRAM `0x90000000`。
5. 端到端 CRC32 通过后，CPU 从 SDRAM 执行 FreeRTOS；新槽损坏时自动回滚旧槽。

## 内存与 Flash

板载 8 MiB SDRAM 映射为 `0x90000000`–`0x907fffff`：

| 地址范围 | 用途 |
| --- | --- |
| `0x90000000`–`0x900fffff` | FreeRTOS 代码和只读数据 |
| `0x90100000`–`0x901fffff` | `.data`、`.bss`、heap、任务栈 |
| `0x90200000`–`0x907effff` | 应用大数组/测试缓存 |
| `0x907f0000`–`0x907fffff` | 64 KiB 后台 SDRAM scrub 区 |

FreeRTOS `heap_4` 的 256 KiB arena 位于第二个 SDRAM MiB。16 KiB IMEM 和
8 KiB DMEM 保留给 Boot ROM、Stage1 与 UART 恢复，不再限制应用大小。

板载 8 MiB SPI Flash 的分区：

| Flash 地址范围 | 用途 |
| --- | --- |
| `0x000000`–`0x0fffff` | FPGA 配置保留区 |
| `0x100000`–`0x3fffff` | 预留 |
| `0x400000`–`0x40ffff` | Stage1 |
| `0x410000`–`0x50ffff` | Stage2 A，最大 1 MiB |
| `0x510000`–`0x60ffff` | Stage2 B，最大 1 MiB |
| `0x610000`–`0x7fffff` | 未来 littlefs，约 1.94 MiB |

## 当前硬件配置

- NEORV32 `rv32imc_zicsr_zifencei`，54 MHz
- 27 MHz → 54 MHz Gowin rPLL，864 MHz VCO
- 256 B I-cache（4 块 × 64 B）
- M 扩展快速乘法，综合为 2 个 DSP
- 16 深度 UART RX/TX FIFO、8 深度 SPI FIFO
- CLINT/MTIME、GPTMR、GPIO、SPI、XBUS、硬件 WDT
- Boot ROM/Stage1 恢复串口 19200 baud；应用自动切换到 115200 baud
- LED1 由 FreeRTOS 队列每 5000 ms 翻转一次

SDRAM 控制器会保留已激活的行，顺序访问命中时省去重复的
precharge/activate；刷新期间到达的一拍 XBUS 请求由 bridge 锁存，cache line
refill 不会丢请求。

## 应用解耦

`firmware/main.c` 只负责板级初始化、FreeRTOS hooks、UART、WDT 和异常处理。
应用文件只需实现：

```c
void application_start(void);
```

默认应用是 `firmware/blinky.c`。切换 MNIST 或 W5500 应用时无需改平台入口：

```powershell
.\scripts\build-stage3.ps1 -Application mnist.c
```

指定的源文件放在 `firmware` 目录；`firmware/makefile` 的 `APPLICATION` 变量也可
直接覆盖。

## 构建与安装

```powershell
.\scripts\bootstrap-tools.ps1
.\scripts\build-stage3.ps1
.\scripts\build-fpga.ps1
```

主要输出：

- `build/stage3/stage1-loader.bin`：Flash → SDRAM 加载器
- `build/stage3/stage1-installer.bin`：UART 流式 A/B 安装器
- `build/stage3/freertos-sdram.bin`：IMG2 FreeRTOS 镜像
- `build/fpga/tang20k-neorv32/impl/pnr/tang-nano-20k.fs`：FPGA 位流

仅在 SRAM 中测试，不改持久 FPGA 配置：

```powershell
.\scripts\program-sram.ps1
.\scripts\upload-and-test.ps1 `
  -Port COM8 `
  -Firmware .\build\stage3\stage1-loader.bin
```

写入板载 Flash：

```powershell
.\scripts\program-fpga-flash.ps1 -ConfirmPersistentWrite
.\scripts\install-stage2.ps1 -Port COM8 -ConfirmPersistentWrite
.\scripts\install-stage1.ps1 -Port COM8 -ConfirmPersistentWrite
.\scripts\test-persistent-boot.ps1 -Port COM8
```

Stage2 installer 总是覆盖无效或版本较旧的槽。它先校验 36 字节 IMG2 头，再按
页流式写正文；正文 CRC32 通过后才最后提交带版本号和自身 CRC32 的头部，因此
传输中断不会产生可启动的半成品。

## 可靠性测试

```powershell
# 故意改坏最新槽正文，确认 CRC32 失败后自动启动旧槽。
# 测试后应再正常安装两次，使 A/B 都恢复为有效版本。
.\scripts\install-stage2.ps1 `
  -Port COM8 `
  -TestRollback `
  -ConfirmPersistentWrite

# 当前运行中的应用必须处于 115200 baud。
# 命令停止喂狗，验证 15 秒超时、硬件复位和 reset cause=2。
.\scripts\test-watchdog.ps1 -Port COM8

# 从持久 Flash 冷启动，执行 6 MiB全量测试和至少 40 轮后台 scrub。
.\scripts\test-sdram-stress.ps1 -Port COM8
```

2026-07-05 已在实板完成一次真实 A/B 故障注入：A v3 正文被改坏，Stage1 检出
CRC32 不一致后自动加载 B v2；之后 A/B 均已恢复，当前持久槽为 A v7、B v6。
同日 WDT 超时复位与 60 秒/40 轮 SDRAM 压力测试均通过。

## 实板性能

持久冷启动的关键输出：

```text
[STAGE1] Headers: A=valid(v7) B=valid(v6)
[STAGE1] Flash-to-SDRAM: 76 ms, 171 KiB/s
[ICACHE] 4 blocks x 64 bytes enabled
[WDT] available, previous reset cause=0, timeout=15 s
<<< NEORV32 running FreeRTOS V11.1.0+ >>>
[SDRAM] PASS: 6291456 bytes, 2883 ms, 4262 KiB/s aggregate
[EXEC] PC=0x9000085a SP=0x901fffc0 (SDRAM)
[HEAP] after tasks: 258752/262144 bytes free
[PI] cycles: 60327010
[PI] time: 1117 ms
[PI] throughput: 895000 iterations/s
[MUL] 500000 multiplies: 5526871 cycles, 11 cycles/multiply
[SDRAM-STRESS] pass 40, 64 KiB verified
```

与原来的单字、每次自动关闭行控制器相比，6 MiB 读写聚合带宽从 2779 提升到
4262 KiB/s，约提高 53%。I-cache 把 π 测试从 90,488,607 周期降到约
60,327,010 周期，基本消除了 SDRAM 无缓存取指造成的 50.6% 回退。

完整记录位于：

- `build/persistent-boot-test.log`
- `build/watchdog-test.log`
- `build/stage2-flash-install.log`

## 时序和资源

最终 Gowin PnR 结果：

- 目标时钟：54.000 MHz
- 实际 Fmax：71.027 MHz
- setup/hold 违例：0/0
- Logic：5615 / 20736（28%）
- Register：4326 / 15915（28%）
- BSRAM：16 / 46（35%）
- DSP：2 / 24（9%）
- rPLL：1 / 2（50%）

圆周率测试的历史对比见 [`BENCHMARK.md`](BENCHMARK.md)。

## 版本与依据

- [Tang Nano 20K NEORV32 上游工程](https://github.com/stnolting/neorv32-setups/tree/main/gowineda/tang-nano-20k)
- [NEORV32 FreeRTOS 移植](https://github.com/stnolting/neorv32-freertos)
- [nand2mario Tang Nano 20K SDRAM 控制器](https://github.com/nand2mario/sdram-tang-nano-20k)
- [JP 的 Tang Nano 20K 教程](https://www.jpfau.org/blog/tang20k-neorv32/)
