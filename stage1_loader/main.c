#include <neorv32.h>
#include <stdint.h>

#define UART_BAUD                 19200U
#define FLASH_STAGE2_ADDRESS      0x00410000UL
#define FLASH_PAGE_SIZE           256U
#define FLASH_READ_COMMAND        0x03U
#define FLASH_PAGE_PROGRAM        0x02U
#define FLASH_READ_STATUS         0x05U
#define FLASH_WRITE_ENABLE        0x06U
#define FLASH_SECTOR_ERASE        0xD8U
#define FLASH_WAKE_COMMAND        0xABU
#define FLASH_STATUS_BUSY         0x01U
#define FLASH_STATUS_WEL          0x02U
#define IMAGE_SIGNATURE           0x214F454EUL
#define SDRAM_EXEC_ADDRESS        0x90000000UL
#define SDRAM_EXEC_MAX_BYTES      (1UL * 1024UL * 1024UL)

typedef struct {
    uint32_t signature;
    uint32_t base_address;
    uint32_t size;
    uint32_t checksum;
} image_header_t;

#ifdef EMBED_STAGE2
extern const uint8_t _binary_stage2_payload_bin_start[];
extern const uint8_t _binary_stage2_payload_bin_end[];
#endif

static void halt_with_error(const char *message) {
    neorv32_uart0_printf("[STAGE1] ERROR: %s\n", message);
    for (;;) {
        __asm__ volatile ("wfi");
    }
}

static void flash_command(uint8_t command) {
    neorv32_spi_cs_en(0);
    (void)neorv32_spi_transfer(command);
    neorv32_spi_cs_dis();
    while (neorv32_spi_busy()) {
    }
}

static void flash_send_address(uint32_t address) {
    (void)neorv32_spi_transfer((uint8_t)(address >> 16));
    (void)neorv32_spi_transfer((uint8_t)(address >> 8));
    (void)neorv32_spi_transfer((uint8_t)address);
}

#ifdef EMBED_STAGE2
static uint8_t flash_read_status(void) {
    uint8_t status;

    neorv32_spi_cs_en(0);
    (void)neorv32_spi_transfer(FLASH_READ_STATUS);
    status = neorv32_spi_transfer(0U);
    neorv32_spi_cs_dis();
    while (neorv32_spi_busy()) {
    }
    return status;
}

static void flash_wait_ready(void) {
    while ((flash_read_status() & FLASH_STATUS_BUSY) != 0U) {
    }
}

static void flash_write_enable(void) {
    flash_command(FLASH_WRITE_ENABLE);
    if ((flash_read_status() & FLASH_STATUS_WEL) == 0U) {
        halt_with_error("flash write-enable failed");
    }
}
#endif

static void flash_read_begin(uint32_t address) {
    neorv32_spi_cs_en(0);
    (void)neorv32_spi_transfer(FLASH_READ_COMMAND);
    flash_send_address(address);
}

static uint32_t flash_read_word(void) {
    uint32_t word = 0;

    word |= (uint32_t)neorv32_spi_transfer(0U);
    word |= (uint32_t)neorv32_spi_transfer(0U) << 8;
    word |= (uint32_t)neorv32_spi_transfer(0U) << 16;
    word |= (uint32_t)neorv32_spi_transfer(0U) << 24;
    return word;
}

static void flash_read_end(void) {
    neorv32_spi_cs_dis();
    while (neorv32_spi_busy()) {
    }
}

static uint32_t flash_read_word_at(uint32_t address) {
    uint32_t word;

    flash_read_begin(address);
    word = flash_read_word();
    flash_read_end();
    return word;
}

#ifdef EMBED_STAGE2
static void install_embedded_stage2(void) {
    const uint8_t *source = _binary_stage2_payload_bin_start;
    uint32_t size =
        (uint32_t)(_binary_stage2_payload_bin_end -
                   _binary_stage2_payload_bin_start);
    uint32_t offset = 0;

    neorv32_uart0_printf(
        "[STAGE1] Installing %u-byte stage-2 at flash 0x%x...\n",
        size,
        (uint32_t)FLASH_STAGE2_ADDRESS
    );

    flash_write_enable();
    neorv32_spi_cs_en(0);
    (void)neorv32_spi_transfer(FLASH_SECTOR_ERASE);
    flash_send_address(FLASH_STAGE2_ADDRESS);
    neorv32_spi_cs_dis();
    flash_wait_ready();

    while (offset < size) {
        uint32_t page_bytes = size - offset;
        if (page_bytes > FLASH_PAGE_SIZE) {
            page_bytes = FLASH_PAGE_SIZE;
        }

        flash_write_enable();
        neorv32_spi_cs_en(0);
        (void)neorv32_spi_transfer(FLASH_PAGE_PROGRAM);
        flash_send_address(FLASH_STAGE2_ADDRESS + offset);
        for (uint32_t i = 0; i < page_bytes; i++) {
            (void)neorv32_spi_transfer(source[offset + i]);
        }
        neorv32_spi_cs_dis();
        flash_wait_ready();
        offset += page_bytes;
    }

    neorv32_uart0_puts("[STAGE1] Stage-2 flash installation complete\n");
}
#endif

static void jump_to_sdram(uint32_t address) {
    __asm__ volatile (
        "csrci mstatus, 8\n"
        "csrw mie, zero\n"
        "fence\n"
        "fence.i\n"
        "jr %[entry]\n"
        :
        : [entry] "r" (address)
        : "memory"
    );
    __builtin_unreachable();
}

int main(void) {
    volatile uint32_t *destination;
    image_header_t header;
    uint32_t checksum;
    uint32_t verify_checksum;

    neorv32_uart0_setup(UART_BAUD, 0);
    neorv32_uart0_puts("\n[STAGE1] Loading FreeRTOS from flash to SDRAM...\n");

    if (!neorv32_spi_available()) {
        halt_with_error("SPI controller unavailable");
    }

    neorv32_spi_setup(CLK_PRSC_64, 0, 0, 0);
    flash_command(FLASH_WAKE_COMMAND);
    neorv32_aux_delay_ms(neorv32_sysinfo_get_clk(), 1);
#ifdef EMBED_STAGE2
    // The installer is a one-shot UART utility. Always refresh stage 2 so the
    // flash payload exactly matches the current build.
    install_embedded_stage2();
#endif
    flash_read_begin(FLASH_STAGE2_ADDRESS);

    header.signature = flash_read_word();
    header.base_address = flash_read_word();
    header.size = flash_read_word();
    header.checksum = flash_read_word();
    flash_read_end();

    if (header.signature != IMAGE_SIGNATURE) {
        neorv32_uart0_printf(
            "[STAGE1] Flash signature at 0x%x is 0x%x\n",
            (uint32_t)FLASH_STAGE2_ADDRESS,
            header.signature
        );
        halt_with_error("invalid stage-2 signature");
    }
    if (header.base_address != SDRAM_EXEC_ADDRESS) {
        halt_with_error("invalid stage-2 load address");
    }
    if ((header.size == 0U) ||
        (header.size > SDRAM_EXEC_MAX_BYTES) ||
        ((header.size & 3U) != 0U)) {
        halt_with_error("invalid stage-2 size");
    }

    neorv32_uart0_printf(
        "[STAGE1] Copying %u bytes to 0x%x\n",
        header.size,
        header.base_address
    );

    destination = (volatile uint32_t *)header.base_address;
    destination[0] = 0x13579BDFUL;
    __asm__ volatile ("fence" ::: "memory");
    if (destination[0] != 0x13579BDFUL) {
        halt_with_error("SDRAM write probe failed");
    }
    neorv32_uart0_puts("[STAGE1] SDRAM write probe passed\n");

    checksum = header.checksum;
    for (uint32_t i = 0; i < (header.size / 4U); i++) {
        uint32_t word = flash_read_word_at(
            FLASH_STAGE2_ADDRESS + sizeof(image_header_t) + (i * 4U)
        );
        destination[i] = word;
        checksum += word;
        if ((i & 0xFFU) == 0xFFU) {
            neorv32_uart0_putc('.');
        }
    }
    neorv32_uart0_putc('\n');

    if (checksum != 0xFFFFFFFFUL) {
        halt_with_error("flash image checksum mismatch");
    }

    __asm__ volatile ("fence" ::: "memory");
    verify_checksum = header.checksum;
    for (uint32_t i = 0; i < (header.size / 4U); i++) {
        verify_checksum += destination[i];
    }
    if (verify_checksum != 0xFFFFFFFFUL) {
        halt_with_error("SDRAM read-back checksum mismatch");
    }

    neorv32_uart0_puts("[STAGE1] SDRAM image verified; jumping to 0x90000000\n");
    while (neorv32_uart0_tx_busy()) {
    }
    jump_to_sdram(header.base_address);
}
