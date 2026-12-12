// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// rice_enc
//   Golomb-Rice encoder for blocks of unsigned values, one value per clock.
//
//   Code of a value v with parameter k (first bit first):
//       q = v >> k
//       q <  QMAX:  q ones, a zero, then the k low bits of v
//       q >= QMAX:  QMAX ones, then all DW bits of v      (the escape)
//   A code is never longer than QMAX + DW bits.
//
//   Blocks. A block ends on s_tlast or after BLOCK values. Each block gives
//     * one header beat on h_*: the number of values, k, and the s_tuser of the
//       first value of the block;
//     * one packet of W-bit words on m_*, first bit of the stream in the MSB of
//       the first word, m_tlast on the last word, which is zero-padded and has
//       m_tvbits valid bits.
//   The header of a block is valid before or with its first word.
//
//   The parameter k
//     EST = 1  chosen per block from the block's sum: the smallest k with
//              count * 2^k >= sum, limited to KMAX. This is about log2 of the
//              mean and is the rule JPEG-LS uses. s_tk is ignored.
//     EST = 0  s_tk of the first value of the block.
//
//   How it works: block_buffer holds the block while its sum is formed, a
//   four-clock pipeline turns the sum into k, and the values are then read
//   back, split into a unary field and a remainder field, and given to
//   bit_packer. A block enters while the one before it is coded, so the rate
//   is one value per clock.
//
//   Parameters
//     DW     value width, 4 or more.
//     W      payload word width, a power of two.
//     BLOCK  most values in a block, 2 or more.
//     QMAX   longest unary part, 1 to DW.
//     KMAX   largest k, 1 to DW-1.
//     UW     width of tuser, 1 or more.
//     EST    see above.
//     BUF_AW log2 of the block buffer depth, 2^BUF_AW >= 2 * BLOCK.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module rice_enc #(
    parameter integer DW     = 32,
    parameter integer W      = 32,
    parameter integer BLOCK  = 128,
    parameter integer QMAX   = 16,
    parameter integer KMAX   = 16,
    parameter integer UW     = 1,
    parameter integer EST    = 1,
    parameter integer BUF_AW = 8
) (
    input  wire                          clk,
    input  wire                          rst,
    // values in
    input  wire [DW-1:0]                 s_tdata,
    input  wire [$clog2(KMAX+1)-1:0]     s_tk,
    input  wire [UW-1:0]                 s_tuser,
    input  wire                          s_tvalid,
    output wire                          s_tready,
    input  wire                          s_tlast,
    // block headers out
    output wire [$clog2(BLOCK+1)-1:0]    h_count,
    output wire [$clog2(KMAX+1)-1:0]     h_k,
    output wire [UW-1:0]                 h_user,
    output wire                          h_tvalid,
    input  wire                          h_tready,
    // payload words out
    output wire [W-1:0]                  m_tdata,
    output wire [$clog2(W):0]            m_tvbits,
    output wire                          m_tvalid,
    input  wire                          m_tready,
    output wire                          m_tlast
);
    localparam integer CW   = $clog2(BLOCK + 1);
    localparam integer KW   = $clog2(KMAX + 1);
    localparam integer SUMW = DW + CW;
    localparam integer LSW  = $clog2(SUMW + 1);
    localparam integer LCW  = $clog2(CW + 1);
    localparam integer LW   = $clog2(DW + 1);
    localparam integer QW   = $clog2(QMAX + 1);
    localparam integer MAW  = 4;                         // header FIFOs: 16 blocks
    localparam [MAW:0]  ROOM = 5'd8;                     // 8 block ends can be in flight

    localparam [QW-1:0]  QMAX_Q = QMAX[QW-1:0];
    localparam [LW-1:0]  QMAX_L = QMAX[LW-1:0];
    localparam [LW-1:0]  DW_L   = DW[LW-1:0];
    localparam [DW-1:0]  ONES_Q = {DW{1'b1}} >> (DW - QMAX);
    localparam [LSW-1:0] KMAX_S = KMAX[LSW-1:0];
    localparam [KW-1:0]  KMAX_K = KMAX[KW-1:0];

    // ---- block buffer ---------------------------------------------------------
    wire [DW-1:0]      v_tdata;
    wire               v_tvalid;
    wire               v_tready;
    reg                room_r;
    wire               b_valid;
    wire [CW-1:0]      b_count;
    wire [SUMW-1:0]    b_sum;
    wire [UW+KW-1:0]   b_user;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [DW-1:0]      b_min, b_max;
    /* verilator lint_on UNUSEDSIGNAL */

    block_buffer #(.DW(DW), .UW(UW + KW), .BLOCK(BLOCK), .AW(BUF_AW)) u_buf (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tuser({s_tuser, s_tk}), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .s_tlast(s_tlast),
        .v_tdata(v_tdata), .v_tvalid(v_tvalid), .v_tready(v_tready),
        .b_room(room_r), .b_valid(b_valid), .b_count(b_count), .b_sum(b_sum),
        .b_min(b_min), .b_max(b_max), .b_user(b_user)
    );

    // ---- k from the sum: smallest k with count << k >= sum ---------------------
    // Let ls and lc be the bit lengths of sum and count. Then k is ls - lc or
    // ls - lc + 1 (0 when ls < lc), and one comparison picks between them.
    wire [LSW-1:0] ls_c;
    wire [LCW-1:0] lc_c;
    bit_length #(.W(SUMW)) u_ls (.din(b_sum),   .len(ls_c));
    bit_length #(.W(CW))   u_lc (.din(b_count), .len(lc_c));

    reg              e1_valid, e2_valid, e3_valid;
    reg [CW-1:0]     e1_count, e2_count, e3_count;
    reg [SUMW-1:0]   e1_sum, e2_sum, e3_sum;
    reg [UW+KW-1:0]  e1_user, e2_user, e3_user;
    reg [LSW-1:0]    e1_ls, e2_d;
    reg [LCW-1:0]    e1_lc;
    reg [SUMW-1:0]   e3_shifted;
    reg              e3_top;                 // d >= KMAX
    reg [KW-1:0]     e3_d;

    wire [LSW-1:0] lc_x  = {{(LSW-LCW){1'b0}}, e1_lc};
    wire [LSW-1:0] d_c   = (e1_ls > lc_x) ? e1_ls - lc_x : {LSW{1'b0}};
    wire [SUMW-1:0] cnt_x = {{(SUMW-CW){1'b0}}, e2_count};

    always @(posedge clk) begin
        if (rst) begin
            e1_valid <= 1'b0;
            e2_valid <= 1'b0;
            e3_valid <= 1'b0;
        end else begin
            e1_valid <= b_valid;
            e2_valid <= e1_valid;
            e3_valid <= e2_valid;
        end
    end

    always @(posedge clk) begin
        e1_count <= b_count;  e1_sum <= b_sum;  e1_user <= b_user;
        e1_ls    <= ls_c;     e1_lc  <= lc_c;
        e2_count <= e1_count; e2_sum <= e1_sum; e2_user <= e1_user;
        e2_d     <= d_c;
        e3_count <= e2_count; e3_sum <= e2_sum; e3_user <= e2_user;
        e3_shifted <= cnt_x << e2_d;
        e3_top   <= (e2_d >= KMAX_S);
        e3_d     <= e2_d[KW-1:0];
    end

    wire [KW-1:0] k_est   = e3_top ? KMAX_K
                          : (e3_shifted >= e3_sum) ? e3_d : e3_d + {{(KW-1){1'b0}}, 1'b1};
    wire [KW-1:0] k_given = e3_user[KW-1:0];
    wire [KW-1:0] k_blk   = (EST != 0) ? k_est : k_given;

    // ---- two header FIFOs: one feeds h_*, one feeds the coder ------------------
    wire [MAW:0]   hdr_level, meta_level;
    /* verilator lint_off UNUSEDSIGNAL */
    wire           hdr_ready, meta_ready;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [CW-1:0]  meta_count;
    wire [KW-1:0]  meta_k;
    wire           meta_valid;
    wire           meta_pop;

    sync_fifo #(.DW(UW + KW + CW), .AW(MAW)) u_hdr (
        .clk(clk), .rst(rst),
        .s_data({e3_user[UW+KW-1:KW], k_blk, e3_count}), .s_valid(e3_valid), .s_ready(hdr_ready),
        .m_data({h_user, h_k, h_count}), .m_valid(h_tvalid), .m_ready(h_tready),
        .level(hdr_level)
    );

    sync_fifo #(.DW(KW + CW), .AW(MAW)) u_meta (
        .clk(clk), .rst(rst),
        .s_data({k_blk, e3_count}), .s_valid(e3_valid), .s_ready(meta_ready),
        .m_data({meta_k, meta_count}), .m_valid(meta_valid), .m_ready(meta_pop),
        .level(meta_level)
    );

    always @(posedge clk) begin
        if (rst) room_r <= 1'b0;
        else     room_r <= (hdr_level < ROOM) && (meta_level < ROOM);
    end

    // ---- coder: read the block back, one value per clock ------------------------
    reg            active_r;
    reg [CW-1:0]   rem_r;        // values of the current block still to code
    reg [KW-1:0]   k_r;

    reg            pa_valid, pb_valid;
    wire           pk_ready;
    wire           adv  = !pb_valid || pk_ready;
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
            rem_r <= meta_count;
            k_r   <= meta_k;
        end else if (fire) begin
            rem_r <= rem_r - {{(CW-1){1'b0}}, 1'b1};
        end
    end

    // stage A: quotient
    reg [DW-1:0] pa_v, pa_q;
    reg [KW-1:0] pa_k;
    reg          pa_last;

    // stage B: the two fields
    reg [DW-1:0] pb_unary, pb_v;
    reg [LW-1:0] pb_len0, pb_len1;
    reg          pb_last;

    wire [QW-1:0] q_lo   = pa_q[QW-1:0];
    wire          esc    = (|pa_q[DW-1:QW]) || (q_lo >= QMAX_Q);
    wire [DW-1:0] ones_q = ~({DW{1'b1}} << q_lo);          // q ones
    wire [LW-1:0] q_len  = {{(LW-QW){1'b0}}, q_lo} + {{(LW-1){1'b0}}, 1'b1};
    wire [LW-1:0] k_len  = {{(LW-KW){1'b0}}, pa_k};

    always @(posedge clk) begin
        if (rst) begin
            pa_valid <= 1'b0;
            pb_valid <= 1'b0;
        end else if (adv) begin
            pa_valid <= fire;
            pb_valid <= pa_valid;
        end
    end

    always @(posedge clk) begin
        if (adv) begin
            pa_v     <= v_tdata;
            pa_q     <= v_tdata >> k_r;
            pa_k     <= k_r;
            pa_last  <= last;
            pb_v     <= pa_v;
            pb_unary <= esc ? ONES_Q : {ones_q[DW-2:0], 1'b0};
            pb_len0  <= esc ? QMAX_L : q_len;
            pb_len1  <= esc ? DW_L : k_len;
            pb_last  <= pa_last;
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire ones_unused = ones_q[DW-1];
    /* verilator lint_on UNUSEDSIGNAL */

    bit_packer #(.N(2), .L(DW), .W(W), .MSB_FIRST(1)) u_pack (
        .clk(clk), .rst(rst),
        .s_tdata({pb_v, pb_unary}), .s_tlen({pb_len1, pb_len0}),
        .s_tvalid(pb_valid), .s_tready(pk_ready), .s_tlast(pb_last),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tready(m_tready), .m_tlast(m_tlast),
        .m_tvbits(m_tvbits)
    );
endmodule

`default_nettype wire
