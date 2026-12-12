// Decoder testbench: rice_dec, for_dec or delta_rice_dec, driven from files.
// The value beats are written to a file that scripts/run_tests.py compares
// with the original values.
//
//   CODEC = 0 rice_dec, 1 for_dec (N values per beat), 2 delta_rice_dec
//
// Plusargs
//   +hdr=<file>     one header per line: {count[15:0], field[7:0], user[63:0]} in hex
//   +words=<file>   one word per line: {last[3:0], vbits[11:0], data[255:0]} in hex
//   +out=<file>     written: "data cnt last user" per output beat
//   +nh=<n> +nw=<n> number of headers and of words in the two files
//   +nb=<n>         number of output beats to wait for
//   +h_stall= +s_stall= +m_stall=   chance in 1/256 of an idle or not-ready clock
//   +seed=<n>
// Prints "RESULT ..." or "FAIL timeout".
`timescale 1ns/1ps

module tb_dec;
    parameter CODEC = 0;
    parameter DW    = 32;
    parameter W     = 32;
    parameter BLOCK = 128;
    parameter QMAX  = 16;
    parameter KMAX  = 16;
    parameter N     = 1;
    parameter NH    = 4096;      // most headers in the header file
    parameter NWD   = 8192;      // most words in the word file

    localparam CW  = $clog2(BLOCK + 1);
    localparam KW  = $clog2(KMAX + 1);
    localparam LW  = $clog2(DW + 1);
    localparam CNW = $clog2(N + 1);
    localparam UW  = 8;

    reg clk, rst;

    reg  [CW-1:0] h_count;
    reg  [7:0]    h_field;
    reg  [63:0]   h_user;
    reg           h_tvalid;
    wire          h_tready;

    reg  [W-1:0]        s_tdata;
    reg  [$clog2(W):0]  s_tvbits;
    reg                 s_tlast, s_tvalid;
    wire                s_tready;

    wire [N*DW-1:0] m_tdata;
    wire [CNW-1:0]  m_tcnt;
    wire [63:0]     m_user;
    wire            m_tvalid, m_tlast;
    reg             m_tready;

    generate
        if (CODEC == 0) begin : g_rice
            wire [UW-1:0] mu;
            assign m_user = {{(64-UW){1'b0}}, mu};
            assign m_tcnt = 1'b1;
            rice_dec #(.DW(DW), .W(W), .BLOCK(BLOCK), .QMAX(QMAX), .KMAX(KMAX), .UW(UW)) dut (
                .clk(clk), .rst(rst),
                .h_count(h_count), .h_k(h_field[KW-1:0]), .h_user(h_user[UW-1:0]), .h_tvalid(h_tvalid),
                .h_tready(h_tready),
                .s_tdata(s_tdata), .s_tvbits(s_tvbits), .s_tvalid(s_tvalid), .s_tready(s_tready),
                .s_tlast(s_tlast),
                .m_tdata(m_tdata), .m_tuser(mu), .m_tvalid(m_tvalid), .m_tready(m_tready),
                .m_tlast(m_tlast)
            );
        end else if (CODEC == 1) begin : g_for
            assign m_user = 64'd0;
            for_dec #(.DW(DW), .W(W), .BLOCK(BLOCK), .N(N)) dut (
                .clk(clk), .rst(rst),
                .h_count(h_count), .h_width(h_field[LW-1:0]), .h_min(h_user[DW-1:0]), .h_tvalid(h_tvalid),
                .h_tready(h_tready),
                .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
                .m_tdata(m_tdata), .m_tcnt(m_tcnt), .m_tvalid(m_tvalid), .m_tready(m_tready),
                .m_tlast(m_tlast)
            );
        end else begin : g_chain
            assign m_user = 64'd0;
            assign m_tcnt = 1'b1;
            delta_rice_dec #(.DW(DW), .W(W), .BLOCK(BLOCK), .QMAX(QMAX), .KMAX(KMAX)) dut (
                .clk(clk), .rst(rst),
                .h_count(h_count), .h_k(h_field[KW-1:0]), .h_base(h_user[DW-1:0]), .h_tvalid(h_tvalid),
                .h_tready(h_tready),
                .s_tdata(s_tdata), .s_tvbits(s_tvbits), .s_tvalid(s_tvalid), .s_tready(s_tready),
                .s_tlast(s_tlast),
                .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tready(m_tready), .m_tlast(m_tlast)
            );
        end
    endgenerate

    reg [87:0]   hdr_mem [0:NH-1];
    reg [271:0]  word_mem [0:NWD-1];
    reg [1023:0] hdr_file, words_file, out_file;
    integer      fo, seed, h_stall, s_stall, m_stall, nb, nh, nw;
    integer      hi, wi, got, cycle, first_out, last_out, hseed, sseed, mseed;
    reg          h_taken, s_taken;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk) begin
        h_taken = h_tvalid && h_tready;
        s_taken = s_tvalid && s_tready;
    end

    always @(negedge clk) begin
        if (rst) begin
            h_tvalid <= 1'b0;
            s_tvalid <= 1'b0;
        end else begin
            if (!h_tvalid || h_taken) begin
                if (hi < nh && (($random(hseed) & 255) >= h_stall)) begin
                    h_tvalid <= 1'b1;
                    h_count  <= hdr_mem[hi][72 +: CW];
                    h_field  <= hdr_mem[hi][71:64];
                    h_user   <= hdr_mem[hi][63:0];
                    hi = hi + 1;
                end else begin
                    h_tvalid <= 1'b0;
                end
            end
            if (!s_tvalid || s_taken) begin
                if (wi < nw && (($random(sseed) & 255) >= s_stall)) begin
                    s_tvalid <= 1'b1;
                    s_tdata  <= word_mem[wi][W-1:0];
                    s_tvbits <= word_mem[wi][256 +: ($clog2(W) + 1)];
                    s_tlast  <= word_mem[wi][268];
                    wi = wi + 1;
                end else begin
                    s_tvalid <= 1'b0;
                end
            end
        end
        m_tready <= (($random(mseed) & 255) >= m_stall);
    end

    always @(posedge clk) begin
        if (!rst) begin
            cycle = cycle + 1;
            if (m_tvalid && m_tready) begin
                $fdisplay(fo, "%h %h %h %h", m_tdata, m_tcnt, m_tlast, m_user);
                if (first_out < 0) first_out = cycle;
                last_out = cycle;
                got = got + 1;
            end
        end
    end

    initial begin
        seed = 1; h_stall = 0; s_stall = 0; m_stall = 0; nb = 0; nh = 0; nw = 0;
        if (!$value$plusargs("hdr=%s", hdr_file) || !$value$plusargs("words=%s", words_file)
                || !$value$plusargs("out=%s", out_file)) begin
            $display("FAIL missing +hdr, +words or +out");
            $finish;
        end
        if ($value$plusargs("seed=%d", seed)) begin end
        if ($value$plusargs("h_stall=%d", h_stall)) begin end
        if ($value$plusargs("s_stall=%d", s_stall)) begin end
        if ($value$plusargs("m_stall=%d", m_stall)) begin end
        if ($value$plusargs("nb=%d", nb)) begin end
        if ($value$plusargs("nh=%d", nh)) begin end
        if ($value$plusargs("nw=%d", nw)) begin end
        if (nh < 1 || nh > NH || nw < 1 || nw > NWD) begin
            $display("FAIL +nh must be 1 to %0d and +nw 1 to %0d", NH, NWD);
            $finish;
        end
        hseed = seed * 3 + 1; sseed = seed * 5 + 2; mseed = seed * 7 + 3;
        hi = 0; wi = 0; got = 0; cycle = 0; first_out = -1; last_out = 0;
        h_taken = 1'b0; s_taken = 1'b0; h_tvalid = 1'b0; s_tvalid = 1'b0; m_tready = 1'b0;
        h_count = {CW{1'b0}}; h_field = 8'd0; h_user = 64'd0;
        s_tdata = {W{1'b0}}; s_tvbits = 0; s_tlast = 1'b0;
        $readmemh(hdr_file, hdr_mem, 0, nh - 1);
        $readmemh(words_file, word_mem, 0, nw - 1);
        fo = $fopen(out_file, "w");
        rst = 1'b1;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        wait (got >= nb);
        repeat (60) @(negedge clk);      // anything more that arrives is an error
        $fclose(fo);
        $display("RESULT beats=%0d out_span=%0d headers_in=%0d words_in=%0d",
                 got, last_out - first_out + 1, hi, wi);
        $finish;
    end

    initial begin
        #40000000;
        $display("FAIL timeout");
        $finish;
    end
endmodule
