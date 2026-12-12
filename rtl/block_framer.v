// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// block_framer
//   Cut a stream of values into blocks of at most BLOCK values. m_tlast is set
//   on every BLOCK-th value and wherever s_tlast is set, and the count starts
//   again after it. Use s_tlast to end the last, shorter block of a stream.
//
//   The data path is wires: there is no register and no latency.
//
//   Parameters
//     DW     value width.
//     BLOCK  most values in a block, 2 or more.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module block_framer #(
    parameter integer DW    = 32,
    parameter integer BLOCK = 128
) (
    input  wire            clk,
    input  wire            rst,
    input  wire [DW-1:0]   s_tdata,
    input  wire            s_tvalid,
    output wire            s_tready,
    input  wire            s_tlast,
    output wire [DW-1:0]   m_tdata,
    output wire            m_tvalid,
    input  wire            m_tready,
    output wire            m_tlast
);
    localparam integer CW     = $clog2(BLOCK);
    localparam integer LAST_I = BLOCK - 1;
    localparam [CW-1:0] LAST  = LAST_I[CW-1:0];

    reg [CW-1:0] cnt_r;     // values of the current block already passed

    assign m_tdata  = s_tdata;
    assign m_tvalid = s_tvalid;
    assign s_tready = m_tready;
    assign m_tlast  = s_tlast || (cnt_r == LAST);

    always @(posedge clk) begin
        if (rst)
            cnt_r <= {CW{1'b0}};
        else if (s_tvalid && m_tready)
            cnt_r <= m_tlast ? {CW{1'b0}} : cnt_r + {{(CW-1){1'b0}}, 1'b1};
    end
endmodule

`default_nettype wire
