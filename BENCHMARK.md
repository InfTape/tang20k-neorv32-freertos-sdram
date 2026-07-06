# Pi benchmark

Tang Nano 20K 实测配置：

- NEORV32 RV32IMC，54 MHz
- 256 B I-cache（4 × 64 B）
- M 扩展快速乘法映射到 2 个 FPGA DSP
- FreeRTOS V11.1.0+，xPack GCC 14.2.0，`-Os`
- 程序代码、数据和任务栈均位于 SDRAM
- 32 位定点 Leibniz 算法，1,000,000 次迭代
- 测试期间保持 FreeRTOS Tick、GPTMR 和 WDT 开启

2026-07-05 持久冷启动后的结果：

```text
[PI] Integer Leibniz benchmark: 1000000 iterations
[PI] result: 3.141589
[PI] cycles: 60327010
[PI] cycles/iteration: 60
[PI] time: 1117 ms
[PI] throughput: 895000 iterations/s

[MUL] 500000 multiplies: 5526871 cycles, 11 cycles/multiply
```

π 循环使用硬件 `divu`，没有链接软件整数除法辅助函数。结果包含 RTOS Tick、
GPTMR 中断和 cache miss，因此代表 FreeRTOS 任务中的端到端性能，而不是关闭
中断后的裸机峰值。`MUL` 数字还包含循环、load/store 和取指开销；乘法器自身的
硬件延迟为 1 周期。

## 历史对比

| 配置 | 周期 | 时间 | 吞吐率 |
| --- | ---: | ---: | ---: |
| 27 MHz RV32I，软件除法 | — | 13.2766 s | 约 75k iter/s |
| 54 MHz RV32I，软件除法 | 357,785,398 | 6.6257 s | 约 151k iter/s |
| 54 MHz RV32IMC，片上 IMEM | 60,079,010 | 1.1126 s | 约 899k iter/s |
| 54 MHz RV32IMC，无缓存 SDRAM | 90,488,607 | 1.6757 s | 约 597k iter/s |
| 54 MHz RV32IMC，SDRAM + I-cache | 60,327,010 | 1.1172 s | 约 895k iter/s |

I-cache 将 SDRAM 执行版本加速约 1.50 倍，并把它恢复到与片上 IMEM 相差不到
0.5% 的水平。M 扩展的硬件除法相对 54 MHz 软件除法版本约快 5.93 倍；相对最初
的 27 MHz RV32I 版本，时钟和 M 扩展合计约快 11.88 倍。

Leibniz 算法收敛较慢，本测试用于衡量整数除法、取指和 RTOS 运行开销，不用于
生成大量高精度圆周率位数。
