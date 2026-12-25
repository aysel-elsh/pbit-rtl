// On-chip annealing (rtl/beta_schedule.sv) on a 16-p-bit spin glass.
//
// The problem (tb/sk16.svh, made by scripts/gen_sk16.py): every pair of the 16
// spins has a random coupling J = +1 or -1, so no state satisfies them all and
// the landscape is full of local minima. The exact ground state was found by
// brute force over all 2^16 states. Each trial is 32 sweeps long and counts as
// a success if it ends on a ground state.
//
//   anneal : beta ramps 0.25 -> 4.0 in 16 steps of 0.25, 2 sweeps per step,
//            driven entirely by beta_schedule
//   quench : 1 sweep at beta = 0 (fully random start), then 31 sweeps at 4.0
//
// Tests:
//   1. the schedule itself: 16 levels, each held 2 sweeps, never above beta_end,
//      anneal_done once per 32 sweeps, then back to beta_start
//   2. annealing ends on a ground state in at least 75% of trials
//   3. annealing beats quenching by at least 10 percentage points
`timescale 1ns/1ps
module tb_anneal;
    `include "sk16.svh"
    localparam int N      = SK_N;
    localparam int TRIALS = 1000;
    localparam int LEVELS = 16;
    localparam int HOLD   = 2;
    localparam int LEN    = LEVELS * HOLD;   // sweeps per trial

    logic clk = 0, rst_n = 0, run = 0;
    logic cfg_we = 0;
    logic [$clog2(N*N+N)-1:0] cfg_addr = 0;
    logic signed [7:0] cfg_data = 0;
    logic [N-1:0] clamp_en = 0, clamp_val = 0;
    logic [N-1:0] m;
    logic sweep_done;

    // beta comes from the schedule (anneal) or from the testbench (quench)
    logic       use_sched = 0;
    logic       sched_en  = 0;
    logic [7:0] tb_beta   = 0;
    logic [7:0] sched_beta, beta;
    logic       anneal_done;
    assign beta = use_sched ? sched_beta : tb_beta;

    pbit_network #(.N(N)) dut (
        .clk, .rst_n, .run, .cfg_we, .cfg_addr, .cfg_data,
        .beta, .clamp_en, .clamp_val, .m, .sweep_done
    );

    beta_schedule u_sched (
        .clk, .rst_n, .en(sched_en), .sweep_done,
        .beta_start(8'd4), .beta_end(8'd64), .beta_step(8'd4),
        .sweeps_per_step(16'(HOLD)),
        .beta(sched_beta), .anneal_done
    );

    always #5 clk = ~clk;

    int errors = 0;

    task automatic wr(input int addr, input int val);
        @(negedge clk); cfg_we = 1; cfg_addr = addr[$bits(cfg_addr)-1:0]; cfg_data = val[7:0];
        @(negedge clk); cfg_we = 0;
    endtask

    function automatic int energy(input logic [N-1:0] s);
        int e = 0;
        for (int k = 0; k < SK_NPAIR; k++)
            e -= (s[SK_I[k]] == s[SK_J[k]]) ? SK_W[k] : -SK_W[k];
        return e;
    endfunction

    // --- schedule monitor: records the beta used for every sweep ---
    bit         mon_on = 0;
    int         sweeps_seen, bad_beta, sweeps_at_done;
    logic [7:0] seq [0:LEN-1];

    always @(posedge clk) if (mon_on) begin
        if (sweep_done) begin
            // beta at this edge is the value the sweep that just ended ran with
            if (sweeps_seen < LEN) seq[sweeps_seen] = sched_beta;
            if (sched_beta > 8'd64) bad_beta++;
            sweeps_seen++;
        end
    end

    int  anneal_hits = 0, quench_hits = 0;
    real anneal_e = 0, quench_e = 0;
    real anneal_frac, quench_frac;

    initial begin

        sk_init();
        repeat (2) @(posedge clk);
        rst_n = 1;
        for (int k = 0; k < SK_NPAIR; k++) begin
            wr(SK_I[k]*N + SK_J[k], SK_W[k]);
            wr(SK_J[k]*N + SK_I[k], SK_W[k]);
        end

        // ---------------- 1. schedule shape ----------------
        use_sched = 1;
        @(negedge clk); sched_en = 1;       // schedule loads beta_start
        @(negedge clk);
        mon_on = 1; sweeps_seen = 0; bad_beta = 0;
        run = 1;
        @(posedge anneal_done);
        sweeps_at_done = sweeps_seen;
        @(negedge clk);
        mon_on = 0;
        for (int s = 0; s < LEN; s++)
            if (seq[s] != 8'(4 * (s / HOLD + 1))) begin
                errors++;
                $display("FAIL: sweep %0d ran at beta %0d, expected %0d", s, seq[s], 4 * (s / HOLD + 1));
            end
        if (sweeps_at_done != LEN) begin errors++; $display("FAIL: anneal_done after %0d sweeps, expected %0d", sweeps_at_done, LEN); end
        if (bad_beta != 0)         begin errors++; $display("FAIL: beta went above beta_end"); end
        if (sched_beta != 8'd4)    begin errors++; $display("FAIL: beta did not return to beta_start"); end
        $display("Schedule: %0d levels x %0d sweeps, beta 0.25 -> 4.00, anneal_done after %0d sweeps",
                 LEVELS, HOLD, sweeps_at_done);

        // ---------------- 2. annealing trials ----------------
        for (int t = 0; t < TRIALS; t++) begin
            @(posedge anneal_done); #1;
            anneal_e += energy(m);
            if (energy(m) == SK_EMIN) anneal_hits++;
        end
        run = 0; sched_en = 0;

        // ---------------- 3. quench trials ----------------
        use_sched = 0;
        run = 1;
        for (int t = 0; t < TRIALS; t++) begin
            tb_beta = 8'd0;
            @(posedge sweep_done);                   // one fully random sweep
            tb_beta = 8'd64;
            repeat (LEN - 1) @(posedge sweep_done);
            #1;
            quench_e += energy(m);
            if (energy(m) == SK_EMIN) quench_hits++;
        end
        run = 0;

        anneal_frac = $itor(anneal_hits) / TRIALS;
        quench_frac = $itor(quench_hits) / TRIALS;
        $display("\n%0d trials of %0d sweeps each (ground energy %0d, %0d ground states):",
                 TRIALS, LEN, SK_EMIN, SK_NMIN);
        $display("            ended on ground state   mean final energy");
        $display("   anneal   %20.3f   %17.2f", anneal_frac, anneal_e / TRIALS);
        $display("   quench   %20.3f   %17.2f", quench_frac, quench_e / TRIALS);

        if (anneal_frac < 0.75)                begin errors++; $display("FAIL: anneal reached the ground state in under 75%% of trials"); end
        if (anneal_frac < quench_frac + 0.10)  begin errors++; $display("FAIL: anneal not 10 points better than quench"); end

        $display("");
        if (errors == 0) $display("PASS tb_anneal");
        else             $display("FAIL tb_anneal (%0d errors)", errors);
        $finish;
    end
endmodule
