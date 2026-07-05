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
#define configTOTAL_HEAP_SIZE ((size_t)(5120))

#endif
