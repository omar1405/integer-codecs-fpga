// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// zigzag_dec
//   The reverse of zigzag_enc:
//       m = (s >> 1) ^ -(s & 1)
//   s_tuser and s_tlast travel with the value.
//
//   Parameters
//     DW  value width, 2 or more.
//     UW  width of tuser, 1 or more.
//
//   Latency: 1 clock. One value per clock.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module zigzag_dec #(
    parameter integer DW = 32,
    parameter integer UW = 1
) (
    input  wire            clk,
    input  wire            rst,
    input  wire [DW-1:0]   s_tdata,
    input  wire [UW-1:0]   s_tuser,
    input  wire            s_tvalid,
    output wire            s_tready,
    input  wire            s_tlast,
    output reg  [DW-1:0]   m_tdata,
    output reg  [UW-1:0]   m_tuser,
    output reg             m_tvalid,
    input  wire            m_tready,
    output reg             m_tlast
);
    assign s_tready = !m_tvalid || m_tready;

    always @(posedge clk) begin
        if (rst)
            m_tvalid <= 1'b0;
        else if (s_tready)
            m_tvalid <= s_tvalid;
    end

    always @(posedge clk) begin
        if (s_tready && s_tvalid) begin
            m_tdata <= {1'b0, s_tdata[DW-1:1]} ^ {DW{s_tdata[0]}};
            m_tuser <= s_tuser;
            m_tlast <= s_tlast;
        end
    end
endmodule

`default_nettype wire
