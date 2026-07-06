// SPDX-License-Identifier: Apache-2.0
//
// Low-latency controller for the Tang Nano 20K embedded 64-Mbit SDR SDRAM.
// Derived from the nand2mario/sdram-tang-nano-20k controller:
// https://github.com/nand2mario/sdram-tang-nano-20k
//
// Changes for this project:
// - native 32-bit write data with four byte enables
// - 32-bit read data and an XBUS-friendly completion pulse
// - explicit reset values for integration with the NEORV32 XBUS bridge
// - open-row tracking so sequential accesses avoid activate/precharge overhead

module tang20k_sdram #(
    parameter integer FREQ       = 54_000_000,
    parameter integer ROW_WIDTH  = 11,
    parameter integer COL_WIDTH  = 8,
    parameter integer BANK_WIDTH = 2,
    parameter [3:0]   CAS        = 4'd2,
    parameter [3:0]   T_WR       = 4'd2,
    parameter [3:0]   T_MRD      = 4'd2,
    parameter [3:0]   T_RP       = 4'd1,
    parameter [3:0]   T_RCD      = 4'd1,
    parameter [3:0]   T_RC       = 4'd4
) (
    // Embedded SDRAM interface.
    inout  wire [31:0]           SDRAM_DQ,
    output reg  [ROW_WIDTH-1:0]  SDRAM_A,
    output reg  [BANK_WIDTH-1:0] SDRAM_BA,
    output wire                  SDRAM_nCS,
    output reg                   SDRAM_nWE,
    output reg                   SDRAM_nRAS,
    output reg                   SDRAM_nCAS,
    output wire                  SDRAM_CLK,
    output wire                  SDRAM_CKE,
    output reg  [3:0]            SDRAM_DQM,

    // Logic-side interface.
    input  wire                  clk,
    input  wire                  clk_sdram,
    input  wire                  resetn,
    input  wire                  rd,
    input  wire                  wr,
    input  wire                  refresh,
    input  wire [22:0]           addr,
    input  wire [31:0]           din,
    input  wire [3:0]            wmask,
    output wire [31:0]           dout,
    output reg                   data_ready,
    output reg                   busy
);

localparam [2:0] STATE_INIT              = 3'd0;
localparam [2:0] STATE_CONFIG            = 3'd1;
localparam [2:0] STATE_IDLE              = 3'd2;
localparam [2:0] STATE_READ              = 3'd3;
localparam [2:0] STATE_WRITE             = 3'd4;
localparam [2:0] STATE_REFRESH           = 3'd5;
localparam [2:0] STATE_PRECHARGE_ACCESS  = 3'd6;
localparam [2:0] STATE_PRECHARGE_REFRESH = 3'd7;

// RAS#, CAS#, WE# command encoding.
localparam [2:0] CMD_SET_MODE = 3'b000;
localparam [2:0] CMD_REFRESH  = 3'b001;
localparam [2:0] CMD_PRECHARGE = 3'b010;
localparam [2:0] CMD_ACTIVATE = 3'b011;
localparam [2:0] CMD_WRITE    = 3'b100;
localparam [2:0] CMD_READ     = 3'b101;
localparam [2:0] CMD_NOP      = 3'b111;

localparam [2:0] BURST_LEN = 3'b000;
localparam       BURST_MODE = 1'b0;
localparam [10:0] MODE_REG = {4'b0000, CAS[2:0], BURST_MODE, BURST_LEN};
localparam integer INIT_CYCLES = FREQ / 5000; // 200 us

reg        dq_output_enable;
reg [31:0] dq_out;
wire [31:0] dq_in = SDRAM_DQ;

reg [2:0]  state;
reg [3:0]  cycle;
reg [22:0] addr_buf;
reg [31:0] din_buf;
reg [3:0]  wmask_buf;
reg        access_is_read;
reg [3:0]  column_cycle;
reg        row_open;
reg [BANK_WIDTH-1:0] open_bank;
reg [ROW_WIDTH-1:0]  open_row;

wire [BANK_WIDTH-1:0] request_bank = addr[
    ROW_WIDTH + COL_WIDTH + BANK_WIDTH + 1:
    ROW_WIDTH + COL_WIDTH + 2
];
wire [ROW_WIDTH-1:0] request_row = addr[
    ROW_WIDTH + COL_WIDTH + 1:
    COL_WIDTH + 2
];
wire request_row_hit =
    row_open && (request_bank == open_bank) && (request_row == open_row);

reg [14:0] init_counter;
reg        init_done;
reg        init_done_d;
reg        configure_now;

assign SDRAM_DQ  = dq_output_enable ? dq_out : 32'bz;
assign dout      = dq_in;
assign SDRAM_CLK = clk_sdram;
assign SDRAM_CKE = 1'b1;
assign SDRAM_nCS = 1'b0;

// Generate a one-cycle configuration pulse after the required 200 us delay.
always @(posedge clk) begin
    if (!resetn) begin
        init_counter <= 15'd0;
        init_done    <= 1'b0;
        init_done_d  <= 1'b0;
        configure_now <= 1'b0;
    end else begin
        init_done_d   <= init_done;
        configure_now <= init_done & ~init_done_d;
        if (init_counter < INIT_CYCLES) begin
            init_counter <= init_counter + 15'd1;
            init_done    <= 1'b0;
        end else begin
            init_done <= 1'b1;
        end
    end
end

always @(posedge clk) begin
    // Default to NOP and make data_ready a one-cycle pulse.
    {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_NOP;
    data_ready <= 1'b0;
    cycle <= (cycle == 4'd15) ? 4'd15 : cycle + 4'd1;

    case (state)
        STATE_INIT: begin
            if (configure_now) begin
                state <= STATE_CONFIG;
                cycle <= 4'd0;
            end
        end

        STATE_CONFIG: begin
            if (cycle == 4'd0) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_PRECHARGE;
                SDRAM_A[10] <= 1'b1;
            end
            if (cycle == T_RP) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_REFRESH;
            end
            if (cycle == T_RP + T_RC) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_REFRESH;
            end
            if (cycle == T_RP + T_RC + T_RC) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_SET_MODE;
                SDRAM_A[10:0] <= MODE_REG;
            end
            if (cycle == T_RP + T_RC + T_RC + T_MRD) begin
                state <= STATE_IDLE;
                busy  <= 1'b0;
                row_open <= 1'b0;
            end
        end

        STATE_IDLE: begin
            if (rd || wr) begin
                addr_buf  <= addr;
                din_buf   <= din;
                wmask_buf <= wmask;
                access_is_read <= rd;
                busy  <= 1'b1;

                if (request_row_hit) begin
                    // The active row can accept the column command directly.
                    state <= rd ? STATE_READ : STATE_WRITE;
                    column_cycle <= 4'd0;
                    cycle <= 4'd0;
                end else if (row_open) begin
                    // Close the previous row before activating the new one.
                    {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_PRECHARGE;
                    SDRAM_A[10] <= 1'b1;
                    row_open <= 1'b0;
                    state <= STATE_PRECHARGE_ACCESS;
                    cycle <= 4'd1;
                end else begin
                    {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_ACTIVATE;
                    SDRAM_BA <= request_bank;
                    SDRAM_A <= request_row;
                    open_bank <= request_bank;
                    open_row <= request_row;
                    row_open <= 1'b1;
                    state <= rd ? STATE_READ : STATE_WRITE;
                    column_cycle <= T_RCD;
                    cycle <= 4'd1;
                end
            end else if (refresh) begin
                if (row_open) begin
                    {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_PRECHARGE;
                    SDRAM_A[10] <= 1'b1;
                    row_open <= 1'b0;
                    state <= STATE_PRECHARGE_REFRESH;
                end else begin
                    {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_REFRESH;
                    state <= STATE_REFRESH;
                end
                cycle <= 4'd1;
                busy  <= 1'b1;
            end
        end

        STATE_READ: begin
            if (cycle == column_cycle) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_READ;
                SDRAM_A[10]  <= 1'b0; // keep row open
                SDRAM_A[9:0] <= {1'b0, addr_buf[COL_WIDTH+1:2]};
                SDRAM_DQM    <= 4'b0000;
            end
            if (cycle == column_cycle + CAS) begin
                data_ready <= 1'b1;
            end
            if (cycle == column_cycle + CAS + 4'd1) begin
                state <= STATE_IDLE;
                busy  <= 1'b0;
            end
        end

        STATE_WRITE: begin
            if (cycle == column_cycle) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_WRITE;
                SDRAM_A[10]  <= 1'b0; // keep row open
                SDRAM_A[9:0] <= {1'b0, addr_buf[COL_WIDTH+1:2]};
                SDRAM_DQM    <= ~wmask_buf;
                dq_out       <= din_buf;
                dq_output_enable <= 1'b1;
            end
            if (cycle == column_cycle + 4'd1) begin
                dq_output_enable <= 1'b0;
            end
            if (cycle == column_cycle + T_WR) begin
                state <= STATE_IDLE;
                busy  <= 1'b0;
            end
        end

        STATE_PRECHARGE_ACCESS: begin
            if (cycle == T_RP) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_ACTIVATE;
                SDRAM_BA <= addr_buf[
                    ROW_WIDTH + COL_WIDTH + BANK_WIDTH + 1:
                    ROW_WIDTH + COL_WIDTH + 2
                ];
                SDRAM_A <= addr_buf[
                    ROW_WIDTH + COL_WIDTH + 1:
                    COL_WIDTH + 2
                ];
                open_bank <= addr_buf[
                    ROW_WIDTH + COL_WIDTH + BANK_WIDTH + 1:
                    ROW_WIDTH + COL_WIDTH + 2
                ];
                open_row <= addr_buf[
                    ROW_WIDTH + COL_WIDTH + 1:
                    COL_WIDTH + 2
                ];
                row_open <= 1'b1;
                state <= access_is_read ? STATE_READ : STATE_WRITE;
                column_cycle <= T_RCD;
                cycle <= 4'd1;
            end
        end

        STATE_PRECHARGE_REFRESH: begin
            if (cycle == T_RP) begin
                {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= CMD_REFRESH;
                state <= STATE_REFRESH;
                cycle <= 4'd1;
            end
        end

        STATE_REFRESH: begin
            if (cycle == T_RC) begin
                state <= STATE_IDLE;
                busy  <= 1'b0;
            end
        end

        default: begin
            state <= STATE_INIT;
            busy  <= 1'b1;
        end
    endcase

    if (!resetn) begin
        state            <= STATE_INIT;
        cycle            <= 4'd0;
        busy             <= 1'b1;
        data_ready       <= 1'b0;
        dq_output_enable <= 1'b0;
        dq_out           <= 32'd0;
        addr_buf         <= 23'd0;
        din_buf          <= 32'd0;
        wmask_buf        <= 4'd0;
        access_is_read   <= 1'b0;
        column_cycle     <= 4'd0;
        row_open         <= 1'b0;
        open_bank        <= {BANK_WIDTH{1'b0}};
        open_row         <= {ROW_WIDTH{1'b0}};
        SDRAM_A          <= {ROW_WIDTH{1'b0}};
        SDRAM_BA         <= {BANK_WIDTH{1'b0}};
        SDRAM_DQM        <= 4'b0000;
    end
end

endmodule
