# Tang Nano 20K FreeRTOS application.
#
# The official kernel and RISC-V port stay pinned in the upstream submodule.
# Board startup, hooks and application code live in this project.

DEMO_HOME = ../third_party/neorv32-freertos/demo
FREERTOS_HOME = ../third_party/neorv32-freertos/FreeRTOS-Kernel
NEORV32_HOME = ../third_party/neorv32-freertos/neorv32

APPLICATION ?= blinky.c
APP_SRC = ./main.c ./$(APPLICATION)
APP_INC = -I . -I $(DEMO_HOME)
ASM_INC = -I . -I $(DEMO_HOME)
USER_FLAGS =
APP_ELF = ./main.elf
APP_FLT = ./elf.bin
APP_EXE = ./neorv32_exe.bin

APP_SRC += $(wildcard $(FREERTOS_HOME)/*.c)
APP_INC += -I $(FREERTOS_HOME)/include

APP_SRC += $(wildcard $(FREERTOS_HOME)/portable/GCC/RISC-V/*.c)
APP_SRC += $(FREERTOS_HOME)/portable/GCC/RISC-V/portASM.S
APP_INC += -I $(FREERTOS_HOME)/portable/GCC/RISC-V

APP_SRC += $(FREERTOS_HOME)/portable/MemMang/heap_4.c

MARCH = rv32imc_zicsr_zifencei
MABI = ilp32
RISCV_PREFIX ?= riscv-none-elf-
EFFORT = -Os

# Stage-3 layout: the bootloader copies this image from SPI flash into SDRAM.
# Code/rodata use the first MiB; data/BSS/FreeRTOS heap/stack use the second.
USER_FLAGS += -Wl,--defsym,__neorv32_rom_size=1m
USER_FLAGS += -Wl,--defsym,__neorv32_rom_base=0x90000000
USER_FLAGS += -Wl,--defsym,__neorv32_ram_size=1m
USER_FLAGS += -Wl,--defsym,__neorv32_ram_base=0x90100000

include $(NEORV32_HOME)/sw/common/common.mk
