// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// delta_enc
//   First-order delta: every value is replaced by its difference to the value
//   before it, modulo 2^DW. s_tlast ends a block.
//
//   * m_tuser is the base of the block, its first value, on every beat of the
//     block. The decoder starts each block from the base, so a block can be
//     decoded without the block before it.
//   * The first delta of a block is still the difference to the last value of
//     the block before it, which keeps it as small as its neighbours. The
//     decoder ignores it. The first delta after reset is 0.
//
//   Parameters
//     DW  value width.
//
//   Latency: 1 clock. One value per clock. The only loop is the register that
//   holds the previous value.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module delta_enc #(
    parameter integer DW = 32
) (
    input  wire            clk,
    input  wire            rst,
    input  wire [DW-1:0]   s_tdata,
    input  wire            s_tvalid,
    output wire            s_tready,
    input  wire            s_tlast,
    output reg  [DW-1:0]   m_tdata,     // delta
    output reg  [DW-1:0]   m_tuser,     // base of the block
    output reg             m_tvalid,
    input  wire            m_tready,
    output reg             m_tlast
);
    reg [DW-1:0] prev_r;       // last value taken
    reg          have_prev_r;  // a value has been taken since reset
    reg          first_r;      // the next value starts a block

    wire take = s_tvalid && s_tready;

    assign s_tready = !m_tvalid || m_tready;

    always @(posedge clk) begin
        if (rst) begin
            m_tvalid    <= 1'b0;
            have_prev_r <= 1'b0;
            first_r     <= 1'b1;
        end else begin
            if (s_tready)
                m_tvalid <= s_tvalid;
            if (take) begin
                have_prev_r <= 1'b1;
                first_r     <= s_tlast;
            end
        end
    end

    always @(posedge clk) begin
        if (take) begin
            prev_r  <= s_tdata;
            m_tdata <= have_prev_r ? s_tdata - prev_r : {DW{1'b0}};
            m_tlast <= s_tlast;
            if (first_r)
                m_tuser <= s_tdata;
        end
    end
endmodule

`default_nettype wire
