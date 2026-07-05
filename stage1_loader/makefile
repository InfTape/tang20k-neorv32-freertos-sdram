# Stage-1 loader: boot ROM -> IMEM -> SPI flash -> SDRAM.

NEORV32_HOME = ../third_party/neorv32-freertos/neorv32

APP_SRC = ./main.c
APP_INC = -I .
ASM_INC = -I .
APP_ELF = ./stage1.elf
APP_FLT = ./stage1-flat.bin

MARCH = rv32imc_zicsr_zifencei
MABI = ilp32
RISCV_PREFIX ?= riscv-none-elf-
EFFORT = -Os

USER_FLAGS += -Wl,--defsym,__neorv32_rom_size=16k
USER_FLAGS += -Wl,--defsym,__neorv32_rom_base=0x00000000
USER_FLAGS += -Wl,--defsym,__neorv32_ram_size=8k
USER_FLAGS += -Wl,--defsym,__neorv32_ram_base=0x80000000

INSTALLER ?= 0
ifeq ($(INSTALLER),1)
USER_FLAGS += -DEMBED_STAGE2
APP_OBJ += ./stage2_payload.o
endif

include $(NEORV32_HOME)/sw/common/common.mk
