// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// delta_rice_dec
//   The reverse of delta_rice_enc:
//       rice_dec -> zigzag_dec -> delta_dec
//   Takes one header beat (number of values, k, base) and one packet of words
//   per block and gives the values, m_tlast on the last value of each block.
//
//   Parameters: see rice_dec. One value per clock; the clock rate is set by
//   the loop in rice_dec.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module delta_rice_dec #(
    parameter integer DW    = 32,
    parameter integer W     = 32,
    parameter integer BLOCK = 128,
    parameter integer QMAX  = 16,
    parameter integer KMAX  = 16
) (
    input  wire                          clk,
    input  wire                          rst,
    input  wire [$clog2(BLOCK+1)-1:0]    h_count,
    input  wire [$clog2(KMAX+1)-1:0]     h_k,
    input  wire [DW-1:0]                 h_base,
    input  wire                          h_tvalid,
    output wire                          h_tready,
    input  wire [W-1:0]                  s_tdata,
    input  wire [$clog2(W):0]            s_tvbits,
    input  wire                          s_tvalid,
    output wire                          s_tready,
    input  wire                          s_tlast,
    output wire [DW-1:0]                 m_tdata,
    output wire                          m_tvalid,
    input  wire                          m_tready,
    output wire                          m_tlast
);
    wire [DW-1:0] r_tdata, r_tuser, z_tdata, z_tuser;
    wire          r_tvalid, r_tready, r_tlast;
    wire          z_tvalid, z_tready, z_tlast;
    /* verilator lint_off UNUSEDSIGNAL */
    wire          m_tcnt;
    /* verilator lint_on UNUSEDSIGNAL */

    rice_dec #(.DW(DW), .W(W), .BLOCK(BLOCK), .QMAX(QMAX), .KMAX(KMAX), .UW(DW)) u_rice (
        .clk(clk), .rst(rst),
        .h_count(h_count), .h_k(h_k), .h_user(h_base), .h_tvalid(h_tvalid), .h_tready(h_tready),
        .s_tdata(s_tdata), .s_tvbits(s_tvbits), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .s_tlast(s_tlast),
        .m_tdata(r_tdata), .m_tuser(r_tuser), .m_tvalid(r_tvalid), .m_tready(r_tready),
        .m_tlast(r_tlast)
    );

    zigzag_dec #(.DW(DW), .UW(DW)) u_zigzag (
        .clk(clk), .rst(rst),
        .s_tdata(r_tdata), .s_tuser(r_tuser), .s_tvalid(r_tvalid), .s_tready(r_tready),
        .s_tlast(r_tlast),
        .m_tdata(z_tdata), .m_tuser(z_tuser), .m_tvalid(z_tvalid), .m_tready(z_tready),
        .m_tlast(z_tlast)
    );

    delta_dec #(.DW(DW), .N(1)) u_delta (
        .clk(clk), .rst(rst),
        .s_tdata(z_tdata), .s_tcnt(1'b1), .s_tuser(z_tuser), .s_tvalid(z_tvalid),
        .s_tready(z_tready), .s_tlast(z_tlast),
        .m_tdata(m_tdata), .m_tcnt(m_tcnt), .m_tvalid(m_tvalid), .m_tready(m_tready),
        .m_tlast(m_tlast)
    );
endmodule

`default_nettype wire
