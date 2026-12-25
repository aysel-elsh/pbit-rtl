// Invertible 2x2-bit multiplier on a 12-p-bit network: multiply forwards, factor backwards.
//
//   inputs  a = {a1,a0}, b = {b1,b0}    product p = {p3,p2,p1,p0} = a * b
//
// Built by adding the energy functions of six gates that share p-bits:
//   p0 = a0 AND b0,  y = a1 AND b0,  z = a0 AND b1,  w = a1 AND b1
//   half adder (y, z) -> sum p1, carry c1
//   half adder (w, c1) -> sum p2, carry p3
//
// Gate weights (bipolar, E = -(sum J m m + sum h m)), found by integer linear
// programming so that the valid truth-table rows are exactly the ground states:
//   AND (x, y -> o):    J_xy = -1, J_xo = J_yo = +2,           h = (+1, +1, -2)   gap 4
//   HA  (x, y -> s, c): J_xy = -2, J_xs = J_ys = +2, J_xc = J_yc = +4, J_sc = -4,
//                       h = (+2, +2, -2, -4)                                       gap 4
// The AND weights are the same as in tb_and_gate. The half adder needs no hidden
// p-bit. Its weights are doubled from the smallest solution (gap 2) so that
// breaking an adder costs as much as breaking an AND gate; with gap 2, clamping
// p = 4 leaves 11 wrong answers only 2 energy units above the right one, all
// of them local minima, and the network finds 2 x 2 only about a third of the time.
//
// Every one of the 4,096 states is checked: the 16 ground states are exactly
// the 16 correct multiplications.
//
// Every run anneals with rtl/beta_schedule.sv: beta 0.125 -> 2.0 in 16 steps of
// 16 sweeps (256 sweeps), then the free p-bits are read. Sampling at a fixed
// beta instead gets stuck: some wrong states are local minima whose way out
// needs several p-bits to flip together, and at beta 2.0 a network started at
// random sits in one for hundreds of sweeps.
//
// Tests:
//   1. exhaustive: the ground states are the 16 rows of the multiplication table
//   2. forwards: clamp a and b and anneal; the product p at the end is right in
//      at least 85% of anneals on average, and at least 60% for every input
//      (multiplying is the harder direction here: see the README)
//   3. backwards: clamp p and anneal; score the factors at the end of each anneal
//        p = 3, 6, 9: correct factors in at least 95% of anneals
//        p = 3, 6:    both orders (1x3 and 3x1, 2x3 and 3x2) each over 30%
//        p = 4:       2 x 2 in at least 80% of anneals (the hardest case:
//                     one answer against 17 states one gate-violation away)
`timescale 1ns/1ps
module tb_multiplier;
    localparam int N = 12;
    localparam int A0 = 0, A1 = 1, B0 = 2, B1 = 3, P0 = 4, Y = 5, Z = 6, W = 7,
                   P1 = 8, C1 = 9, P2 = 10, P3 = 11;
    localparam int ANNEALS = 200;
    localparam int FWD_ANNEALS = 50;

    logic clk = 0, rst_n = 0, run = 0;
    logic cfg_we = 0;
    logic [$clog2(N*N+N)-1:0] cfg_addr = 0;
    logic signed [7:0] cfg_data = 0;
    logic [N-1:0] clamp_en = 0, clamp_val = 0;
    logic [N-1:0] m;
    logic sweep_done;

    logic       use_sched = 0, sched_en = 0;
    logic [7:0] tb_beta = 8'd32;      // 2.0
    logic [7:0] sched_beta, beta;
    logic       anneal_done;
    assign beta = use_sched ? sched_beta : tb_beta;

    pbit_network #(.N(N)) dut (
        .clk, .rst_n, .run, .cfg_we, .cfg_addr, .cfg_data,
        .beta, .clamp_en, .clamp_val, .m, .sweep_done
    );

    beta_schedule u_sched (
        .clk, .rst_n, .en(sched_en), .sweep_done,
        .beta_start(8'd2), .beta_end(8'd32), .beta_step(8'd2),
        .sweeps_per_step(16'd16),
        .beta(sched_beta), .anneal_done
    );

    always #5 clk = ~clk;

    // ---------------- build the energy function ----------------
    int Jm [0:N-1][0:N-1];
    int hm [0:N-1];

    task automatic couple(input int i, input int j, input int w);
        Jm[i][j] += w; Jm[j][i] += w;
    endtask

    task automatic add_and(input int x, input int y, input int o);
        couple(x, y, -1); couple(x, o, 2); couple(y, o, 2);
        hm[x] += 1; hm[y] += 1; hm[o] -= 2;
    endtask

    task automatic add_ha(input int x, input int y, input int s, input int c);
        couple(x, y, -2); couple(x, s, 2); couple(y, s, 2);
        couple(x, c, 4);  couple(y, c, 4); couple(s, c, -4);
        hm[x] += 2; hm[y] += 2; hm[s] -= 2; hm[c] -= 4;
    endtask

    function automatic int energy(input logic [N-1:0] s);
        int e = 0;
        for (int i = 0; i < N; i++) begin
            e -= hm[i] * (s[i] ? 1 : -1);
            for (int j = i + 1; j < N; j++)
                e -= Jm[i][j] * ((s[i] == s[j]) ? 1 : -1);
        end
        return e;
    endfunction

    function automatic int a_of(input logic [N-1:0] s); return {s[A1], s[A0]}; endfunction
    function automatic int b_of(input logic [N-1:0] s); return {s[B1], s[B0]}; endfunction
    function automatic int p_of(input logic [N-1:0] s); return {s[P3], s[P2], s[P1], s[P0]}; endfunction

    task automatic wr(input int addr, input int val);
        @(negedge clk); cfg_we = 1; cfg_addr = addr[$bits(cfg_addr)-1:0]; cfg_data = val[7:0];
        @(negedge clk); cfg_we = 0;
    endtask

    task automatic clamp_product(input int p);
        clamp_en = '0; clamp_val = '0;
        clamp_en[P0] = 1; clamp_en[P1] = 1; clamp_en[P2] = 1; clamp_en[P3] = 1;
        clamp_val[P0] = p[0]; clamp_val[P1] = p[1]; clamp_val[P2] = p[2]; clamp_val[P3] = p[3];
    endtask

    int errors = 0;
    int e_min, n_min, n_min_correct;
    int fwd_worst_pct, fwd_total;
    int hits [0:3][0:3];

    initial begin
        for (int i = 0; i < N; i++) begin
            hm[i] = 0;
            for (int j = 0; j < N; j++) Jm[i][j] = 0;
        end
        add_and(A0, B0, P0);
        add_and(A1, B0, Y);
        add_and(A0, B1, Z);
        add_and(A1, B1, W);
        add_ha(Y, Z, P1, C1);
        add_ha(W, C1, P2, P3);

        // ---------------- 1. exhaustive ground-state check ----------------
        e_min = 1 << 30;
        for (int s = 0; s < (1 << N); s++) if (energy(s) < e_min) e_min = energy(s);
        n_min = 0; n_min_correct = 0;
        for (int s = 0; s < (1 << N); s++) if (energy(s) == e_min) begin
            n_min++;
            if (p_of(s) == a_of(s) * b_of(s)) n_min_correct++;
        end
        $display("Ground states: %0d, correct multiplications: %0d (energy %0d)", n_min, n_min_correct, e_min);
        if (n_min != 16 || n_min_correct != 16) begin errors++; $display("FAIL: ground states are not the multiplication table"); end

        repeat (2) @(posedge clk);
        rst_n = 1;
        for (int i = 0; i < N; i++) begin
            for (int j = 0; j < N; j++) if (i != j && Jm[i][j] != 0) wr(i*N + j, Jm[i][j]);
            if (hm[i] != 0) wr(N*N + i, hm[i]);
        end

        // ---------------- 2. forwards: multiply ----------------
        // Same method as backwards: clamp, anneal, read the free p-bits at the end.
        $display("\nForwards (clamp a and b, anneal 256 sweeps, %0d anneals per input): fraction with p = a*b", FWD_ANNEALS);
        fwd_worst_pct = 100; fwd_total = 0;
        use_sched = 1;
        run = 1;
        for (int a = 0; a < 4; a++) begin
            for (int b = 0; b < 4; b++) begin
                int good;
                good = 0;   // static variable: reset it every pass
                clamp_en = '0; clamp_val = '0;
                clamp_en[A0] = 1; clamp_en[A1] = 1; clamp_en[B0] = 1; clamp_en[B1] = 1;
                clamp_val[A0] = a[0]; clamp_val[A1] = a[1]; clamp_val[B0] = b[0]; clamp_val[B1] = b[1];
                @(negedge clk); sched_en = 0;
                @(negedge clk); sched_en = 1;            // fresh anneal with the new clamp
                for (int k = 0; k < FWD_ANNEALS; k++) begin
                    @(posedge anneal_done); #1;
                    if (p_of(m) == a * b) good++;
                end
                fwd_total += good;
                $write(" %0dx%0d:%3d%%", a, b, good * 100 / FWD_ANNEALS);
                if (good * 100 / FWD_ANNEALS < fwd_worst_pct) fwd_worst_pct = good * 100 / FWD_ANNEALS;
            end
            $display("");
        end
        run = 0;
        $display("   mean %0.3f, worst input %0d%%", $itor(fwd_total) / (16 * FWD_ANNEALS), fwd_worst_pct);
        if (fwd_total * 100 < 85 * 16 * FWD_ANNEALS) begin errors++; $display("FAIL: forward products right in under 85%% of anneals"); end
        if (fwd_worst_pct < 60) begin errors++; $display("FAIL: a forward product was right in under 60%% of anneals"); end

        // ---------------- 3. backwards: factor by annealing ----------------
        $display("\nBackwards (clamp p, anneal 256 sweeps, %0d anneals each):", ANNEALS);
        run = 1;
        for (int k = 0; k < 4; k++) begin
            int good, p;
            p = (k == 0) ? 3 : (k == 1) ? 4 : (k == 2) ? 6 : 9;
            clamp_product(p);
            @(negedge clk); sched_en = 0;
            @(negedge clk); sched_en = 1;                // fresh anneal with the new clamp
            for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) hits[i][j] = 0;
            for (int t = 0; t < ANNEALS; t++) begin
                @(posedge anneal_done); #1;
                hits[a_of(m)][b_of(m)]++;
            end
            good = 0;
            for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) if (i * j == p) good += hits[i][j];
            $write("   p = %0d: correct %5.3f  (", p, $itor(good) / ANNEALS);
            for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) if (i * j == p) $write(" %0dx%0d %0d", i, j, hits[i][j]);
            $display(" )");
            if ((p == 3 || p == 6 || p == 9) && good < ANNEALS * 95 / 100) begin
                errors++; $display("FAIL: p = %0d factored in under 95%% of anneals", p);
            end
            if (p == 4 && good < ANNEALS * 80 / 100) begin
                errors++; $display("FAIL: p = 4 factored in under 80%% of anneals");
            end
            if (p == 3 && (hits[1][3] < ANNEALS * 30 / 100 || hits[3][1] < ANNEALS * 30 / 100)) begin
                errors++; $display("FAIL: p = 3 did not find both orders");
            end
            if (p == 6 && (hits[2][3] < ANNEALS * 30 / 100 || hits[3][2] < ANNEALS * 30 / 100)) begin
                errors++; $display("FAIL: p = 6 did not find both orders");
            end
        end
        run = 0;

        $display("");
        if (errors == 0) $display("PASS tb_multiplier");
        else             $display("FAIL tb_multiplier (%0d errors)", errors);
        $finish;
    end
endmodule
