// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// bit_length
//   Number of bits needed to write an unsigned number: 0 for 0, 1 for 1, 2 for
//   2 and 3, and so on (the position of the highest set bit, plus one).
//   Combinational.
//
//   Parameters
//     W  input width, 1 or more. The result is $clog2(W+1) bits wide.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module bit_length #(
    parameter integer W = 32
) (
    input  wire [W-1:0]             din,
    output reg  [$clog2(W+1)-1:0]   len
);
    localparam integer LW = $clog2(W + 1);

    integer i;
    always @* begin
        len = {LW{1'b0}};
        for (i = 0; i < W; i = i + 1)
            if (din[i])
                len = i[LW-1:0] + {{(LW-1){1'b0}}, 1'b1};
    end
endmodule

`default_nettype wire
