/*
 * Tang Nano 20K FreeRTOS platform entry.
 *
 * Derived from the MIT-licensed NEORV32 FreeRTOS demo main.c. Keeping the
 * board setup and RTOS hooks local lets applications change independently of
 * the upstream demonstration project.
 */

#include <stdint.h>
#include <FreeRTOS.h>
#include <task.h>
#include <neorv32.h>

#define BOOT_UART_BAUD           19200U
#define PLATFORM_UART_BAUD       115200U
#define WDT_TIMEOUT_SECONDS      15U
#define WDT_CLOCK_DIVIDER        4096U
#define WDT_TIMEOUT_TICKS \
    ((configCPU_CLOCK_HZ / WDT_CLOCK_DIVIDER) * WDT_TIMEOUT_SECONDS)

extern void application_start(void);
extern void freertos_risc_v_trap_handler(void);

static void platform_setup(void);
static void platform_report_hardware(void);
static int watchdog_available;
static volatile int watchdog_feed_enabled;

int main(void) {
    platform_setup();
    neorv32_uart0_printf(
        "\n<<< NEORV32 running FreeRTOS %s >>>\n\n",
        tskKERNEL_VERSION_NUMBER
    );

    application_start();
    neorv32_uart0_puts("FreeRTOS_FAULT: application_start returned\n");
    return -1;
}

static void platform_setup(void) {
    neorv32_cpu_csr_write(
        CSR_MTVEC,
        (uint32_t)&freertos_risc_v_trap_handler
    );

    neorv32_gpio_port_set(0);
    /*
     * Boot ROM and Stage1 stay at the conservative recovery rate. Give the
     * host an unambiguous marker, drain the FIFO, then use a faster runtime
     * console for images and application data.
     */
    neorv32_uart0_setup(BOOT_UART_BAUD, 0);
    neorv32_uart0_printf("[UART] SWITCH %u\n", PLATFORM_UART_BAUD);
    while (neorv32_uart0_tx_busy()) {
    }
    neorv32_aux_delay_ms(configCPU_CLOCK_HZ, 250);
    neorv32_uart0_setup(PLATFORM_UART_BAUD, 0);
    platform_report_hardware();

    if (!neorv32_clint_available()) {
        neorv32_uart0_puts("FreeRTOS_FAULT: CLINT unavailable\n");
    }
    if (!neorv32_gptmr_available()) {
        neorv32_uart0_puts("WARNING: GPTMR unavailable\n");
    }
    if ((uint32_t)NEORV32_SYSINFO->CLK != (uint32_t)configCPU_CLOCK_HZ) {
        neorv32_uart0_printf(
            "FreeRTOS_FAULT: clock mismatch, config=%u hardware=%u\n",
            (uint32_t)configCPU_CLOCK_HZ,
            (uint32_t)NEORV32_SYSINFO->CLK
        );
    }

    watchdog_available = neorv32_wdt_available();
    watchdog_feed_enabled = watchdog_available;
    if (watchdog_available) {
        int reset_cause = neorv32_wdt_get_cause();
        neorv32_uart0_printf(
            "[WDT] available, previous reset cause=%u, timeout=%u s\n",
            (uint32_t)reset_cause,
            (uint32_t)WDT_TIMEOUT_SECONDS
        );
        neorv32_wdt_setup(WDT_TIMEOUT_TICKS, 0);
        neorv32_wdt_feed(WDT_PASSWORD);
    } else {
        neorv32_uart0_puts("[WDT] unavailable\n");
    }

    if (neorv32_gptmr_available()) {
        neorv32_gptmr_setup(CLK_PRSC_64);
        neorv32_gptmr_configure(
            0,
            0,
            (configCPU_CLOCK_HZ / 64U) * 4U,
            1
        );
        neorv32_cpu_csr_set(CSR_MIE, 1U << GPTMR_FIRQ_ENABLE);
        neorv32_gptmr_enable_single(0);
    }
}

static void platform_report_hardware(void) {
    if (NEORV32_SYSINFO->SOC & (1U << SYSINFO_SOC_ICACHE)) {
        uint32_t cache = NEORV32_SYSINFO->CACHE;
        uint32_t block_size =
            1U << ((cache >> SYSINFO_CACHE_BLOCK_SIZE_0) & 0x0FU);
        uint32_t block_count =
            1U << ((cache >> SYSINFO_CACHE_I_NUM_BLOCKS_0) & 0x0FU);
        neorv32_uart0_printf(
            "[ICACHE] %u blocks x %u bytes enabled\n",
            block_count,
            block_size
        );
    } else {
        neorv32_uart0_puts("FreeRTOS_FAULT: I-cache unavailable\n");
    }
}

void freertos_risc_v_application_interrupt_handler(void) {
    uint32_t mcause = neorv32_cpu_csr_read(CSR_MCAUSE);

    if (mcause == GPTMR_TRAP_CODE) {
        neorv32_gptmr_irq_ack(neorv32_gptmr_irq_get());
        neorv32_uart0_puts("GPTMR IRQ Tick\n");
    } else {
        neorv32_uart0_printf(
            "\n<NEORV32-IRQ> Unexpected IRQ cause=0x%x </NEORV32-IRQ>\n",
            mcause
        );
    }
}

void freertos_risc_v_application_exception_handler(void) {
    neorv32_uart0_printf(
        "\n<NEORV32-EXC> mcause=0x%x mepc=0x%x mtval=0x%x </NEORV32-EXC>\n",
        neorv32_cpu_csr_read(CSR_MCAUSE),
        neorv32_cpu_csr_read(CSR_MEPC),
        neorv32_cpu_csr_read(CSR_MTVAL)
    );
}

void vToggleLED(void) {
    neorv32_gpio_pin_toggle(0);
}

void vSendString(const char *text) {
    neorv32_uart0_puts(text);
}

void vAssertCalled(void) {
    taskDISABLE_INTERRUPTS();
    neorv32_gpio_port_set(0);
    neorv32_uart0_puts(
        "FreeRTOS_FAULT: assertion failed; watchdog will reset the system\n"
    );
    for (;;) {
        neorv32_gpio_pin_toggle(0);
        neorv32_aux_delay_ms(configCPU_CLOCK_HZ, 250);
    }
}

void vApplicationMallocFailedHook(void) {
    taskDISABLE_INTERRUPTS();
    neorv32_uart0_puts(
        "FreeRTOS_FAULT: malloc failed; watchdog will reset the system\n"
    );
    for (;;) {
    }
}

void vApplicationIdleHook(void) {
    neorv32_cpu_sleep();
}

void vApplicationStackOverflowHook(TaskHandle_t task, char *task_name) {
    (void)task;
    taskDISABLE_INTERRUPTS();
    neorv32_uart0_printf(
        "FreeRTOS_FAULT: stack overflow in %s; watchdog will reset the system\n",
        (task_name != NULL) ? task_name : "<unknown>"
    );
    for (;;) {
    }
}

void vApplicationTickHook(void) {
    if (watchdog_feed_enabled) {
        neorv32_wdt_feed(WDT_PASSWORD);
    }
}

void platform_watchdog_stop_feeding(void) {
    watchdog_feed_enabled = 0;
}
