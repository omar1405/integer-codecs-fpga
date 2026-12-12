// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// zigzag_enc
//   Map signed values to unsigned ones so that small magnitudes become small
//   numbers: 0, -1, 1, -2, 2, ... become 0, 1, 2, 3, 4, ...
//       m = (s << 1) ^ (s >>> (DW-1))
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

module zigzag_enc #(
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
            m_tdata <= {s_tdata[DW-2:0], 1'b0} ^ {DW{s_tdata[DW-1]}};
            m_tuser <= s_tuser;
            m_tlast <= s_tlast;
        end
    end
endmodule

`default_nettype wire
