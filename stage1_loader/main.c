#include <neorv32.h>
#include <stdint.h>

#define UART_BAUD                   19200U
#define INSTALL_UART_BAUD           115200U

#define FLASH_SLOT_A_ADDRESS        0x00410000UL
#define FLASH_SLOT_B_ADDRESS        0x00510000UL
#define FLASH_STAGE2_SLOT_BYTES     (1UL * 1024UL * 1024UL)
#define FLASH_PAGE_SIZE             256U
#define FLASH_SECTOR_SIZE           (64UL * 1024UL)
#define FLASH_READ_COMMAND          0x03U
#define FLASH_PAGE_PROGRAM          0x02U
#define FLASH_READ_STATUS           0x05U
#define FLASH_WRITE_ENABLE          0x06U
#define FLASH_SECTOR_ERASE          0xD8U
#define FLASH_WAKE_COMMAND          0xABU
#define FLASH_STATUS_BUSY           0x01U
#define FLASH_STATUS_WEL            0x02U

#define STAGE2_MAGIC                0x32474D49UL
#define STAGE2_FORMAT_VERSION       1UL
#define STAGE2_HEADER_BYTES         36UL
#define STAGE2_HEADER_CRC_BYTES     32UL
#define SDRAM_EXEC_ADDRESS          0x90000000UL
#define SDRAM_EXEC_MAX_BYTES \
    (FLASH_STAGE2_SLOT_BYTES - STAGE2_HEADER_BYTES)

typedef struct {
    uint32_t magic;
    uint32_t format_version;
    uint32_t header_size;
    uint32_t image_version;
    uint32_t load_address;
    uint32_t payload_size;
    uint32_t payload_crc32;
    uint32_t flags;
    uint32_t header_crc32;
} stage2_header_t;

static void halt_with_error(const char *message) {
    neorv32_uart0_printf("[STAGE1] ERROR: %s\n", message);
    for (;;) {
        __asm__ volatile ("wfi");
    }
}

static uint32_t crc32_update(
    uint32_t crc,
    const uint8_t *data,
    uint32_t size
) {
    for (uint32_t i = 0; i < size; i++) {
        crc ^= data[i];
        for (uint32_t bit = 0; bit < 8U; bit++) {
            crc = (crc & 1U)
                ? ((crc >> 1) ^ 0xEDB88320UL)
                : (crc >> 1);
        }
    }
    return crc;
}

static uint32_t crc32_update_word(uint32_t crc, uint32_t word) {
    uint8_t bytes[4];

    bytes[0] = (uint8_t)word;
    bytes[1] = (uint8_t)(word >> 8);
    bytes[2] = (uint8_t)(word >> 16);
    bytes[3] = (uint8_t)(word >> 24);
    return crc32_update(crc, bytes, sizeof(bytes));
}

static uint32_t stage2_header_crc(const stage2_header_t *header) {
    return crc32_update(
        0xFFFFFFFFUL,
        (const uint8_t *)header,
        STAGE2_HEADER_CRC_BYTES
    ) ^ 0xFFFFFFFFUL;
}

static int stage2_header_valid(
    const stage2_header_t *header,
    int allow_auto_version
) {
    if ((header->magic != STAGE2_MAGIC) ||
        (header->format_version != STAGE2_FORMAT_VERSION) ||
        (header->header_size != STAGE2_HEADER_BYTES) ||
        (header->load_address != SDRAM_EXEC_ADDRESS) ||
        (header->payload_size == 0U) ||
        (header->payload_size > SDRAM_EXEC_MAX_BYTES) ||
        ((header->payload_size & 3U) != 0U) ||
        (header->flags != 0U) ||
        (header->header_crc32 != stage2_header_crc(header))) {
        return 0;
    }
    if ((!allow_auto_version) && (header->image_version == 0U)) {
        return 0;
    }
    return 1;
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

static void flash_read_payload(
    volatile uint32_t *destination,
    uint32_t word_count
) {
    uint8_t bytes[8];
    uint32_t word_index = 0;

    while (word_index < word_count) {
        uint32_t chunk_words =
            ((word_count - word_index) >= 2U) ? 2U : 1U;
        uint32_t chunk_bytes = chunk_words * 4U;

        // Queue two complete words so the 8-entry SPI FIFO keeps SCK running
        // while the CPU drains the corresponding receive bytes.
        for (uint32_t i = 0; i < chunk_bytes; i++) {
            while (neorv32_spi_tx_full()) {
            }
            neorv32_spi_put_nonblocking(0U);
        }
        for (uint32_t i = 0; i < chunk_bytes; i++) {
            while (!neorv32_spi_rx_avail()) {
            }
            bytes[i] = neorv32_spi_get_nonblocking();
        }

        for (uint32_t i = 0; i < chunk_words; i++) {
            uint32_t base = i * 4U;
            uint32_t word =
                ((uint32_t)bytes[base]) |
                ((uint32_t)bytes[base + 1U] << 8) |
                ((uint32_t)bytes[base + 2U] << 16) |
                ((uint32_t)bytes[base + 3U] << 24);
            destination[word_index] = word;
            word_index++;
            if ((word_index & 0xFFFU) == 0U) {
                neorv32_uart0_putc('.');
            }
        }
    }
}

static void flash_read_end(void) {
    neorv32_spi_cs_dis();
    while (neorv32_spi_busy()) {
    }
}

static void flash_read_header(
    uint32_t slot_address,
    stage2_header_t *header
) {
    uint32_t *words = (uint32_t *)header;

    flash_read_begin(slot_address);
    for (uint32_t i = 0; i < (sizeof(*header) / 4U); i++) {
        words[i] = flash_read_word();
    }
    flash_read_end();
}

#ifdef UART_INSTALLER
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
    uint32_t start = neorv32_cpu_csr_read(CSR_CYCLE);
    uint32_t timeout = neorv32_sysinfo_get_clk() * 5U;

    while ((flash_read_status() & FLASH_STATUS_BUSY) != 0U) {
        if ((neorv32_cpu_csr_read(CSR_CYCLE) - start) > timeout) {
            halt_with_error("flash operation timed out");
        }
    }
}

static void flash_write_enable(void) {
    flash_command(FLASH_WRITE_ENABLE);
    if ((flash_read_status() & FLASH_STATUS_WEL) == 0U) {
        halt_with_error("flash write-enable failed");
    }
}

static void uart_read_exact(uint8_t *destination, uint32_t size) {
    for (uint32_t i = 0; i < size; i++) {
        destination[i] = (uint8_t)neorv32_uart0_getc();
    }
}

static void flash_erase_sector(uint32_t address) {
    flash_write_enable();
    neorv32_spi_cs_en(0);
    (void)neorv32_spi_transfer(FLASH_SECTOR_ERASE);
    flash_send_address(address);
    neorv32_spi_cs_dis();
    flash_wait_ready();
}

static void flash_program_page(
    uint32_t address,
    const uint8_t *source,
    uint32_t size
) {
    if ((size == 0U) ||
        (size > FLASH_PAGE_SIZE) ||
        (((address & (FLASH_PAGE_SIZE - 1U)) + size) > FLASH_PAGE_SIZE)) {
        halt_with_error("invalid flash page write");
    }

    flash_write_enable();
    neorv32_spi_cs_en(0);
    (void)neorv32_spi_transfer(FLASH_PAGE_PROGRAM);
    flash_send_address(address);
    for (uint32_t i = 0; i < size; i++) {
        (void)neorv32_spi_transfer(source[i]);
    }
    neorv32_spi_cs_dis();
    flash_wait_ready();
}

static uint32_t next_image_version(
    const stage2_header_t *slot_a,
    int slot_a_valid,
    const stage2_header_t *slot_b,
    int slot_b_valid
) {
    uint32_t highest = 0;

    if (slot_a_valid && (slot_a->image_version > highest)) {
        highest = slot_a->image_version;
    }
    if (slot_b_valid && (slot_b->image_version > highest)) {
        highest = slot_b->image_version;
    }
    if (highest == 0xFFFFFFFFUL) {
        halt_with_error("stage-2 version counter exhausted");
    }
    return highest + 1U;
}

static uint32_t select_install_slot(
    const stage2_header_t *slot_a,
    int slot_a_valid,
    const stage2_header_t *slot_b,
    int slot_b_valid
) {
    if (!slot_a_valid) {
        return FLASH_SLOT_A_ADDRESS;
    }
    if (!slot_b_valid) {
        return FLASH_SLOT_B_ADDRESS;
    }
    return (slot_a->image_version <= slot_b->image_version)
        ? FLASH_SLOT_A_ADDRESS
        : FLASH_SLOT_B_ADDRESS;
}

static void install_stage2_from_uart(void) {
    uint8_t page[FLASH_PAGE_SIZE];
    stage2_header_t request;
    stage2_header_t slot_a;
    stage2_header_t slot_b;
    int slot_a_valid;
    int slot_b_valid;
    uint32_t target_slot;
    uint32_t crc;
    uint32_t flash_address;
    uint32_t offset;
    uint32_t remaining;
    uint32_t total_size;
    uint32_t sector_count;

    neorv32_uart0_printf("[INSTALL] SWITCH %u\n", INSTALL_UART_BAUD);
    while (neorv32_uart0_tx_busy()) {
    }
    neorv32_uart0_setup(INSTALL_UART_BAUD, 0);
    if (neorv32_uart0_getc() != 'U') {
        halt_with_error("installer baud handshake failed");
    }

    neorv32_uart0_puts("[INSTALL] READY HEADER\n");
    uart_read_exact((uint8_t *)&request, sizeof(request));
    if ((!stage2_header_valid(&request, 1)) ||
        (request.image_version != 0U)) {
        halt_with_error("installer received invalid IMG2 header");
    }

    flash_read_header(FLASH_SLOT_A_ADDRESS, &slot_a);
    flash_read_header(FLASH_SLOT_B_ADDRESS, &slot_b);
    slot_a_valid = stage2_header_valid(&slot_a, 0);
    slot_b_valid = stage2_header_valid(&slot_b, 0);
    target_slot = select_install_slot(
        &slot_a,
        slot_a_valid,
        &slot_b,
        slot_b_valid
    );
    request.image_version = next_image_version(
        &slot_a,
        slot_a_valid,
        &slot_b,
        slot_b_valid
    );
    request.header_crc32 = stage2_header_crc(&request);

    total_size = STAGE2_HEADER_BYTES + request.payload_size;
    sector_count =
        (total_size + FLASH_SECTOR_SIZE - 1U) / FLASH_SECTOR_SIZE;
    neorv32_uart0_printf(
        "[INSTALL] Target slot %c, version %u; erasing %u sector%s...\n",
        (target_slot == FLASH_SLOT_A_ADDRESS) ? 'A' : 'B',
        request.image_version,
        sector_count,
        (sector_count == 1U) ? "" : "s"
    );
    for (offset = 0; offset < total_size; offset += FLASH_SECTOR_SIZE) {
        flash_erase_sector(target_slot + offset);
    }

    neorv32_uart0_printf(
        "[INSTALL] READY DATA %u\n",
        request.payload_size
    );
    crc = 0xFFFFFFFFUL;
    flash_address = target_slot + STAGE2_HEADER_BYTES;
    remaining = request.payload_size;

    while (remaining != 0U) {
        uint32_t page_bytes =
            FLASH_PAGE_SIZE - (flash_address & (FLASH_PAGE_SIZE - 1U));
        if (page_bytes > remaining) {
            page_bytes = remaining;
        }

        uart_read_exact(page, page_bytes);
        crc = crc32_update(crc, page, page_bytes);
        flash_program_page(flash_address, page, page_bytes);
        flash_address += page_bytes;
        remaining -= page_bytes;
        neorv32_uart0_putc('K');
    }

    crc ^= 0xFFFFFFFFUL;
    if (crc != request.payload_crc32) {
        halt_with_error("UART payload CRC32 mismatch");
    }

    // Commit the header last and only in the inactive/older slot.
    flash_program_page(
        target_slot,
        (const uint8_t *)&request,
        sizeof(request)
    );
    neorv32_uart0_puts("\n[INSTALL] Stage-2 flash installation complete\n");
    neorv32_uart0_printf("[INSTALL] SWITCH %u\n", UART_BAUD);
    while (neorv32_uart0_tx_busy()) {
    }
    neorv32_uart0_setup(UART_BAUD, 0);
    int handoff_command = neorv32_uart0_getc();
    if (handoff_command == 'X') {
        const uint8_t corrupt_byte = 0;
        neorv32_uart0_printf(
            "[INSTALL] TEST: corrupting newest slot %c payload\n",
            (target_slot == FLASH_SLOT_A_ADDRESS) ? 'A' : 'B'
        );
        flash_program_page(
            target_slot + STAGE2_HEADER_BYTES,
            &corrupt_byte,
            1
        );
        neorv32_uart0_puts(
            "[INSTALL] TEST: CRC fallback should select the older slot\n"
        );
    } else if (handoff_command != 'R') {
        halt_with_error("runtime baud handshake failed");
    }
}
#endif

static int load_stage2_slot(
    uint32_t slot_address,
    char slot_name,
    const stage2_header_t *header
) {
    volatile uint32_t *destination =
        (volatile uint32_t *)header->load_address;
    uint32_t crc;
    uint32_t word_count = header->payload_size / 4U;
    uint32_t start_cycles;
    uint32_t elapsed_cycles;
    uint32_t elapsed_ms;

    neorv32_uart0_printf(
        "[STAGE1] Loading slot %c version %u: %u bytes to 0x%x\n",
        slot_name,
        header->image_version,
        header->payload_size,
        header->load_address
    );

    start_cycles = neorv32_cpu_csr_read(CSR_CYCLE);
    flash_read_begin(slot_address + STAGE2_HEADER_BYTES);
    flash_read_payload(destination, word_count);
    flash_read_end();
    elapsed_cycles = neorv32_cpu_csr_read(CSR_CYCLE) - start_cycles;
    elapsed_ms = elapsed_cycles / (neorv32_sysinfo_get_clk() / 1000U);
    if (elapsed_ms == 0U) {
        elapsed_ms = 1U;
    }
    neorv32_uart0_putc('\n');
    neorv32_uart0_printf(
        "[STAGE1] Flash-to-SDRAM: %u ms, %u KiB/s\n",
        elapsed_ms,
        ((header->payload_size / 1024U) * 1000U) / elapsed_ms
    );

    // One CRC pass over the destination verifies the complete
    // flash -> SPI -> SDRAM path without stalling the SPI FIFO.
    __asm__ volatile ("fence" ::: "memory");
    crc = 0xFFFFFFFFUL;
    for (uint32_t i = 0; i < word_count; i++) {
        crc = crc32_update_word(crc, destination[i]);
    }
    crc ^= 0xFFFFFFFFUL;
    if (crc != header->payload_crc32) {
        neorv32_uart0_printf(
            "[STAGE1] Slot %c payload CRC32 mismatch: got 0x%x expected 0x%x\n",
            slot_name,
            crc,
            header->payload_crc32
        );
        return 0;
    }

    neorv32_uart0_printf(
        "[STAGE1] Slot %c image verified in SDRAM\n",
        slot_name
    );
    return 1;
}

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
    volatile uint32_t *probe =
        (volatile uint32_t *)SDRAM_EXEC_ADDRESS;
    stage2_header_t slot_a;
    stage2_header_t slot_b;
    const stage2_header_t *first_header;
    const stage2_header_t *second_header;
    uint32_t first_address;
    uint32_t second_address;
    char first_name;
    char second_name;
    int slot_a_valid;
    int slot_b_valid;
    int second_valid;

    neorv32_uart0_setup(UART_BAUD, 0);
    neorv32_uart0_puts("\n[STAGE1] Loading FreeRTOS from flash to SDRAM...\n");

    if (!neorv32_spi_available()) {
        halt_with_error("SPI controller unavailable");
    }

    // 54 MHz / (2 * 4) = 6.75 MHz. FIFO streaming keeps sequential reads
    // continuous while retaining ample margin for the board SPI flash.
    neorv32_spi_setup(CLK_PRSC_4, 0, 0, 0);
    flash_command(FLASH_WAKE_COMMAND);
    neorv32_aux_delay_ms(neorv32_sysinfo_get_clk(), 1);

#ifdef UART_INSTALLER
    install_stage2_from_uart();
#endif

    flash_read_header(FLASH_SLOT_A_ADDRESS, &slot_a);
    flash_read_header(FLASH_SLOT_B_ADDRESS, &slot_b);
    slot_a_valid = stage2_header_valid(&slot_a, 0);
    slot_b_valid = stage2_header_valid(&slot_b, 0);
    neorv32_uart0_printf(
        "[STAGE1] Headers: A=%s",
        slot_a_valid ? "valid" : "invalid"
    );
    if (slot_a_valid) {
        neorv32_uart0_printf("(v%u)", slot_a.image_version);
    }
    neorv32_uart0_printf(
        " B=%s",
        slot_b_valid ? "valid" : "invalid"
    );
    if (slot_b_valid) {
        neorv32_uart0_printf("(v%u)", slot_b.image_version);
    }
    neorv32_uart0_putc('\n');

    if ((!slot_a_valid) && (!slot_b_valid)) {
        halt_with_error("no valid Stage-2 header");
    }

    if (slot_b_valid &&
        ((!slot_a_valid) ||
         (slot_b.image_version > slot_a.image_version))) {
        first_header = &slot_b;
        first_address = FLASH_SLOT_B_ADDRESS;
        first_name = 'B';
        second_header = &slot_a;
        second_address = FLASH_SLOT_A_ADDRESS;
        second_name = 'A';
        second_valid = slot_a_valid;
    } else {
        first_header = &slot_a;
        first_address = FLASH_SLOT_A_ADDRESS;
        first_name = 'A';
        second_header = &slot_b;
        second_address = FLASH_SLOT_B_ADDRESS;
        second_name = 'B';
        second_valid = slot_b_valid;
    }

    probe[0] = 0x13579BDFUL;
    __asm__ volatile ("fence" ::: "memory");
    if (probe[0] != 0x13579BDFUL) {
        halt_with_error("SDRAM write probe failed");
    }

    if (!load_stage2_slot(first_address, first_name, first_header)) {
        if ((!second_valid) ||
            (!load_stage2_slot(
                second_address,
                second_name,
                second_header
            ))) {
            halt_with_error("all Stage-2 slots failed CRC32");
        }
        first_header = second_header;
        first_name = second_name;
    }

    neorv32_uart0_printf(
        "[STAGE1] Booting slot %c from 0x90000000\n",
        first_name
    );
    while (neorv32_uart0_tx_busy()) {
    }
    jump_to_sdram(first_header->load_address);
}
