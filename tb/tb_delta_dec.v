// Testbench of delta_dec with N lanes, driven from a file.
//
// Plusargs
//   +in=<file>    one beat per line: {last[3:0], cnt[7:0], base[63:0], data[511:0]} in hex
//   +out=<file>   written: "data cnt last" per output beat
//   +nb=<n>       number of beats in the input file
//   +s_stall= +m_stall=   chance in 1/256 of an idle or not-ready clock
//   +seed=<n>
`timescale 1ns/1ps

module tb_delta_dec;
    parameter DW = 32;
    parameter N  = 4;
    parameter NB = 4096;         // most beats in the input file

    localparam CNW = $clog2(N + 1);

    reg clk, rst;
    reg  [N*DW-1:0] s_tdata;
    reg  [CNW-1:0]  s_tcnt;
    reg  [DW-1:0]   s_tuser;
    reg             s_tlast, s_tvalid;
    wire            s_tready;
    wire [N*DW-1:0] m_tdata;
    wire [CNW-1:0]  m_tcnt;
    wire            m_tvalid, m_tlast;
    reg             m_tready;

    delta_dec #(.DW(DW), .N(N)) dut (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tcnt(s_tcnt), .s_tuser(s_tuser), .s_tvalid(s_tvalid),
        .s_tready(s_tready), .s_tlast(s_tlast),
        .m_tdata(m_tdata), .m_tcnt(m_tcnt), .m_tvalid(m_tvalid), .m_tready(m_tready),
        .m_tlast(m_tlast)
    );

    reg [587:0]  in_mem [0:NB-1];
    reg [1023:0] in_file, out_file;
    integer      fo, seed, s_stall, m_stall, nb, idx, got, cycle, first_out, last_out, sseed, mseed;
    reg          taken;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk) taken = s_tvalid && s_tready;

    always @(negedge clk) begin
        if (rst) begin
            s_tvalid <= 1'b0;
        end else if (!s_tvalid || taken) begin
            if (idx < nb && (($random(sseed) & 255) >= s_stall)) begin
                s_tvalid <= 1'b1;
                s_tdata  <= in_mem[idx][N*DW-1:0];
                s_tuser  <= in_mem[idx][512 +: DW];
                s_tcnt   <= in_mem[idx][576 +: CNW];
                s_tlast  <= in_mem[idx][584];
                idx = idx + 1;
            end else begin
                s_tvalid <= 1'b0;
            end
        end
        m_tready <= (($random(mseed) & 255) >= m_stall);
    end

    always @(posedge clk) begin
        if (!rst) begin
            cycle = cycle + 1;
            if (m_tvalid && m_tready) begin
                $fdisplay(fo, "%h %h %h", m_tdata, m_tcnt, m_tlast);
                if (first_out < 0) first_out = cycle;
                last_out = cycle;
                got = got + 1;
            end
        end
    end

    initial begin
        seed = 1; s_stall = 0; m_stall = 0; nb = 0;
        if (!$value$plusargs("in=%s", in_file) || !$value$plusargs("out=%s", out_file)) begin
            $display("FAIL missing +in or +out");
            $finish;
        end
        if ($value$plusargs("seed=%d", seed)) begin end
        if ($value$plusargs("s_stall=%d", s_stall)) begin end
        if ($value$plusargs("m_stall=%d", m_stall)) begin end
        if ($value$plusargs("nb=%d", nb)) begin end
        if (nb < 1 || nb > NB) begin
            $display("FAIL +nb must be 1 to %0d", NB);
            $finish;
        end
        sseed = seed * 3 + 1; mseed = seed * 7 + 3;
        idx = 0; got = 0; cycle = 0; first_out = -1; last_out = 0; taken = 1'b0;
        s_tvalid = 1'b0; m_tready = 1'b0; s_tdata = 0; s_tcnt = 0; s_tuser = 0; s_tlast = 1'b0;
        $readmemh(in_file, in_mem, 0, nb - 1);
        fo = $fopen(out_file, "w");
        rst = 1'b1;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        wait (got >= nb);
        repeat (20) @(negedge clk);
        $fclose(fo);
        $display("RESULT beats=%0d out_span=%0d", got, last_out - first_out + 1);
        $finish;
    end

    initial begin
        #40000000;
        $display("FAIL timeout");
        $finish;
    end
endmodule
