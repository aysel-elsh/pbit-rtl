// Checks: never hits zero, no short cycle back to seed, upper 16 bits ~uniform.
`timescale 1ns/1ps
module tb_lfsr32;
    logic clk = 0, rst_n = 0, en = 0;
    logic [31:0] q;
    lfsr32 dut (.clk(clk), .rst_n(rst_n), .en(en), .q(q));
    always #5 clk = ~clk;

    localparam int SAMPLES = 100000;
    int counts [0:15];
    int errors = 0;
    logic [31:0] seed;
    real mean, chi2, expected;

    initial begin
        for (int b = 0; b < 16; b++) counts[b] = 0;
        repeat (2) @(posedge clk);
        rst_n = 1; @(posedge clk); #1;
        seed = q; en = 1;
        mean = 0.0;
        for (int k = 0; k < SAMPLES; k++) begin
            @(posedge clk); #1;
            if (q == 32'd0)  begin errors++; $display("FAIL: zero state at %0d", k); end
            if (q == seed)   begin errors++; $display("FAIL: returned to seed after %0d", k); end
            counts[q[31:28]]++;
            mean += $itor($signed(q[31:16])) / 32768.0;
        end
        mean = mean / SAMPLES;
        expected = SAMPLES / 16.0;
        chi2 = 0.0;
        for (int b = 0; b < 16; b++) chi2 += (counts[b] - expected) ** 2 / expected;

        $display("lfsr32: mean of signed upper word = %0.4f (ideal 0), chi^2(15 dof) = %0.2f", mean, chi2);
        if (mean > 0.01 || mean < -0.01) begin errors++; $display("FAIL: biased mean"); end
        if (chi2 > 37.7) begin errors++; $display("FAIL: chi^2 above p=0.001 critical value"); end

        if (errors == 0) $display("PASS tb_lfsr32");
        else             $display("FAIL tb_lfsr32 (%0d errors)", errors);
        $finish;
    end
endmodule
