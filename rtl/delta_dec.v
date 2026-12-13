// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// delta_dec
//   Undo delta_enc, N values per clock.
//
//   Delta decoding is a running sum, so value i depends on every delta before
//   it. The serial chain is avoided with a parallel-prefix network: stage 1
//   forms the N partial sums of one beat without the running total, and stage 2
//   adds the running total to all of them at once. The only loop is then one
//   DW-bit adder, whatever N is.
//
//   Input beat: s_tcnt deltas (1..N) in lanes 0 .. s_tcnt-1, lane 0 first.
//   s_tlast ends a block. s_tuser is the base of the block and is read on the
//   first beat of a block. The first value of a block is the base; the first
//   delta of a block is ignored, as delta_enc defines.
//
//   Parameters
//     DW  value width.
//     N   values per beat, 1 or more.
//
//   Latency: 2 clocks. One beat per clock. The pipeline holds when m_tready is
//   low while m_tvalid is high.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module delta_dec #(
    parameter integer DW = 32,
    parameter integer N  = 1
) (
    input  wire                       clk,
    input  wire                       rst,
    input  wire [N*DW-1:0]            s_tdata,   // delta i at [i*DW +: DW]
    input  wire [$clog2(N+1)-1:0]     s_tcnt,    // valid lanes, 1..N
    input  wire [DW-1:0]              s_tuser,   // base of the block
    input  wire                       s_tvalid,
    output wire                       s_tready,
    input  wire                       s_tlast,
    output reg  [N*DW-1:0]            m_tdata,   // value i at [i*DW +: DW]
    output reg  [$clog2(N+1)-1:0]     m_tcnt,
    output reg                        m_tvalid,
    input  wire                       m_tready,
    output reg                        m_tlast
);
    localparam integer CNW = $clog2(N + 1);
    localparam integer LV  = (N > 1) ? $clog2(N) : 1;     // prefix levels

    wire ce = !m_tvalid || m_tready;
    assign s_tready = ce;

    reg first_r;                 // the next beat starts a block
    always @(posedge clk) begin
        if (rst)
            first_r <= 1'b1;
        else if (s_tvalid && s_tready)
            first_r <= s_tlast;
    end

    // ---- stage 1: partial sums of the beat (Sklansky prefix network) ----------
    // Lanes past s_tcnt are zeroed, so the last partial sum is the total of the
    // beat. Lane 0 of the first beat of a block is zeroed too.
    // Each entry depends only on the one before it. Some Verilator versions treat
    // the whole array as one signal and report a loop.
    /* verilator lint_off UNOPTFLAT */
    wire [N*DW-1:0] lvl [0:LV];
    /* verilator lint_on UNOPTFLAT */
    genvar gi, gl;
    generate
        for (gi = 0; gi < N; gi = gi + 1) begin : g_in
            wire [31:0] idx  = gi;
            wire        keep = (idx[CNW-1:0] < s_tcnt) && !(first_r && gi == 0);
            assign lvl[0][gi*DW +: DW] = keep ? s_tdata[gi*DW +: DW] : {DW{1'b0}};
            /* verilator lint_off UNUSEDSIGNAL */
            wire [31:CNW] idx_unused = idx[31:CNW];
            /* verilator lint_on UNUSEDSIGNAL */
        end
        for (gl = 0; gl < LV; gl = gl + 1) begin : g_lvl
            for (gi = 0; gi < N; gi = gi + 1) begin : g_node
                if (N > 1 && ((gi >> gl) & 1) == 1) begin : g_add
                    assign lvl[gl+1][gi*DW +: DW] =
                        lvl[gl][gi*DW +: DW] + lvl[gl][(((gi >> gl) << gl) - 1)*DW +: DW];
                end else begin : g_pass
                    assign lvl[gl+1][gi*DW +: DW] = lvl[gl][gi*DW +: DW];
                end
            end
        end
    endgenerate

    reg [N*DW-1:0]  p1_sum;
    reg [CNW-1:0]   p1_cnt;
    reg [DW-1:0]    p1_base;
    reg             p1_first;
    reg             p1_last;
    reg             p1_valid;

    always @(posedge clk) begin
        if (rst)
            p1_valid <= 1'b0;
        else if (ce)
            p1_valid <= s_tvalid;
    end

    always @(posedge clk) begin
        if (ce && s_tvalid) begin
            p1_sum   <= lvl[LV];
            p1_cnt   <= s_tcnt;
            p1_base  <= s_tuser;
            p1_first <= first_r;
            p1_last  <= s_tlast;
        end
    end

    // ---- stage 2: add the running total ------------------------------------------------
    reg  [DW-1:0] acc_r;                                  // last value decoded
    wire [DW-1:0] start = p1_first ? p1_base : acc_r;

    always @(posedge clk) begin
        if (rst)
            m_tvalid <= 1'b0;
        else if (ce)
            m_tvalid <= p1_valid;
    end

    integer i;
    always @(posedge clk) begin
        if (ce && p1_valid) begin
            for (i = 0; i < N; i = i + 1)
                m_tdata[i*DW +: DW] <= start + p1_sum[i*DW +: DW];
            acc_r   <= start + p1_sum[(N-1)*DW +: DW];
            m_tcnt  <= p1_cnt;
            m_tlast <= p1_last;
        end
    end
endmodule

`default_nettype wire
