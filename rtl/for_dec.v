// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// for_dec
//   Frame-of-reference decoder, the reverse of for_enc. N values per clock.
//
//   For each block the decoder takes one header beat on h_* (number of values,
//   width, minimum) and one packet of W-bit words on s_* (s_tlast on the last
//   word). It gives the values N at a time on m_*: m_tcnt of them (1..N) in
//   lanes 0 .. m_tcnt-1, m_tlast on the last beat of the block. Lanes past
//   m_tcnt are zero.
//
//   How it works: every value of a block has the same width, and the header
//   says what it is. So the position of every field is known without looking
//   at the data, and the decoder has no loop through the payload. The header
//   is turned into a stream of length beats for bit_unpacker_fixed, which cuts
//   N fields per beat out of the words; the minimum is then added to each lane.
//
//   Throughput: one beat of N values per clock while one beat needs at most
//   one new word, that is while N * width <= W. Choose W >= N * DW to hold that
//   for every width. A beat that needs more words takes one clock per word.
//
//   Parameters
//     DW     value width.
//     W      payload word width, a power of two.
//     BLOCK  most values in a block, 2 or more.
//     N      values per output beat, 1 to BLOCK.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module for_dec #(
    parameter integer DW    = 32,
    parameter integer W     = 32,
    parameter integer BLOCK = 128,
    parameter integer N     = 1
) (
    input  wire                          clk,
    input  wire                          rst,
    // block headers in
    input  wire [$clog2(BLOCK+1)-1:0]    h_count,
    input  wire [$clog2(DW+1)-1:0]       h_width,
    input  wire [DW-1:0]                 h_min,
    input  wire                          h_tvalid,
    output wire                          h_tready,
    // payload words in
    input  wire [W-1:0]                  s_tdata,
    input  wire                          s_tvalid,
    output wire                          s_tready,
    input  wire                          s_tlast,
    // values out
    output reg  [N*DW-1:0]               m_tdata,   // value i at [i*DW +: DW]
    output reg  [$clog2(N+1)-1:0]        m_tcnt,
    output reg                           m_tvalid,
    input  wire                          m_tready,
    output reg                           m_tlast
);
    localparam integer CW  = $clog2(BLOCK + 1);
    localparam integer LW  = $clog2(DW + 1);
    localparam integer CNW = $clog2(N + 1);
    localparam integer HAW = 5;                          // per-block FIFO: 32 blocks

    localparam [CW-1:0]  N_C = N[CW-1:0];
    localparam [CNW-1:0] N_N = N[CNW-1:0];

    // ---- header -> length beats --------------------------------------------------
    reg            gen_active_r;
    reg [CW-1:0]   gen_rem_r;      // values of the block not yet asked for
    reg [LW-1:0]   gen_width_r;

    wire           l_tready;
    wire           blk_ready;
    /* verilator lint_off CMPCONST */
    wire           gen_last = (gen_rem_r <= N_C);     // constant when N = BLOCK
    /* verilator lint_on CMPCONST */
    wire           gen_fire = gen_active_r && l_tready;
    wire           h_take   = h_tvalid && h_tready;

    assign h_tready = blk_ready && (!gen_active_r || (gen_fire && gen_last));

    always @(posedge clk) begin
        if (rst) begin
            gen_active_r <= 1'b0;
        end else if (h_take) begin
            gen_active_r <= 1'b1;
        end else if (gen_fire && gen_last) begin
            gen_active_r <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (h_take) begin
            gen_rem_r   <= h_count;
            gen_width_r <= h_width;
        end else if (gen_fire) begin
            gen_rem_r <= gen_rem_r - N_C;
        end
    end

    wire [N*LW-1:0] l_tlen;
    genvar gi;
    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_len
            wire [31:0] idx = gi;
            assign l_tlen[gi*LW +: LW] = (idx[CW-1:0] < gen_rem_r) ? gen_width_r : {LW{1'b0}};
            /* verilator lint_off UNUSEDSIGNAL */
            wire [31:CW] idx_unused = idx[31:CW];
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    // ---- minimum and count of each block, in step with the unpacker output -----
    wire [DW-1:0]  o_min;
    wire [CW-1:0]  o_count;
    wire           o_valid;
    wire           o_pop;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [HAW:0]   blk_level;
    /* verilator lint_on UNUSEDSIGNAL */

    sync_fifo #(.DW(DW + CW), .AW(HAW)) u_blk (
        .clk(clk), .rst(rst),
        .s_data({h_min, h_count}), .s_valid(h_tvalid && (!gen_active_r || (gen_fire && gen_last))),
        .s_ready(blk_ready),
        .m_data({o_min, o_count}), .m_valid(o_valid), .m_ready(o_pop),
        .level(blk_level)
    );

    // ---- fields ----------------------------------------------------------------------
    wire [N*DW-1:0] u_tdata;
    wire            u_tvalid;
    wire            u_tready;
    wire            u_tlast;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [N*LW-1:0] u_tlen;
    /* verilator lint_on UNUSEDSIGNAL */

    bit_unpacker_fixed #(.N(N), .L(DW), .W(W), .MSB_FIRST(1)) u_unpack (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
        .l_tlen(l_tlen), .l_tvalid(gen_active_r), .l_tready(l_tready), .l_tlast(gen_last),
        .m_tdata(u_tdata), .m_tlen(u_tlen), .m_tvalid(u_tvalid), .m_tready(u_tready),
        .m_tlast(u_tlast)
    );

    // ---- add the minimum ---------------------------------------------------------------
    reg            o_first_r;      // the next beat is the first of its block
    reg [CW-1:0]   o_rem_r;        // values of the block not yet given

    wire [CW-1:0]  rem_now = o_first_r ? o_count : o_rem_r;
    wire [CNW-1:0] cnt_now = (rem_now >= N_C) ? N_N : rem_now[CNW-1:0];
    wire           o_take  = u_tvalid && u_tready;

    assign u_tready = o_valid && (!m_tvalid || m_tready);
    assign o_pop    = o_take && u_tlast;

    always @(posedge clk) begin
        if (rst) begin
            m_tvalid  <= 1'b0;
            o_first_r <= 1'b1;
        end else begin
            if (o_take)        m_tvalid <= 1'b1;
            else if (m_tready) m_tvalid <= 1'b0;
            if (o_take)        o_first_r <= u_tlast;
        end
    end

    integer i;
    always @(posedge clk) begin
        if (o_take) begin
            o_rem_r <= rem_now - N_C;
            m_tcnt  <= cnt_now;
            m_tlast <= u_tlast;
            for (i = 0; i < N; i = i + 1)
                m_tdata[i*DW +: DW] <= (i[CNW-1:0] < cnt_now) ? u_tdata[i*DW +: DW] + o_min : {DW{1'b0}};
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire [CW-1:0] rem_unused = rem_now;
    /* verilator lint_on UNUSEDSIGNAL */
endmodule

`default_nettype wire
