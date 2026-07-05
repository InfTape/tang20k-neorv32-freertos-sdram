// Tang Nano 20K system PLL: 27 MHz input -> 54 MHz output.
//
// IDIV  = IDIV_SEL + 1 = 1
// FBDIV = FBDIV_SEL + 1 = 2
// ODIV  = 16
// PFD   = 27 MHz
// CLKOUT = 27 MHz * 2 / 1 = 54 MHz
// VCO    = 54 MHz * 16 = 864 MHz

module tang20k_pll_54mhz (
    input  wire clkin,
    output wire clkout,
    output wire clkoutp,
    output wire lock
);

wire clkoutd_unused;
wire clkoutd3_unused;
wire ground = 1'b0;

rPLL pll_inst (
    .CLKOUT(clkout),
    .LOCK(lock),
    .CLKOUTP(clkoutp),
    .CLKOUTD(clkoutd_unused),
    .CLKOUTD3(clkoutd3_unused),
    .RESET(ground),
    .RESET_P(ground),
    .CLKIN(clkin),
    .CLKFB(ground),
    .FBDSEL(6'b000000),
    .IDSEL(6'b000000),
    .ODSEL(6'b000000),
    .PSDA(4'b0000),
    .DUTYDA(4'b0000),
    .FDLY(4'b0000)
);

defparam pll_inst.FCLKIN = "27";
defparam pll_inst.DEVICE = "GW2AR-18C";
defparam pll_inst.DYN_IDIV_SEL = "false";
defparam pll_inst.IDIV_SEL = 0;
defparam pll_inst.DYN_FBDIV_SEL = "false";
defparam pll_inst.FBDIV_SEL = 1;
defparam pll_inst.DYN_ODIV_SEL = "false";
defparam pll_inst.ODIV_SEL = 16;
// 180-degree phase-shifted companion clock for the embedded SDRAM.
defparam pll_inst.PSDA_SEL = "1010";
defparam pll_inst.DYN_DA_EN = "false";
defparam pll_inst.DUTYDA_SEL = "1000";
defparam pll_inst.CLKOUT_FT_DIR = 1'b1;
defparam pll_inst.CLKOUTP_FT_DIR = 1'b1;
defparam pll_inst.CLKOUT_DLY_STEP = 0;
defparam pll_inst.CLKOUTP_DLY_STEP = 0;
defparam pll_inst.CLKFB_SEL = "internal";
defparam pll_inst.CLKOUT_BYPASS = "false";
defparam pll_inst.CLKOUTP_BYPASS = "false";
defparam pll_inst.CLKOUTD_BYPASS = "false";
defparam pll_inst.DYN_SDIV_SEL = 2;
defparam pll_inst.CLKOUTD_SRC = "CLKOUT";
defparam pll_inst.CLKOUTD3_SRC = "CLKOUT";

endmodule
