// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// block_buffer
//   Hold the values of a block while its header is worked out. Both block
//   encoders need this: a header (the Rice parameter, or the minimum and the
//   width) depends on every value of the block, and it must be known before the
//   first value is coded.
//
//   * Values enter one per clock and wait in a FIFO. A block ends on s_tlast or
//     after BLOCK values, whichever comes first.
//   * While a block enters, its count, sum, minimum and maximum are kept. One
//     clock after its last value, b_valid pulses with these numbers and with
//     the s_tuser of its first value. The parent turns them into a header.
//   * The values leave in order on v_*. The parent reads as many as the count.
//
//   b_room: the parent holds this high while it can take more block-end pulses.
//   s_tready drops when it is low or the FIFO is full.
//
//   Parameters
//     DW     value width.
//     UW     width of tuser, 1 or more.
//     BLOCK  most values in a block, 2 or more.
//     AW     log2 of the FIFO depth. 2^AW >= 2 * BLOCK lets a block enter while
//            the one before it leaves, which keeps one value per clock.
//
//   Loops: the count, the sum (a DW + log2(BLOCK)-bit adder) and the minimum
//   and maximum (a compare and a multiplexer each).
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module block_buffer #(
    parameter integer DW    = 32,
    parameter integer UW    = 1,
    parameter integer BLOCK = 128,
    parameter integer AW    = 8
) (
    input  wire                              clk,
    input  wire                              rst,
    // values in
    input  wire [DW-1:0]                     s_tdata,
    input  wire [UW-1:0]                     s_tuser,
    input  wire                              s_tvalid,
    output wire                              s_tready,
    input  wire                              s_tlast,
    // values out, in order
    output wire [DW-1:0]                     v_tdata,
    output wire                              v_tvalid,
    input  wire                              v_tready,
    // one pulse per block
    input  wire                              b_room,
    output reg                               b_valid,
    output reg  [$clog2(BLOCK+1)-1:0]        b_count,
    output reg  [DW+$clog2(BLOCK+1)-1:0]     b_sum,
    output reg  [DW-1:0]                     b_min,
    output reg  [DW-1:0]                     b_max,
    output reg  [UW-1:0]                     b_user
);
    localparam integer CW   = $clog2(BLOCK + 1);
    localparam integer SUMW = DW + CW;
    localparam [CW-1:0] ONE   = {{(CW-1){1'b0}}, 1'b1};
    localparam [CW-1:0] FULL  = BLOCK[CW-1:0];

    wire fifo_ready;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [AW:0] fifo_level;
    /* verilator lint_on UNUSEDSIGNAL */

    assign s_tready = fifo_ready && b_room;
    wire take = s_tvalid && s_tready;

    sync_fifo #(.DW(DW), .AW(AW)) u_fifo (
        .clk(clk), .rst(rst),
        .s_data(s_tdata), .s_valid(s_tvalid && b_room), .s_ready(fifo_ready),
        .m_data(v_tdata), .m_valid(v_tvalid), .m_ready(v_tready),
        .level(fifo_level)
    );

    reg [CW-1:0]   cnt_r;      // values of the current block already taken
    reg [SUMW-1:0] sum_r;
    reg [DW-1:0]   min_r;
    reg [DW-1:0]   max_r;
    reg [UW-1:0]   user_r;

    wire            first = (cnt_r == {CW{1'b0}});
    wire [CW-1:0]   cnt_n = cnt_r + ONE;
    wire            done  = s_tlast || (cnt_n == FULL);
    wire [SUMW-1:0] v_ext = {{CW{1'b0}}, s_tdata};
    wire [SUMW-1:0] sum_n = first ? v_ext : sum_r + v_ext;
    wire [DW-1:0]   min_n = (first || s_tdata < min_r) ? s_tdata : min_r;
    wire [DW-1:0]   max_n = (first || s_tdata > max_r) ? s_tdata : max_r;
    wire [UW-1:0]   usr_n = first ? s_tuser : user_r;

    always @(posedge clk) begin
        if (rst) begin
            cnt_r   <= {CW{1'b0}};
            b_valid <= 1'b0;
        end else begin
            b_valid <= take && done;
            if (take)
                cnt_r <= done ? {CW{1'b0}} : cnt_n;
        end
    end

    always @(posedge clk) begin
        if (take) begin
            sum_r  <= sum_n;
            min_r  <= min_n;
            max_r  <= max_n;
            user_r <= usr_n;
            if (done) begin
                b_count <= cnt_n;
                b_sum   <= sum_n;
                b_min   <= min_n;
                b_max   <= max_n;
                b_user  <= usr_n;
            end
        end
    end
endmodule

`default_nettype wire
