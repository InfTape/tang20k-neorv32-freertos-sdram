#include "FreeRTOS.h"
#include "task.h"
#include "queue.h"
#include <neorv32.h>

#define QUEUE_RECEIVE_TASK_PRIORITY (tskIDLE_PRIORITY + 2)
#define QUEUE_SEND_TASK_PRIORITY    (tskIDLE_PRIORITY + 1)
#define PI_TASK_PRIORITY            (tskIDLE_PRIORITY + 3)
#define QUEUE_SEND_PERIOD           pdMS_TO_TICKS(5000)
#define QUEUE_LENGTH                1
#define PI_ITERATIONS                1000000UL
#define PI_SCALE                     100000000UL
#define SDRAM_EXEC_BASE_ADDRESS      0x90000000UL
#define SDRAM_END_ADDRESS            0x90800000UL
#define SDRAM_TEST_BASE_ADDRESS      0x90200000UL
#define SDRAM_BASE_ADDRESS           SDRAM_TEST_BASE_ADDRESS
#define SDRAM_SIZE_BYTES             (6UL * 1024UL * 1024UL)
#define SDRAM_WORD_COUNT             (SDRAM_SIZE_BYTES / sizeof(uint32_t))

static QueueHandle_t queue;
static volatile uint32_t pi_result_sink;

static void verify_sdram_execution(void) {
    uint32_t pc;
    uint32_t sp;

    __asm__ volatile ("auipc %0, 0" : "=r" (pc));
    __asm__ volatile ("mv %0, sp" : "=r" (sp));

    neorv32_uart_printf(
        NEORV32_UART0,
        "\n[EXEC] PC=0x%x SP=0x%x (SDRAM)\n",
        pc,
        sp
    );
    configASSERT(pc >= SDRAM_EXEC_BASE_ADDRESS);
    configASSERT(pc < SDRAM_END_ADDRESS);
    configASSERT(sp >= SDRAM_EXEC_BASE_ADDRESS);
    configASSERT(sp <= SDRAM_END_ADDRESS);
}

static uint32_t sdram_pattern(uint32_t index) {
    return 0xA5A55A5AU ^ index ^ (index << 16);
}

static void sdram_test(void) {
    volatile uint32_t * const words =
        (volatile uint32_t *)SDRAM_BASE_ADDRESS;
    volatile uint8_t * const bytes =
        (volatile uint8_t *)SDRAM_BASE_ADDRESS;
    uint32_t start_cycles;
    uint32_t elapsed_cycles;
    uint32_t elapsed_ms;
    uint32_t errors = 0;

    neorv32_uart_printf(
        NEORV32_UART0,
        "\n[SDRAM] Testing %u bytes at 0x%x...\n",
        (uint32_t)SDRAM_SIZE_BYTES,
        (uint32_t)SDRAM_BASE_ADDRESS
    );

    /* Verify XBUS byte-enable handling before the full 32-bit memory test. */
    words[0] = 0U;
    bytes[0] = 0x12U;
    bytes[1] = 0x34U;
    bytes[2] = 0x56U;
    bytes[3] = 0x78U;
    __asm__ volatile ("fence" ::: "memory");
    if (words[0] != 0x78563412U) {
        neorv32_uart_printf(
            NEORV32_UART0,
            "[SDRAM] byte-mask mismatch: 0x%x\n",
            words[0]
        );
        errors++;
    }

    start_cycles = neorv32_cpu_csr_read(CSR_CYCLE);
    for (uint32_t i = 0; i < SDRAM_WORD_COUNT; i++) {
        words[i] = sdram_pattern(i);
    }
    __asm__ volatile ("fence" ::: "memory");

    for (uint32_t i = 0; i < SDRAM_WORD_COUNT; i++) {
        uint32_t expected = sdram_pattern(i);
        uint32_t actual = words[i];
        if (actual != expected) {
            if (errors < 8U) {
                neorv32_uart_printf(
                    NEORV32_UART0,
                    "[SDRAM] mismatch @ 0x%x: got 0x%x, expected 0x%x\n",
                    (uint32_t)&words[i],
                    actual,
                    expected
                );
            }
            errors++;
        }
    }
    elapsed_cycles =
        neorv32_cpu_csr_read(CSR_CYCLE) - start_cycles;
    elapsed_ms = elapsed_cycles / (configCPU_CLOCK_HZ / 1000U);

    if (errors == 0U) {
        uint32_t kib_per_second =
            ((SDRAM_SIZE_BYTES / 1024U) * 2U * 1000U) / elapsed_ms;
        neorv32_uart_printf(
            NEORV32_UART0,
            "[SDRAM] PASS: %u bytes, %u ms, %u KiB/s aggregate\n",
            (uint32_t)SDRAM_SIZE_BYTES,
            elapsed_ms,
            kib_per_second
        );
    } else {
        neorv32_uart_printf(
            NEORV32_UART0,
            "[SDRAM] FAIL: %u mismatches\n",
            errors
        );
    }

    configASSERT(errors == 0U);
}

static void print_fraction_6(uint32_t fraction) {
    uint32_t divisor = 100000U;

    while (divisor != 0U) {
        neorv32_uart_putc(
            NEORV32_UART0,
            (char)('0' + ((fraction / divisor) % 10U))
        );
        divisor /= 10U;
    }
}

static void queue_send_task(void *parameters) {
    TickType_t next_wake_time = xTaskGetTickCount();
    const unsigned long value = 100UL;

    (void)parameters;

    for (;;) {
        vTaskDelayUntil(&next_wake_time, QUEUE_SEND_PERIOD);
        configASSERT(xQueueSend(queue, &value, 0) == pdPASS);
    }
}

static void queue_receive_task(void *parameters) {
    unsigned long value;
    extern void vToggleLED(void);

    (void)parameters;

    for (;;) {
        configASSERT(xQueueReceive(queue, &value, portMAX_DELAY) == pdPASS);
        if (value == 100UL) {
            vToggleLED();
        }
    }
}

static void pi_benchmark_task(void *parameters) {
    uint32_t sum = 0;
    uint32_t start_cycles;
    uint32_t elapsed_cycles;

    (void)parameters;

    neorv32_uart_printf(
        NEORV32_UART0,
        "\n[PI] Integer Leibniz benchmark: %u iterations\n",
        (uint32_t)PI_ITERATIONS
    );

    start_cycles = neorv32_cpu_csr_read(CSR_CYCLE);
    for (uint32_t i = 0; i < PI_ITERATIONS; i++) {
        uint32_t term = PI_SCALE / ((2U * i) + 1U);
        if ((i & 1U) == 0U) {
            sum += term;
        } else {
            sum -= term;
        }
    }
    pi_result_sink = sum * 4U;
    elapsed_cycles = neorv32_cpu_csr_read(CSR_CYCLE) - start_cycles;

    uint32_t whole = pi_result_sink / PI_SCALE;
    uint32_t fraction = (pi_result_sink % PI_SCALE) / 100U;
    uint32_t elapsed_ms = elapsed_cycles / (configCPU_CLOCK_HZ / 1000U);
    uint32_t iterations_per_second =
        (PI_ITERATIONS / elapsed_ms) * 1000U;

    neorv32_uart_printf(NEORV32_UART0, "[PI] result: %u.", whole);
    print_fraction_6(fraction);
    neorv32_uart_putc(NEORV32_UART0, '\n');
    neorv32_uart_printf(NEORV32_UART0, "[PI] cycles: %u\n", elapsed_cycles);
    neorv32_uart_printf(
        NEORV32_UART0,
        "[PI] cycles/iteration: %u\n",
        elapsed_cycles / PI_ITERATIONS
    );
    neorv32_uart_printf(NEORV32_UART0, "[PI] time: %u ms\n", elapsed_ms);
    neorv32_uart_printf(
        NEORV32_UART0,
        "[PI] throughput: %u iterations/s\n\n",
        iterations_per_second
    );

    vTaskDelete(NULL);
}

void blinky(void) {
    sdram_test();
    verify_sdram_execution();

    queue = xQueueCreate(QUEUE_LENGTH, sizeof(unsigned long));
    configASSERT(queue != NULL);

    configASSERT(
        xTaskCreate(
            queue_receive_task,
            "Rx",
            configMINIMAL_STACK_SIZE,
            NULL,
            QUEUE_RECEIVE_TASK_PRIORITY,
            NULL
        ) == pdPASS
    );
    configASSERT(
        xTaskCreate(
            queue_send_task,
            "Tx",
            configMINIMAL_STACK_SIZE,
            NULL,
            QUEUE_SEND_TASK_PRIORITY,
            NULL
        ) == pdPASS
    );
    configASSERT(
        xTaskCreate(
            pi_benchmark_task,
            "Pi",
            configMINIMAL_STACK_SIZE,
            NULL,
            PI_TASK_PRIORITY,
            NULL
        ) == pdPASS
    );

    vTaskStartScheduler();
    configASSERT(0);
}
