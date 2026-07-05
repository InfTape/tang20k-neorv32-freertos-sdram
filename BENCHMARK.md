# Pi benchmark

Tang Nano 20K 上的实测配置：

- NEORV32 硬件 RV32IMC，54 MHz
- 固件按 `rv32imc_zicsr_zifencei` 编译
- FreeRTOS V11.1.0+
- xPack GCC 14.2.0，`-Os`
- 32 位定点 Leibniz 算法
- 1,000,000 次迭代
- 测试期间保持 FreeRTOS Tick 和 GPTMR 中断开启
- 程序代码、数据和任务栈均位于无缓存 SDRAM

第三阶段持久冷启动后的 54 MHz 实板结果：

```text
[PI] Integer Leibniz benchmark: 1000000 iterations
[PI] result: 3.141589
[PI] cycles: 90488607
[PI] cycles/iteration: 90
[PI] time: 1675 ms
[PI] throughput: 597000 iterations/s
```

根据周期数精确换算，耗时为 1.6757 秒，吞吐率约为 596,760 次迭代/秒，
平均每次迭代 90.49 个周期。反汇编确认循环使用硬件 `divu`，没有链接软件
整数除法辅助函数。此前代码在片上 IMEM 时的结果是 60,079,010 周期和
1.1126 秒；第三阶段从无缓存 SDRAM 取指，因此慢约 50.6%。后续加入 I-cache
可以显著降低这部分取指开销。

同为 54 MHz 时，RV32I 软件除法版本需要 357,785,398 周期和 6.6257 秒；
启用 M 扩展后加速约 5.96 倍。最初的 27 MHz RV32I 版本需要 13.2766 秒，
因此时钟与 M 扩展合计带来约 11.93 倍加速。

启用 C 扩展并移除软件除法辅助代码后，固件 text 段曾从 15,748 字节降至
11,320 字节，减少约 28.1%。当前加入 SDRAM 自检和执行位置检查后的 text
段为 12,076 字节。

该结果包含 RTOS Tick 和测试期间 GPTMR 中断处理的开销，因此代表 FreeRTOS
任务中的端到端表现，而不是关闭中断后的裸机峰值。

Leibniz 算法收敛较慢，本测试用于衡量整数除法和循环性能，不用于生成大量
高精度圆周率位数。
