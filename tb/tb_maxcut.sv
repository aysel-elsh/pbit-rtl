// Max-Cut on the Petersen graph with a 10-p-bit network.
//
// Max-Cut: split the nodes into two groups so that as many edges as possible
// cross between them. Give every edge an antiferromagnetic coupling J = -1
// (neighbours want opposite signs). Then the Ising energy is
//     E(m) = sum_edges m_i m_j = |edges| - 2 * cut(m)
// so the lowest-energy states are exactly the maximum cuts, and raising beta
// (lowering the temperature) makes the sampler spend more time on them.
//
// The Petersen graph (10 nodes, 15 edges, every node degree 3) is not
// bipartite, so not every edge can be cut. Its maximum cut is 12, reached by
// 10 of the 1024 states. A random split cuts 7.5 edges on average.
//
// Tests (beta swept 0.25 -> 0.5 -> 1.0 -> 2.0, 20,000 sweeps each):
//   1. the average cut rises with every step in beta
//   2. at beta = 1.0 every one of the 10 optimal states is visited
//      (the sampler moves between optima instead of getting stuck)
//   3. at beta = 2.0 the network sits on a maximum cut most of the time
`timescale 1ns/1ps
module tb_maxcut;
    localparam int N      = 10;
    localparam int NE     = 15;
    localparam int MAXCUT = 12;
    localparam int SWEEPS = 20000;

    logic clk = 0, rst_n = 0, run = 0;
    logic cfg_we = 0;
    logic [$clog2(N*N+N)-1:0] cfg_addr = 0;
    logic signed [7:0] cfg_data = 0;
    logic [7:0] beta = 8'd16;
    logic [N-1:0] clamp_en = 0, clamp_val = 0;
    logic [N-1:0] m;
    logic sweep_done;

    pbit_network #(.N(N)) dut (.*);
    always #5 clk = ~clk;

    int ea [0:NE-1];
    int eb [0:NE-1];
    int cut_hist [0:NE];
    bit opt_seen [0:(1<<N)-1];
    int errors = 0;

    task automatic wr(input int addr, input int val);
        @(negedge clk); cfg_we = 1; cfg_addr = addr[$bits(cfg_addr)-1:0]; cfg_data = val[7:0];
        @(negedge clk); cfg_we = 0;
    endtask

    function automatic int cut_of(input logic [N-1:0] s);
        int c = 0;
        for (int e = 0; e < NE; e++) if (s[ea[e]] != s[eb[e]]) c++;
        return c;
    endfunction

    task automatic sample(input int sweeps);
        int c;
        for (int k = 0; k <= NE; k++) cut_hist[k] = 0;
        for (int k = 0; k < (1<<N); k++) opt_seen[k] = 0;
        run = 1;
        repeat (50) @(posedge sweep_done);          // burn-in
        for (int k = 0; k < sweeps; k++) begin
            @(posedge sweep_done); #1;
            c = cut_of(m);
            cut_hist[c]++;
            if (c == MAXCUT) opt_seen[m] = 1;
        end
        run = 0;
    endtask

    real mean_cut [0:3];
    real frac_opt [0:3];
    int  n_opt    [0:3];
    int  betas    [0:3];

    initial begin
        // Petersen graph: outer 5-cycle, 5 spokes, inner pentagram.
        for (int i = 0; i < 5; i++) begin
            ea[i]      = i;     eb[i]      = (i + 1) % 5;
            ea[5 + i]  = i;     eb[5 + i]  = i + 5;
            ea[10 + i] = 5 + i; eb[10 + i] = 5 + (i + 2) % 5;
        end

        repeat (2) @(posedge clk);
        rst_n = 1;
        for (int e = 0; e < NE; e++) begin
            wr(ea[e]*N + eb[e], -1);
            wr(eb[e]*N + ea[e], -1);
        end

        betas = '{4, 8, 16, 32};                    // Q4.4: 0.25, 0.5, 1.0, 2.0
        $display("Max-Cut on the Petersen graph (max cut = %0d of %0d edges, random split = 7.5)",
                 MAXCUT, NE);
        $display("   beta   mean cut   at max cut   optimal states seen");
        for (int b = 0; b < 4; b++) begin
            beta = betas[b][7:0];
            sample(SWEEPS);
            mean_cut[b] = 0;
            for (int k = 0; k <= NE; k++) mean_cut[b] += k * cut_hist[k];
            mean_cut[b] /= SWEEPS;
            frac_opt[b] = $itor(cut_hist[MAXCUT]) / SWEEPS;
            n_opt[b] = 0;
            for (int k = 0; k < (1<<N); k++) n_opt[b] += opt_seen[k];
            $display("   %4.2f   %8.2f   %10.3f   %0d / 10",
                     betas[b] / 16.0, mean_cut[b], frac_opt[b], n_opt[b]);
            for (int k = MAXCUT + 1; k <= NE; k++)
                if (cut_hist[k] != 0) begin errors++; $display("FAIL: cut %0d is above the maximum", k); end
            if (b > 0 && mean_cut[b] <= mean_cut[b-1]) begin
                errors++; $display("FAIL: mean cut did not rise with beta");
            end
        end

        $display("\n   cut histogram at beta = 2.0:");
        for (int k = 8; k <= MAXCUT; k++)
            $display("     %2d  %0.3f", k, $itor(cut_hist[k]) / SWEEPS);

        if (mean_cut[0] < 8.0)    begin errors++; $display("FAIL: beta 0.25 no better than random"); end
        if (n_opt[2] != 10)       begin errors++; $display("FAIL: not every optimum visited at beta 1.0"); end
        if (frac_opt[3] < 0.80)   begin errors++; $display("FAIL: under 80%% of sweeps at max cut at beta 2.0"); end
        if (mean_cut[3] < 11.6)   begin errors++; $display("FAIL: mean cut at beta 2.0 below 11.6"); end

        $display("");
        if (errors == 0) $display("PASS tb_maxcut");
        else             $display("FAIL tb_maxcut (%0d errors)", errors);
        $finish;
    end
endmodule
