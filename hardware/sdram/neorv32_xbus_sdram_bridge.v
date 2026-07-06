// SPDX-License-Identifier: Apache-2.0
//
// NEORV32 XBUS (Wishbone-compatible) to Tang Nano 20K embedded SDRAM bridge.
// Maps the 8-MiB SDRAM at 0x90000000..0x907fffff.

module neorv32_xbus_sdram_bridge #(
    parameter integer CLOCK_HZ = 54_000_000,
    parameter [31:0]  BASE_ADDRESS = 32'h9000_0000
) (
    input  wire        clk,
    input  wire        clk_sdram,
    input  wire        resetn,

    input  wire [31:0] xbus_adr_i,
    input  wire [31:0] xbus_dat_i,
    input  wire        xbus_we_i,
    input  wire [3:0]  xbus_sel_i,
    input  wire        xbus_stb_i,
    input  wire        xbus_cyc_i,
    output reg  [31:0] xbus_dat_o,
    output reg         xbus_ack_o,
    output reg         xbus_err_o,

    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    inout  wire [31:0] IO_sdram_dq,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [3:0]  O_sdram_dqm
);

localparam integer REFRESH_CYCLES = (CLOCK_HZ / 1_000_000) * 15;

localparam [2:0] BRIDGE_IDLE         = 3'd0;
localparam [2:0] BRIDGE_ACCESS_WAIT  = 3'd1;
localparam [2:0] BRIDGE_REFRESH_WAIT = 3'd2;
localparam [2:0] BRIDGE_WAIT_DROP    = 3'd3;

// A cache refill keeps CYC asserted across the complete cache line while STB
// pulses once per word. Latch a pulse if refresh/controller initialization
// prevents immediate service; treating a high CYC as a fresh request would
// duplicate the previous cache-line word.
reg        pending_valid;
reg [31:0] pending_adr;
reg [31:0] pending_dat;
reg        pending_we;
reg [3:0]  pending_sel;

wire request = pending_valid || (xbus_cyc_i && xbus_stb_i);
wire [31:0] request_adr = pending_valid ? pending_adr : xbus_adr_i;
wire [31:0] request_dat = pending_valid ? pending_dat : xbus_dat_i;
wire        request_we  = pending_valid ? pending_we  : xbus_we_i;
wire [3:0]  request_sel = pending_valid ? pending_sel : xbus_sel_i;
wire request_in_range =
    (request_adr[31:23] == BASE_ADDRESS[31:23]);

reg [2:0] state;
reg       access_is_read;
reg       busy_seen;

reg        sdram_rd;
reg        sdram_wr;
reg        sdram_refresh;
reg [22:0] sdram_addr;
reg [31:0] sdram_din;
reg [3:0]  sdram_wmask;
wire [31:0] sdram_dout;
wire        sdram_data_ready;
wire        sdram_busy;

reg [15:0] refresh_counter;
reg        refresh_pending;

tang20k_sdram #(
    .FREQ(CLOCK_HZ)
) sdram_inst (
    .SDRAM_DQ(IO_sdram_dq),
    .SDRAM_A(O_sdram_addr),
    .SDRAM_BA(O_sdram_ba),
    .SDRAM_nCS(O_sdram_cs_n),
    .SDRAM_nWE(O_sdram_wen_n),
    .SDRAM_nRAS(O_sdram_ras_n),
    .SDRAM_nCAS(O_sdram_cas_n),
    .SDRAM_CLK(O_sdram_clk),
    .SDRAM_CKE(O_sdram_cke),
    .SDRAM_DQM(O_sdram_dqm),
    .clk(clk),
    .clk_sdram(clk_sdram),
    .resetn(resetn),
    .rd(sdram_rd),
    .wr(sdram_wr),
    .refresh(sdram_refresh),
    .addr(sdram_addr),
    .din(sdram_din),
    .wmask(sdram_wmask),
    .dout(sdram_dout),
    .data_ready(sdram_data_ready),
    .busy(sdram_busy)
);

always @(posedge clk) begin
    if (!resetn) begin
        state           <= BRIDGE_IDLE;
        access_is_read  <= 1'b0;
        busy_seen       <= 1'b0;
        sdram_rd        <= 1'b0;
        sdram_wr        <= 1'b0;
        sdram_refresh   <= 1'b0;
        sdram_addr      <= 23'd0;
        sdram_din       <= 32'd0;
        sdram_wmask     <= 4'd0;
        xbus_dat_o      <= 32'd0;
        xbus_ack_o      <= 1'b0;
        xbus_err_o      <= 1'b0;
        refresh_counter <= 16'd0;
        refresh_pending <= 1'b0;
        pending_valid   <= 1'b0;
        pending_adr     <= 32'd0;
        pending_dat     <= 32'd0;
        pending_we      <= 1'b0;
        pending_sel     <= 4'd0;
    end else begin
        xbus_ack_o    <= 1'b0;
        xbus_err_o    <= 1'b0;
        sdram_rd      <= 1'b0;
        sdram_wr      <= 1'b0;
        sdram_refresh <= 1'b0;

        if (!refresh_pending) begin
            if (refresh_counter >= REFRESH_CYCLES - 1) begin
                refresh_pending <= 1'b1;
            end else begin
                refresh_counter <= refresh_counter + 16'd1;
            end
        end

        case (state)
            BRIDGE_IDLE: begin
                busy_seen <= 1'b0;
                if (refresh_pending) begin
                    if (xbus_cyc_i && xbus_stb_i && !pending_valid) begin
                        pending_valid <= 1'b1;
                        pending_adr   <= xbus_adr_i;
                        pending_dat   <= xbus_dat_i;
                        pending_we    <= xbus_we_i;
                        pending_sel   <= xbus_sel_i;
                    end
                    if (!sdram_busy) begin
                        sdram_refresh   <= 1'b1;
                        refresh_pending <= 1'b0;
                        refresh_counter <= 16'd0;
                        state           <= BRIDGE_REFRESH_WAIT;
                    end
                end else if (request) begin
                    if (!request_in_range) begin
                        xbus_err_o <= 1'b1;
                        pending_valid <= 1'b0;
                        state      <= BRIDGE_WAIT_DROP;
                    end else if (!sdram_busy) begin
                        sdram_addr     <= request_adr[22:0];
                        sdram_din      <= request_dat;
                        sdram_wmask    <= request_sel;
                        access_is_read <= !request_we;
                        busy_seen      <= 1'b0;
                        pending_valid  <= 1'b0;
                        if (request_we) begin
                            sdram_wr <= 1'b1;
                        end else begin
                            sdram_rd <= 1'b1;
                        end
                        state <= BRIDGE_ACCESS_WAIT;
                    end else if (!pending_valid) begin
                        pending_valid <= 1'b1;
                        pending_adr   <= xbus_adr_i;
                        pending_dat   <= xbus_dat_i;
                        pending_we    <= xbus_we_i;
                        pending_sel   <= xbus_sel_i;
                    end
                end
            end

            BRIDGE_ACCESS_WAIT: begin
                if (sdram_busy) begin
                    busy_seen <= 1'b1;
                end
                if (access_is_read) begin
                    if (sdram_data_ready) begin
                        xbus_dat_o <= sdram_dout;
                        xbus_ack_o <= 1'b1;
                        state      <= BRIDGE_WAIT_DROP;
                    end
                end else if (busy_seen && !sdram_busy) begin
                    xbus_ack_o <= 1'b1;
                    state      <= BRIDGE_WAIT_DROP;
                end
            end

            BRIDGE_REFRESH_WAIT: begin
                // The XBUS master is unaware of SDRAM refresh. Preserve a
                // one-cycle STB that starts while refresh is already active.
                if (xbus_cyc_i && xbus_stb_i && !pending_valid) begin
                    pending_valid <= 1'b1;
                    pending_adr   <= xbus_adr_i;
                    pending_dat   <= xbus_dat_i;
                    pending_we    <= xbus_we_i;
                    pending_sel   <= xbus_sel_i;
                end
                if (sdram_busy) begin
                    busy_seen <= 1'b1;
                end
                if (busy_seen && !sdram_busy) begin
                    state <= BRIDGE_IDLE;
                end
            end

            BRIDGE_WAIT_DROP: begin
                // STB drops between NEORV32 single transfers even when CYC
                // remains high for registered feedback or a back-to-back
                // instruction fetch.
                if (!xbus_stb_i) begin
                    state <= BRIDGE_IDLE;
                end
            end

            default: state <= BRIDGE_IDLE;
        endcase
    end
end

endmodule
