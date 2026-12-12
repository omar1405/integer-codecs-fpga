// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// delta_rice_enc
//   Complete encoder for slowly changing or sorted values:
//       block_framer -> delta_enc -> zigzag_enc -> rice_enc
//   Values are cut into blocks of BLOCK, replaced by their zigzag-mapped
//   differences, and Golomb-Rice coded with a parameter chosen per block.
//
//   Each block gives one header beat on h_* (number of values, k, and the base,
//   the first value of the block) and one packet of words on m_*. Set s_tlast
//   on the last value of a stream to end its last block early.
//
//   Parameters: see rice_enc. One value per clock.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module delta_rice_enc #(
    parameter integer DW     = 32,
    parameter integer W      = 32,
    parameter integer BLOCK  = 128,
    parameter integer QMAX   = 16,
    parameter integer KMAX   = 16,
    parameter integer BUF_AW = 8
) (
    input  wire                          clk,
    input  wire                          rst,
    input  wire [DW-1:0]                 s_tdata,
    input  wire                          s_tvalid,
    output wire                          s_tready,
    input  wire                          s_tlast,
    output wire [$clog2(BLOCK+1)-1:0]    h_count,
    output wire [$clog2(KMAX+1)-1:0]     h_k,
    output wire [DW-1:0]                 h_base,
    output wire                          h_tvalid,
    input  wire                          h_tready,
    output wire [W-1:0]                  m_tdata,
    output wire [$clog2(W):0]            m_tvbits,
    output wire                          m_tvalid,
    input  wire                          m_tready,
    output wire                          m_tlast
);
    localparam integer KW = $clog2(KMAX + 1);

    wire [DW-1:0] f_tdata, d_tdata, d_tuser, z_tdata, z_tuser;
    wire          f_tvalid, f_tready, f_tlast;
    wire          d_tvalid, d_tready, d_tlast;
    wire          z_tvalid, z_tready, z_tlast;

    block_framer #(.DW(DW), .BLOCK(BLOCK)) u_frame (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
        .m_tdata(f_tdata), .m_tvalid(f_tvalid), .m_tready(f_tready), .m_tlast(f_tlast)
    );

    delta_enc #(.DW(DW)) u_delta (
        .clk(clk), .rst(rst),
        .s_tdata(f_tdata), .s_tvalid(f_tvalid), .s_tready(f_tready), .s_tlast(f_tlast),
        .m_tdata(d_tdata), .m_tuser(d_tuser), .m_tvalid(d_tvalid), .m_tready(d_tready),
        .m_tlast(d_tlast)
    );

    zigzag_enc #(.DW(DW), .UW(DW)) u_zigzag (
        .clk(clk), .rst(rst),
        .s_tdata(d_tdata), .s_tuser(d_tuser), .s_tvalid(d_tvalid), .s_tready(d_tready),
        .s_tlast(d_tlast),
        .m_tdata(z_tdata), .m_tuser(z_tuser), .m_tvalid(z_tvalid), .m_tready(z_tready),
        .m_tlast(z_tlast)
    );

    rice_enc #(.DW(DW), .W(W), .BLOCK(BLOCK), .QMAX(QMAX), .KMAX(KMAX), .UW(DW), .EST(1),
               .BUF_AW(BUF_AW)) u_rice (
        .clk(clk), .rst(rst),
        .s_tdata(z_tdata), .s_tk({KW{1'b0}}), .s_tuser(z_tuser), .s_tvalid(z_tvalid),
        .s_tready(z_tready), .s_tlast(z_tlast),
        .h_count(h_count), .h_k(h_k), .h_user(h_base), .h_tvalid(h_tvalid), .h_tready(h_tready),
        .m_tdata(m_tdata), .m_tvbits(m_tvbits), .m_tvalid(m_tvalid), .m_tready(m_tready),
        .m_tlast(m_tlast)
    );
endmodule

`default_nettype wire
