// Sweeps the input field and checks the measured average <m> against tanh(I).
`timescale 1ns/1ps
module tb_pbit;
    logic clk = 0, rst_n = 0, en = 0;
    logic signed [7:0] field;
    logic [31:0] rnd;
    logic m;

    lfsr32 u_rng (.clk(clk), .rst_n(rst_n), .en(en), .q(rnd));
    pbit   dut   (.clk(clk), .rst_n(rst_n), .en(en), .field(field), .rnd(rnd[31:16]), .m(m));
    always #5 clk = ~clk;

    localparam int SAMPLES = 20000;
    // 4.5 sigma of a +-1 average over SAMPLES draws is ~0.032
    localparam real TOL = 0.035;
    int errors = 0;
    int plus;
    real avg, ideal, x;

    initial begin
        field = 0;
        repeat (2) @(posedge clk);
        rst_n = 1; en = 1;
        $display("   I (Q3.5)   <m> measured   tanh(I)    error");
        for (int code = -128; code <= 96; code += 16) begin
            field = code[7:0];
            x = code / 32.0;
            @(posedge clk);                  // let m settle on new field
            plus = 0;
            for (int k = 0; k < SAMPLES; k++) begin
                @(posedge clk); #1;
                plus += m;
            end
            avg   = (2.0 * plus - SAMPLES) / SAMPLES;
            ideal = (2.0 / (1.0 + $exp(-2.0 * x))) - 1.0;   // tanh(x)
            $display("  %+7.3f      %+7.4f      %+7.4f   %+7.4f", x, avg, ideal, avg - ideal);
            if (avg - ideal > TOL || ideal - avg > TOL) errors++;
        end
        if (errors == 0) $display("PASS tb_pbit");
        else             $display("FAIL tb_pbit (%0d points out of tolerance)", errors);
        $finish;
    end
endmodule
