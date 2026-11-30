// Invertible AND gate on a 3-p-bit network (A, B -> C = A AND B).
//
// Weights (bipolar, from the p-bit invertible-logic literature):
//     J_AB = -1, J_AC = J_BC = +2,  h_A = h_B = +1, h_C = -2
// The four valid truth-table rows are the lowest-energy states, so at
// high enough beta the network spends most of its time in them.
//
// Tests:
//   1. free run          -> valid AND rows dominate, each appears
//   2. clamp C = 1       -> network infers A = B = 1     (runs gate backwards)
//   3. clamp A=1, B=-1   -> network infers C = -1        (runs gate forwards)
`timescale 1ns/1ps
module tb_and_gate;
    localparam int N = 3;
    localparam int A = 0, B = 1, C = 2;

    logic clk = 0, rst_n = 0, run = 0;
    logic cfg_we = 0;
    logic [$clog2(N*N+N)-1:0] cfg_addr = 0;
    logic signed [7:0] cfg_data = 0;
    logic [7:0] beta = 8'd16;              // 1.0 in Q4.4
    logic [N-1:0] clamp_en = 0, clamp_val = 0;
    logic [N-1:0] m;
    logic sweep_done;

    pbit_network #(.N(N)) dut (.*);
    always #5 clk = ~clk;

    int hist [0:7];
    int errors = 0;

    task automatic wr(input int addr, input int val);
        @(negedge clk); cfg_we = 1; cfg_addr = addr[$bits(cfg_addr)-1:0]; cfg_data = val[7:0];
        @(negedge clk); cfg_we = 0;
    endtask

    task automatic set_J(input int i, input int j, input int val);
        wr(i*N + j, val); wr(j*N + i, val);
    endtask

    task automatic sample(input int sweeps);
        for (int s = 0; s < 8; s++) hist[s] = 0;
        run = 1;
        repeat (50) @(posedge sweep_done);          // burn-in
        for (int k = 0; k < sweeps; k++) begin
            @(posedge sweep_done); #1;
            hist[m]++;
        end
        run = 0;
    endtask

    function automatic string pm(input logic b); return b ? "+1" : "-1"; endfunction

    task automatic show(input string title, input int sweeps);
        $display("\n%s", title);
        $display("    A   B   C    fraction");
        for (int s = 0; s < 8; s++)
            $display("   %s  %s  %s    %0.3f %s", pm(s[A]), pm(s[B]), pm(s[C]),
                     $itor(hist[s]) / sweeps, (s[C] == (s[A] & s[B])) ? "valid" : "");
    endtask

    localparam int SWEEPS = 20000;
    int valid;

    initial begin
        repeat (2) @(posedge clk);
        rst_n = 1;
        set_J(A, B, -1);
        set_J(A, C,  2);
        set_J(B, C,  2);
        wr(N*N + A,  1);
        wr(N*N + B,  1);
        wr(N*N + C, -2);

        // 1. free run
        sample(SWEEPS);
        show("Free run (beta = 1.0): should sit in the 4 valid AND rows", SWEEPS);
        valid = 0;
        for (int s = 0; s < 8; s++) if (s[C] == (s[A] & s[B])) begin
            valid += hist[s];
            if (hist[s] < SWEEPS / 10) begin errors++; $display("FAIL: valid row %0d under-sampled", s); end
        end
        $display("   valid-row fraction = %0.3f", $itor(valid) / SWEEPS);
        if (valid < SWEEPS * 9 / 10) begin errors++; $display("FAIL: valid fraction < 0.90"); end

        // 2. clamp output C = +1 -> expect A = B = +1
        clamp_en = 3'b100; clamp_val = 3'b100;
        sample(SWEEPS);
        show("Clamp C = +1 (run backwards): expect A = B = +1", SWEEPS);
        if (hist[3'b111] < SWEEPS * 9 / 10) begin errors++; $display("FAIL: did not infer A=B=1"); end

        // 3. clamp A = +1, B = -1 -> expect C = -1
        clamp_en = 3'b011; clamp_val = 3'b001;
        sample(SWEEPS);
        show("Clamp A = +1, B = -1 (run forwards): expect C = -1", SWEEPS);
        if (hist[3'b001] < SWEEPS * 9 / 10) begin errors++; $display("FAIL: did not infer C=-1"); end

        $display("");
        if (errors == 0) $display("PASS tb_and_gate");
        else             $display("FAIL tb_and_gate (%0d errors)", errors);
        $finish;
    end
endmodule
