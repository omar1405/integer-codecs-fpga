// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// for_enc
//   Frame-of-reference encoder with bit packing, one value per clock.
//
//   A block ends on s_tlast or after BLOCK values. For each block the encoder
//   finds the minimum and the maximum, and sends every value as its distance to
//   the minimum in exactly width = bit length of (max - min) bits. A block of
//   equal values has width 0 and no payload bits.
//
//   Each block gives
//     * one header beat on h_*: the number of values, the width and the minimum;
//     * one packet of W-bit words on m_*, first bit of the stream in the MSB of
//       the first word, m_tlast on the last word. A block of width 0 is one
//       all-zero word with m_tvbits = 0.
//   The header of a block is valid before or with its first word.
//
//   How it works: block_buffer holds the block while the minimum and maximum
//   are formed, two clocks turn them into the width, and the values are then
//   read back, reduced by the minimum and given to bit_packer. A block enters
//   while the one before it is coded, so the rate is one value per clock.
//
//   Parameters
//     DW     value width.
//     W      payload word width, a power of two.
//     BLOCK  most values in a block, 2 or more.
//     BUF_AW log2 of the block buffer depth, 2^BUF_AW >= 2 * BLOCK.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module for_enc #(
    parameter integer DW     = 32,
    parameter integer W      = 32,
    parameter integer BLOCK  = 128,
    parameter integer BUF_AW = 8
) (
    input  wire                          clk,
    input  wire                          rst,
    // values in
    input  wire [DW-1:0]                 s_tdata,
    input  wire                          s_tvalid,
    output wire                          s_tready,
    input  wire                          s_tlast,
    // block headers out
    output wire [$clog2(BLOCK+1)-1:0]    h_count,
    output wire [$clog2(DW+1)-1:0]       h_width,
    output wire [DW-1:0]                 h_min,
    output wire                          h_tvalid,
    input  wire                          h_tready,
    // payload words out
    output wire [W-1:0]                  m_tdata,
    output wire [$clog2(W):0]            m_tvbits,
    output wire                          m_tvalid,
    input  wire                          m_tready,
    output wire                          m_tlast
);
    localparam integer CW  = $clog2(BLOCK + 1);
    localparam integer LW  = $clog2(DW + 1);
    localparam integer MAW = 4;                          // header FIFOs: 16 blocks
    localparam [MAW:0] ROOM = 5'd8;                      // 8 block ends can be in flight

    // ---- block buffer ---------------------------------------------------------
    wire [DW-1:0]  v_tdata;
    wire           v_tvalid;
    wire           v_tready;
    reg            room_r;
    wire           b_valid;
    wire [CW-1:0]  b_count;
    wire [DW-1:0]  b_min, b_max;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [DW+CW-1:0] b_sum;
    wire             b_user;
    /* verilator lint_on UNUSEDSIGNAL */

    block_buffer #(.DW(DW), .UW(1), .BLOCK(BLOCK), .AW(BUF_AW)) u_buf (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tuser(1'b0), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .s_tlast(s_tlast),
        .v_tdata(v_tdata), .v_tvalid(v_tvalid), .v_tready(v_tready),
        .b_room(room_r), .b_valid(b_valid), .b_count(b_count), .b_sum(b_sum),
        .b_min(b_min), .b_max(b_max), .b_user(b_user)
    );

    // ---- width = bit length of (max - min) --------------------------------------
    reg            e1_valid, e2_valid;
    reg [CW-1:0]   e1_count, e2_count;
    reg [DW-1:0]   e1_min, e2_min;
    reg [DW-1:0]   e1_range;
    reg [LW-1:0]   e2_width;
    wire [LW-1:0]  width_c;

    bit_length #(.W(DW)) u_len (.din(e1_range), .len(width_c));

    always @(posedge clk) begin
        if (rst) begin
            e1_valid <= 1'b0;
            e2_valid <= 1'b0;
        end else begin
            e1_valid <= b_valid;
            e2_valid <= e1_valid;
        end
    end

    always @(posedge clk) begin
        e1_count <= b_count;  e1_min <= b_min;  e1_range <= b_max - b_min;
        e2_count <= e1_count; e2_min <= e1_min; e2_width <= width_c;
    end

    // ---- two header FIFOs: one feeds h_*, one feeds the coder ------------------
    wire [MAW:0]   hdr_level, meta_level;
    /* verilator lint_off UNUSEDSIGNAL */
    wire           hdr_ready, meta_ready;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [CW-1:0]  meta_count;
    wire [LW-1:0]  meta_width;
    wire [DW-1:0]  meta_min;
    wire           meta_valid;
    wire           meta_pop;

    sync_fifo #(.DW(DW + LW + CW), .AW(MAW)) u_hdr (
        .clk(clk), .rst(rst),
        .s_data({e2_min, e2_width, e2_count}), .s_valid(e2_valid), .s_ready(hdr_ready),
        .m_data({h_min, h_width, h_count}), .m_valid(h_tvalid), .m_ready(h_tready),
        .level(hdr_level)
    );

    sync_fifo #(.DW(DW + LW + CW), .AW(MAW)) u_meta (
        .clk(clk), .rst(rst),
        .s_data({e2_min, e2_width, e2_count}), .s_valid(e2_valid), .s_ready(meta_ready),
        .m_data({meta_min, meta_width, meta_count}), .m_valid(meta_valid), .m_ready(meta_pop),
        .level(meta_level)
    );

    always @(posedge clk) begin
        if (rst) room_r <= 1'b0;
        else     room_r <= (hdr_level < ROOM) && (meta_level < ROOM);
    end

    // ---- coder: read the block back, one value per clock ------------------------
    reg            active_r;
    reg [CW-1:0]   rem_r;        // values of the current block still to code
    reg [LW-1:0]   width_r;
    reg [DW-1:0]   min_r;

    reg            pa_valid;
    wire           pk_ready;
    wire           adv  = !pa_valid || pk_ready;
    wire           fire = active_r && v_tvalid && adv;
    wire           last = (rem_r == {{(CW-1){1'b0}}, 1'b1});
    wire           load = meta_valid && (!active_r || (fire && last));

    assign v_tready = active_r && adv;
    assign meta_pop = load;

    always @(posedge clk) begin
        if (rst) begin
            active_r <= 1'b0;
        end else if (load) begin
            active_r <= 1'b1;
        end else if (fire && last) begin
            active_r <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (load) begin
            rem_r   <= meta_count;
            width_r <= meta_width;
            min_r   <= meta_min;
        end else if (fire) begin
            rem_r <= rem_r - {{(CW-1){1'b0}}, 1'b1};
        end
    end

    reg [DW-1:0] pa_res;
    reg [LW-1:0] pa_len;
    reg          pa_last;

    always @(posedge clk) begin
        if (rst)      pa_valid <= 1'b0;
        else if (adv) pa_valid <= fire;
    end

    always @(posedge clk) begin
        if (adv) begin
            pa_res  <= v_tdata - min_r;
            pa_len  <= width_r;
            pa_last <= last;
        end
    end

    bit_packer #(.N(1), .L(DW), .W(W), .MSB_FIRST(1)) u_pack (
        .clk(clk), .rst(rst),
        .s_tdata(pa_res), .s_tlen(pa_len),
        .s_tvalid(pa_valid), .s_tready(pk_ready), .s_tlast(pa_last),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tready(m_tready), .m_tlast(m_tlast),
        .m_tvbits(m_tvbits)
    );
endmodule

`default_nettype wire
