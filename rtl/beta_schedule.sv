`timescale 1ns/1ps
// On-chip annealing schedule for pbit_network: steps beta from beta_start up
// to beta_end without the host touching it.
//
// beta is the network's inverse temperature (unsigned Q4.4, 16 = 1.0). A low
// beta lets the p-bits wander freely; a high beta makes them settle into
// low-energy states. Raising it slowly (simulated annealing) finds good
// answers more reliably than jumping straight to a high beta.
//
// Schedule (linear):
//     beta = beta_start, held for sweeps_per_step sweeps
//     beta += beta_step (saturating at beta_end), held for sweeps_per_step sweeps
//     ...
//     beta = beta_end, held for sweeps_per_step sweeps -> anneal_done pulses
// then beta drops back to beta_start and the next anneal begins. Dropping
// back to a hot beta re-randomises the network, so back-to-back anneals act
// as independent restarts.
//
// Hook sweep_done to pbit_network's sweep_done and beta to its beta input.
// While en is low the schedule is held at its start.
//
// Timing: pbit_network's sweep_done is registered, so a new beta takes effect
// one p-bit update into the next sweep (that first update still uses the old
// beta). It is a one-update lag per level, too small to matter for sampling.
module beta_schedule (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        en,
    input  logic        sweep_done,
    input  logic [7:0]  beta_start,
    input  logic [7:0]  beta_end,
    input  logic [7:0]  beta_step,
    input  logic [15:0] sweeps_per_step,   // 0 is treated as 1
    output logic [7:0]  beta,
    output logic        anneal_done        // one-cycle pulse at the end of each anneal
);
    logic [15:0] cnt;
    logic        last_sweep;
    logic        at_end;
    logic [8:0]  next_beta;

    assign last_sweep = (cnt + 16'd1 >= sweeps_per_step);
    assign at_end     = (beta >= beta_end);
    assign next_beta  = {1'b0, beta} + {1'b0, beta_step};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            beta        <= 8'd0;
            cnt         <= '0;
            anneal_done <= 1'b0;
        end else if (!en) begin
            beta        <= beta_start;
            cnt         <= '0;
            anneal_done <= 1'b0;
        end else begin
            anneal_done <= 1'b0;
            if (sweep_done) begin
                if (!last_sweep) begin
                    cnt <= cnt + 16'd1;
                end else begin
                    cnt <= '0;
                    if (at_end) begin
                        anneal_done <= 1'b1;
                        beta        <= beta_start;
                    end else if (next_beta >= {1'b0, beta_end}) begin
                        beta <= beta_end;
                    end else begin
                        beta <= next_beta[7:0];
                    end
                end
            end
        end
    end
endmodule
