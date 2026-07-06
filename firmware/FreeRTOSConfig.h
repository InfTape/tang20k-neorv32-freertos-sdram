#ifndef TANG_NANO_20K_FREERTOS_CONFIG_H
#define TANG_NANO_20K_FREERTOS_CONFIG_H

/*
 * Reuse the upstream NEORV32 FreeRTOS demo configuration, but match the
 * Tang Nano 20K rPLL system clock.
 */
#include "../third_party/neorv32-freertos/demo/FreeRTOSConfig.h"

#undef configCPU_CLOCK_HZ
#define configCPU_CLOCK_HZ (54000000)

#undef configTOTAL_HEAP_SIZE
/*
 * heap_4 stores this arena in .bss. The stage-3 linker places .bss in the
 * second SDRAM MiB, so a useful RTOS heap no longer consumes scarce DMEM.
 */
#define configTOTAL_HEAP_SIZE ((size_t)(256 * 1024))

#endif
