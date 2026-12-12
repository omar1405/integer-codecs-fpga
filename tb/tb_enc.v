// Encoder testbench: rice_enc, for_enc or delta_rice_enc, driven from a file.
// The header beats and the payload words are written to files that
// scripts/run_tests.py compares with the Python model.
//
//   CODEC = 0 rice_enc, 1 for_enc, 2 delta_rice_enc
//
// Plusargs
//   +in=<file>      one value per line: {last[3:0], k[7:0], data[63:0]} in hex
//   +hdr=<file>     written: "count field user" per header (field = k or width,
//                   user = user word, minimum or base)
//   +words=<file>   written: "data vbits last" per payload word
//   +nv=<n>         number of values in the input file
//   +nh=<n> +nw=<n> number of headers and words to wait for
//   +s_stall= +h_stall= +m_stall=   chance in 1/256 of an idle or not-ready clock
//   +seed=<n>
// Prints "RESULT ..." or "FAIL timeout".
`timescale 1ns/1ps

module tb_enc;
    parameter CODEC  = 0;
    parameter DW     = 32;
    parameter W      = 32;
    parameter BLOCK  = 128;
    parameter QMAX   = 16;
    parameter KMAX   = 16;
    parameter EST    = 1;
    parameter BUF_AW = 8;
    parameter NV     = 4096;     // most values in the input file

    localparam CW = $clog2(BLOCK + 1);
    localparam KW = $clog2(KMAX + 1);
    localparam LW = $clog2(DW + 1);
    localparam UW = 8;

    reg clk, rst;

    reg  [DW-1:0] s_tdata;
    reg  [KW-1:0] s_tk;
    reg           s_tlast;
    reg           s_tvalid;
    wire          s_tready;

    wire [CW-1:0] h_count;
    wire [7:0]    h_field;
    wire [63:0]   h_user;
    wire          h_tvalid;
    reg           h_tready;

    wire [W-1:0]        m_tdata;
    wire [$clog2(W):0]  m_tvbits;
    wire                m_tvalid, m_tlast;
    reg                 m_tready;

    generate
        if (CODEC == 0) begin : g_rice
            wire [KW-1:0] hk;
            wire [UW-1:0] hu;
            assign h_field = {{(8-KW){1'b0}}, hk};
            assign h_user  = {{(64-UW){1'b0}}, hu};
            rice_enc #(.DW(DW), .W(W), .BLOCK(BLOCK), .QMAX(QMAX), .KMAX(KMAX), .UW(UW), .EST(EST),
                       .BUF_AW(BUF_AW)) dut (
                .clk(clk), .rst(rst),
                .s_tdata(s_tdata), .s_tk(s_tk), .s_tuser(s_tdata[UW-1:0] ^ 8'hA5), .s_tvalid(s_tvalid),
                .s_tready(s_tready), .s_tlast(s_tlast),
                .h_count(h_count), .h_k(hk), .h_user(hu), .h_tvalid(h_tvalid), .h_tready(h_tready),
                .m_tdata(m_tdata), .m_tvbits(m_tvbits), .m_tvalid(m_tvalid), .m_tready(m_tready),
                .m_tlast(m_tlast)
            );
        end else if (CODEC == 1) begin : g_for
            wire [LW-1:0] hw;
            wire [DW-1:0] hm;
            assign h_field = {{(8-LW){1'b0}}, hw};
            assign h_user  = {{(64-DW){1'b0}}, hm};
            for_enc #(.DW(DW), .W(W), .BLOCK(BLOCK), .BUF_AW(BUF_AW)) dut (
                .clk(clk), .rst(rst),
                .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
                .h_count(h_count), .h_width(hw), .h_min(hm), .h_tvalid(h_tvalid), .h_tready(h_tready),
                .m_tdata(m_tdata), .m_tvbits(m_tvbits), .m_tvalid(m_tvalid), .m_tready(m_tready),
                .m_tlast(m_tlast)
            );
        end else begin : g_chain
            wire [KW-1:0] hk;
            wire [DW-1:0] hb;
            assign h_field = {{(8-KW){1'b0}}, hk};
            assign h_user  = {{(64-DW){1'b0}}, hb};
            delta_rice_enc #(.DW(DW), .W(W), .BLOCK(BLOCK), .QMAX(QMAX), .KMAX(KMAX), .BUF_AW(BUF_AW)) dut (
                .clk(clk), .rst(rst),
                .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
                .h_count(h_count), .h_k(hk), .h_base(hb), .h_tvalid(h_tvalid), .h_tready(h_tready),
                .m_tdata(m_tdata), .m_tvbits(m_tvbits), .m_tvalid(m_tvalid), .m_tready(m_tready),
                .m_tlast(m_tlast)
            );
        end
    endgenerate

    reg [75:0]   in_mem [0:NV-1];
    reg [1023:0] in_file, hdr_file, words_file;
    integer      fh, fw, seed, s_stall, h_stall, m_stall, nh, nw, nv;
    integer      idx, got_h, got_w, cycle, first_in, last_in, last_out, sseed, hseed, mseed;
    reg          taken;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // source
    always @(posedge clk) taken = s_tvalid && s_tready;

    always @(negedge clk) begin
        if (rst) begin
            s_tvalid <= 1'b0;
        end else if (!s_tvalid || taken) begin
            if (idx < nv && (($random(sseed) & 255) >= s_stall)) begin
                s_tvalid <= 1'b1;
                s_tdata  <= in_mem[idx][DW-1:0];
                s_tk     <= in_mem[idx][64 +: KW];
                s_tlast  <= in_mem[idx][72];
                idx = idx + 1;
            end else begin
                s_tvalid <= 1'b0;
            end
        end
    end

    // sinks
    always @(negedge clk) begin
        h_tready <= (($random(hseed) & 255) >= h_stall);
        m_tready <= (($random(mseed) & 255) >= m_stall);
    end

    always @(posedge clk) begin
        if (!rst) begin
            cycle = cycle + 1;
            if (s_tvalid && s_tready) begin
                if (first_in < 0) first_in = cycle;
                last_in = cycle;
            end
            if (h_tvalid && h_tready) begin
                $fdisplay(fh, "%h %h %h", h_count, h_field, h_user);
                got_h = got_h + 1;
            end
            if (m_tvalid && m_tready) begin
                $fdisplay(fw, "%h %h %h", m_tdata, m_tvbits, m_tlast);
                got_w = got_w + 1;
                last_out = cycle;
            end
        end
    end

    initial begin
        seed = 1; s_stall = 0; h_stall = 0; m_stall = 0; nh = 0; nw = 0; nv = 0;
        if (!$value$plusargs("in=%s", in_file) || !$value$plusargs("hdr=%s", hdr_file)
                || !$value$plusargs("words=%s", words_file)) begin
            $display("FAIL missing +in, +hdr or +words");
            $finish;
        end
        if ($value$plusargs("seed=%d", seed)) begin end
        if ($value$plusargs("s_stall=%d", s_stall)) begin end
        if ($value$plusargs("h_stall=%d", h_stall)) begin end
        if ($value$plusargs("m_stall=%d", m_stall)) begin end
        if ($value$plusargs("nh=%d", nh)) begin end
        if ($value$plusargs("nw=%d", nw)) begin end
        if ($value$plusargs("nv=%d", nv)) begin end
        if (nv < 1 || nv > NV) begin
            $display("FAIL +nv must be 1 to %0d", NV);
            $finish;
        end
        sseed = seed * 3 + 1; hseed = seed * 5 + 2; mseed = seed * 7 + 3;
        idx = 0; got_h = 0; got_w = 0; cycle = 0; first_in = -1; last_in = 0; last_out = 0;
        taken = 1'b0; s_tvalid = 1'b0; s_tdata = {DW{1'b0}}; s_tk = {KW{1'b0}}; s_tlast = 1'b0;
        h_tready = 1'b0; m_tready = 1'b0;
        $readmemh(in_file, in_mem, 0, nv - 1);
        fh = $fopen(hdr_file, "w");
        fw = $fopen(words_file, "w");
        rst = 1'b1;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        wait (got_h >= nh && got_w >= nw);
        repeat (60) @(negedge clk);      // anything more that arrives is an error
        $fclose(fh);
        $fclose(fw);
        $display("RESULT headers=%0d words=%0d in_span=%0d out_last=%0d first_in=%0d",
                 got_h, got_w, last_in - first_in + 1, last_out, first_in);
        $finish;
    end

    initial begin
        #40000000;
        $display("FAIL timeout");
        $finish;
    end
endmodule
