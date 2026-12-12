// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// rice_dec
//   Golomb-Rice decoder, the reverse of rice_enc. One value per clock.
//
//   For each block the decoder takes one header beat on h_* (number of values,
//   k from 0 to KMAX, user word) and one packet of W-bit words on s_* (s_tlast on the last
//   word, s_tvbits = its valid bits). It gives the values on m_*, m_tlast on
//   the last value of the block and m_tuser = the user word on every value.
//
//   How it works: bit_unpacker shows the next QMAX + DW bits of the stream. In
//   the same clock the decoder counts the leading ones of that window, which
//   gives the code length (ones + 1 + k, or QMAX + DW for an escape), and tells
//   the unpacker to move on by that many bits. The value itself is cut out of a
//   registered copy of the window over the next three clocks.
//
//   The loop that sets the clock rate: window register, leading-ones count of
//   QMAX bits, one small adder, and the unpacker's barrel shifter back to the
//   window register. It is taken once per value, so the decoder gives one
//   value per clock but at a lower clock rate than the encoder. A decoder that
//   took two clocks per value would have a shorter path and half the rate.
//
//   After the last value of a block the padding bits of the last word are
//   skipped, which takes one more clock for most blocks.
//
//   Parameters
//     DW     value width, 4 or more.
//     W      payload word width, a power of two.
//     BLOCK  most values in a block, 2 or more.
//     QMAX   longest unary part, 1 to DW.
//     KMAX   largest k, 1 to DW-1.
//     UW     width of the user word, 1 or more.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module rice_dec #(
    parameter integer DW    = 32,
    parameter integer W     = 32,
    parameter integer BLOCK = 128,
    parameter integer QMAX  = 16,
    parameter integer KMAX  = 16,
    parameter integer UW    = 1
) (
    input  wire                          clk,
    input  wire                          rst,
    // block headers in
    input  wire [$clog2(BLOCK+1)-1:0]    h_count,
    input  wire [$clog2(KMAX+1)-1:0]     h_k,
    input  wire [UW-1:0]                 h_user,
    input  wire                          h_tvalid,
    output wire                          h_tready,
    // payload words in
    input  wire [W-1:0]                  s_tdata,
    input  wire [$clog2(W):0]            s_tvbits,
    input  wire                          s_tvalid,
    output wire                          s_tready,
    input  wire                          s_tlast,
    // values out
    output wire [DW-1:0]                 m_tdata,
    output wire [UW-1:0]                 m_tuser,
    output wire                          m_tvalid,
    input  wire                          m_tready,
    output wire                          m_tlast
);
    localparam integer CW   = $clog2(BLOCK + 1);
    localparam integer KW   = $clog2(KMAX + 1);
    localparam integer QW   = $clog2(QMAX + 1);
    localparam integer PEEK = QMAX + DW;
    localparam integer PW   = $clog2(PEEK + 1);
    localparam integer OAW  = 4;                         // output FIFO: 16 values
    localparam [OAW:0]  OROOM = 5'd8;                    // 8 values can be in flight

    localparam [QW-1:0] QMAX_Q = QMAX[QW-1:0];
    localparam [PW-1:0] ESC_L  = PEEK[PW-1:0];
    localparam [KW-1:0] KMAX_K = KMAX[KW-1:0];

    localparam [1:0] ST_IDLE = 2'd0, ST_DEC = 2'd1, ST_FLUSH = 2'd2;

    // ---- bit window -------------------------------------------------------------
    wire [PEEK-1:0] peek_data;
    wire            peek_valid;
    wire [PW-1:0]   peek_avail;
    wire            peek_last;
    reg  [PW-1:0]   consume_len;
    reg             consume_en;

    bit_unpacker #(.W(W), .PEEK(PEEK), .MSB_FIRST(1)) u_unpack (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
        .s_tvbits(s_tvbits),
        .peek_data(peek_data), .peek_valid(peek_valid), .peek_avail(peek_avail),
        .peek_last(peek_last), .consume_len(consume_len), .consume_en(consume_en)
    );

    // leading ones of the first QMAX bits of the window
    reg [QW-1:0] ones;
    reg          run;
    integer i;
    always @* begin
        ones = {QW{1'b0}};
        run  = 1'b1;
        for (i = 0; i < QMAX; i = i + 1) begin
            if (run && peek_data[PEEK-1-i])
                ones = ones + {{(QW-1){1'b0}}, 1'b1};
            else
                run = 1'b0;
        end
    end

    // ---- control -------------------------------------------------------------------
    reg [1:0]     state_r;
    reg [CW-1:0]  rem_r;         // values of the block still to decode
    reg [KW-1:0]  k_r;
    reg [UW-1:0]  user_r;
    reg           room_r;        // the output FIFO can take what is in flight

    wire          esc      = (ones == QMAX_Q);
    wire [PW-1:0] code_len = esc ? ESC_L
                           : {{(PW-QW){1'b0}}, ones} + {{(PW-KW){1'b0}}, k_r} + {{(PW-1){1'b0}}, 1'b1};
    wire          dec      = (state_r == ST_DEC) && peek_valid && room_r;
    wire          flush    = (state_r == ST_FLUSH) && peek_valid;
    wire          last_val = (rem_r == {{(CW-1){1'b0}}, 1'b1});

    assign h_tready = (state_r == ST_IDLE);

    always @* begin
        consume_en  = dec || flush;
        consume_len = dec ? code_len : peek_avail;
    end

    always @(posedge clk) begin
        if (rst) begin
            state_r <= ST_IDLE;
        end else begin
            case (state_r)
                ST_IDLE: if (h_tvalid) state_r <= ST_DEC;
                ST_DEC:  if (dec && last_val)
                             // the packet is over if this code took its last bits
                             state_r <= (peek_last && code_len == peek_avail) ? ST_IDLE : ST_FLUSH;
                default: if (flush && peek_last) state_r <= ST_IDLE;
            endcase
        end
    end

    always @(posedge clk) begin
        if (state_r == ST_IDLE && h_tvalid) begin
            rem_r  <= h_count;
            k_r    <= h_k;
            user_r <= h_user;
        end else if (dec) begin
            rem_r <= rem_r - {{(CW-1){1'b0}}, 1'b1};
        end
    end

    // ---- value pipeline (free running) ------------------------------------------
    // d1: a copy of the window and what the control found in it
    reg              d1_valid, d2_valid, d3_valid;
    reg [PEEK-1:0]   d1_win;
    reg [QW-1:0]     d1_ones, d2_ones;
    reg              d1_esc, d2_esc, d1_last, d2_last, d3_last;
    reg [KW-1:0]     d1_k, d2_k;
    // d2: the bits after the unary part, and the raw value of an escape
    reg [KMAX-1:0]   d2_rem;
    reg [DW-1:0]     d2_raw;
    // d3: the value
    reg [DW-1:0]     d3_val;

    wire [PEEK-1:0] after_unary = d1_win << (d1_ones + {{(QW-1){1'b0}}, 1'b1});
    wire [KW-1:0]   rshift      = KMAX_K - d2_k;
    wire [KMAX-1:0] rem_k       = d2_rem >> rshift;
    wire [DW-1:0]   q_x         = {{(DW-QW){1'b0}}, d2_ones};
    wire [DW-1:0]   rem_x       = {{(DW-KMAX){1'b0}}, rem_k};

    always @(posedge clk) begin
        if (rst) begin
            d1_valid <= 1'b0;
            d2_valid <= 1'b0;
            d3_valid <= 1'b0;
        end else begin
            d1_valid <= dec;
            d2_valid <= d1_valid;
            d3_valid <= d2_valid;
        end
    end

    always @(posedge clk) begin
        d1_win  <= peek_data;
        d1_ones <= ones;
        d1_esc  <= esc;
        d1_k    <= k_r;
        d1_last <= last_val;

        d2_rem  <= after_unary[PEEK-1 -: KMAX];
        d2_raw  <= d1_win[DW-1:0];
        d2_ones <= d1_ones;
        d2_esc  <= d1_esc;
        d2_k    <= d1_k;
        d2_last <= d1_last;

        d3_val  <= d2_esc ? d2_raw : ((q_x << d2_k) | rem_x);
        d3_last <= d2_last;
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire [PEEK-KMAX-1:0] after_unused = after_unary[PEEK-KMAX-1:0];
    /* verilator lint_on UNUSEDSIGNAL */

    // ---- output FIFO ------------------------------------------------------------------
    wire [OAW:0] o_level;
    /* verilator lint_off UNUSEDSIGNAL */
    wire         o_ready;
    /* verilator lint_on UNUSEDSIGNAL */

    sync_fifo #(.DW(DW + 1), .AW(OAW)) u_out (
        .clk(clk), .rst(rst),
        .s_data({d3_last, d3_val}), .s_valid(d3_valid), .s_ready(o_ready),
        .m_data({m_tlast, m_tdata}), .m_valid(m_tvalid), .m_ready(m_tready),
        .level(o_level)
    );

    always @(posedge clk) begin
        if (rst) room_r <= 1'b0;
        else     room_r <= (o_level < OROOM);
    end

    // The user word of a block is on m_tuser while that block's values leave.
    // Headers are taken one block at a time, but up to a FIFO of values of the
    // block before can still be waiting, so the word follows the values through
    // its own small FIFO, one entry per block.
    wire [UW-1:0] u_user;
    wire          u_valid;
    /* verilator lint_off UNUSEDSIGNAL */
    wire          u_ready;
    wire [OAW:0]  u_level;
    /* verilator lint_on UNUSEDSIGNAL */
    reg           h_take_r;

    always @(posedge clk) begin
        if (rst) h_take_r <= 1'b0;
        else     h_take_r <= (state_r == ST_IDLE) && h_tvalid;
    end

    sync_fifo #(.DW(UW), .AW(OAW)) u_usr (
        .clk(clk), .rst(rst),
        .s_data(user_r), .s_valid(h_take_r), .s_ready(u_ready),
        .m_data(u_user), .m_valid(u_valid), .m_ready(m_tvalid && m_tready && m_tlast),
        .level(u_level)
    );

    assign m_tuser = u_user;
    /* verilator lint_off UNUSEDSIGNAL */
    wire u_valid_unused = u_valid;
    /* verilator lint_on UNUSEDSIGNAL */
endmodule

`default_nettype wire
