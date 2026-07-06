-- ================================================================================
-- NEORV32 Tang Nano 20K setup with a 27 MHz -> 54 MHz Gowin rPLL
-- ================================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library neorv32;
use neorv32.neorv32_package.all;

entity neorv32_test_setup_bootloader is
  generic (
    CLOCK_FREQUENCY : natural := 54000000;
    IMEM_SIZE        : natural := 16*1024;
    DMEM_SIZE        : natural := 8*1024
  );
  port (
    -- Global control
    clk_i       : in  std_ulogic; -- board oscillator: 27 MHz
    rst_i       : in  std_ulogic; -- external reset, active-high
    -- GPIO
    gpio_o      : out std_ulogic_vector(5 downto 0);
    -- UART0
    uart0_txd_o : out std_ulogic;
    uart0_rxd_i : in  std_ulogic;
    -- Board configuration SPI flash
    flash_miso_i : in  std_ulogic;
    flash_mosi_o : out std_ulogic;
    flash_csn_o  : out std_ulogic;
    flash_clk_o  : out std_ulogic;
    flash_wpn_o  : out std_ulogic;
    -- Embedded 64-Mbit SDR SDRAM ("magic" GW2AR top-level port names)
    O_sdram_clk   : out   std_logic;
    O_sdram_cke   : out   std_logic;
    O_sdram_cs_n  : out   std_logic;
    O_sdram_cas_n : out   std_logic;
    O_sdram_ras_n : out   std_logic;
    O_sdram_wen_n : out   std_logic;
    IO_sdram_dq   : inout std_logic_vector(31 downto 0);
    O_sdram_addr  : out   std_logic_vector(10 downto 0);
    O_sdram_ba    : out   std_logic_vector(1 downto 0);
    O_sdram_dqm   : out   std_logic_vector(3 downto 0)
  );
end entity;

architecture neorv32_test_setup_bootloader_rtl of neorv32_test_setup_bootloader is

  component tang20k_pll_54mhz is
    port (
      clkin  : in  std_logic;
      clkout : out std_logic;
      clkoutp : out std_logic;
      lock   : out std_logic
    );
  end component;

  component neorv32_xbus_sdram_bridge is
    port (
      clk          : in    std_logic;
      clk_sdram    : in    std_logic;
      resetn       : in    std_logic;
      xbus_adr_i   : in    std_logic_vector(31 downto 0);
      xbus_dat_i   : in    std_logic_vector(31 downto 0);
      xbus_we_i    : in    std_logic;
      xbus_sel_i   : in    std_logic_vector(3 downto 0);
      xbus_stb_i   : in    std_logic;
      xbus_cyc_i   : in    std_logic;
      xbus_dat_o   : out   std_logic_vector(31 downto 0);
      xbus_ack_o   : out   std_logic;
      xbus_err_o   : out   std_logic;
      O_sdram_clk   : out   std_logic;
      O_sdram_cke   : out   std_logic;
      O_sdram_cs_n  : out   std_logic;
      O_sdram_cas_n : out   std_logic;
      O_sdram_ras_n : out   std_logic;
      O_sdram_wen_n : out   std_logic;
      IO_sdram_dq   : inout std_logic_vector(31 downto 0);
      O_sdram_addr  : out   std_logic_vector(10 downto 0);
      O_sdram_ba    : out   std_logic_vector(1 downto 0);
      O_sdram_dqm   : out   std_logic_vector(3 downto 0)
    );
  end component;

  signal clk_sys        : std_logic;
  signal clk_sdram      : std_logic;
  signal pll_locked     : std_logic;
  signal reset_sync     : std_logic_vector(1 downto 0);
  signal rst_active_low : std_ulogic;
  signal con_gpio_out   : std_ulogic_vector(31 downto 0);
  signal con_spi_csn    : std_ulogic_vector(7 downto 0);
  signal xbus_adr       : std_ulogic_vector(31 downto 0);
  signal xbus_dat_write : std_ulogic_vector(31 downto 0);
  signal xbus_dat_read  : std_logic_vector(31 downto 0);
  signal xbus_we        : std_ulogic;
  signal xbus_sel       : std_ulogic_vector(3 downto 0);
  signal xbus_stb       : std_ulogic;
  signal xbus_cyc       : std_ulogic;
  signal xbus_ack       : std_logic;
  signal xbus_err       : std_logic;

begin

  -- Generate the 54 MHz processor clock from the board's fixed 27 MHz oscillator.
  sys_pll_inst : tang20k_pll_54mhz
    port map (
      clkin  => clk_i,
      clkout => clk_sys,
      clkoutp => clk_sdram,
      lock   => pll_locked
    );

  -- Assert reset asynchronously if the button is pressed or the PLL loses lock.
  -- Deassert reset synchronously in the 54 MHz clock domain.
  reset_synchronizer : process(clk_sys, rst_i, pll_locked)
  begin
    if (rst_i = '1') or (pll_locked = '0') then
      reset_sync <= (others => '0');
    elsif rising_edge(clk_sys) then
      reset_sync(0) <= '1';
      reset_sync(1) <= reset_sync(0);
    end if;
  end process;

  rst_active_low <= reset_sync(1);

  neorv32_top_inst : neorv32_top
  generic map (
    -- Clocking
    CLOCK_FREQUENCY  => CLOCK_FREQUENCY,
    -- Boot configuration
    BOOT_MODE_SELECT => 0,
    -- RISC-V CPU extensions
    RISCV_ISA_C      => true,
    RISCV_ISA_M      => true,
    RISCV_ISA_Zicntr => true,
    CPU_FAST_MUL_EN  => true,
    -- Internal memories
    -- Keep IMEM as a bootloader recovery/upload target. The stage-3
    -- application image itself is linked to and executes from SDRAM.
    IMEM_EN           => true,
    IMEM_SIZE         => IMEM_SIZE,
    DMEM_EN           => true,
    DMEM_SIZE         => DMEM_SIZE,
    -- Cache SDRAM instruction fetches. Burst refill stays disabled because
    -- the simple SDRAM bridge currently accepts one XBUS beat at a time.
    ICACHE_EN          => true,
    ICACHE_NUM_BLOCKS  => 4,
    CACHE_BLOCK_SIZE   => 64,
    CACHE_BURSTS_EN    => false,
    -- Processor peripherals
    IO_GPIO_NUM       => 6,
    IO_CLINT_EN       => true,
    IO_GPTMR_NUM      => 1,
    IO_UART0_EN       => true,
    IO_UART0_RX_FIFO  => 16,
    IO_UART0_TX_FIFO  => 16,
    IO_SPI_EN         => true,
    IO_SPI_FIFO       => 8,
    IO_WDT_EN         => true,
    XBUS_EN           => true,
    XBUS_TIMEOUT      => 32768
  )
  port map (
    -- Global control
    clk_i       => clk_sys,
    rstn_i      => rst_active_low,
    -- GPIO
    gpio_o      => con_gpio_out,
    -- UART0
    uart0_txd_o => uart0_txd_o,
    uart0_rxd_i => uart0_rxd_i,
    -- SPI flash used by the bootloader. CS0 selects the board flash.
    spi_clk_o   => flash_clk_o,
    spi_dat_o   => flash_mosi_o,
    spi_dat_i   => flash_miso_i,
    spi_csn_o   => con_spi_csn,
    -- External bus
    xbus_adr_o  => xbus_adr,
    xbus_dat_o  => xbus_dat_write,
    xbus_we_o   => xbus_we,
    xbus_sel_o  => xbus_sel,
    xbus_stb_o  => xbus_stb,
    xbus_cyc_o  => xbus_cyc,
    xbus_dat_i  => std_ulogic_vector(xbus_dat_read),
    xbus_ack_i  => xbus_ack,
    xbus_err_i  => xbus_err
  );

  sdram_bridge_inst : neorv32_xbus_sdram_bridge
    port map (
      clk          => clk_sys,
      clk_sdram    => clk_sdram,
      resetn       => rst_active_low,
      xbus_adr_i   => std_logic_vector(xbus_adr),
      xbus_dat_i   => std_logic_vector(xbus_dat_write),
      xbus_we_i    => xbus_we,
      xbus_sel_i   => std_logic_vector(xbus_sel),
      xbus_stb_i   => xbus_stb,
      xbus_cyc_i   => xbus_cyc,
      xbus_dat_o   => xbus_dat_read,
      xbus_ack_o   => xbus_ack,
      xbus_err_o   => xbus_err,
      O_sdram_clk   => O_sdram_clk,
      O_sdram_cke   => O_sdram_cke,
      O_sdram_cs_n  => O_sdram_cs_n,
      O_sdram_cas_n => O_sdram_cas_n,
      O_sdram_ras_n => O_sdram_ras_n,
      O_sdram_wen_n => O_sdram_wen_n,
      IO_sdram_dq   => IO_sdram_dq,
      O_sdram_addr  => O_sdram_addr,
      O_sdram_ba    => O_sdram_ba,
      O_sdram_dqm   => O_sdram_dqm
    );

  -- Tang Nano 20K LEDs are active-low.
  gpio_o <= not con_gpio_out(5 downto 0);

  flash_csn_o <= con_spi_csn(0);
  -- Keep the active-low write-protect input deasserted. The flash also has a
  -- board pull-up, so it remains protected during FPGA configuration.
  flash_wpn_o <= '1';

end architecture;
