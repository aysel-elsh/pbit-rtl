`timescale 1ns/1ps
// Network of N coupled p-bits (a hardware Boltzmann machine / Ising sampler).
//
// Local field for p-bit i:
//     I_i = beta * ( h_i + sum_{j != i} J_ij * m_j ),   m_j in {-1, +1}
//
// Update schedule: sequential (Gibbs) -- one p-bit per cycle, round-robin.
// Coupled p-bits must not flip at the same time or the chain stops sampling
// the right distribution; sequential update avoids that with a single RNG.
//
// Clamping: any p-bit can be held at a fixed value. With the AND-gate weights
// from the testbench, clamping the output to 1 makes the network "run the gate
// backwards" and settle on A = B = 1 (invertible logic).
//
// Config port (synchronous write):
//     addr 0 .. N*N-1     : J[i][j] at addr i*N + j   (signed integer)
//     addr N*N .. N*N+N-1 : h[i]                      (signed integer)
module pbit_network #(
    parameter int N = 3,
    parameter logic [31:0] SEED = 32'h2545_F491
) (
    input  logic                         clk,
    input  logic                         rst_n,
    input  logic                         run,

    input  logic                         cfg_we,
    input  logic [$clog2(N*N+N)-1:0]     cfg_addr,
    input  logic signed [7:0]            cfg_data,

    input  logic [7:0]                   beta,        // unsigned Q4.4 (16 = 1.0)
    input  logic [N-1:0]                 clamp_en,
    input  logic [N-1:0]                 clamp_val,   // 1 = +1, 0 = -1

    output logic [N-1:0]                 m,
    output logic                         sweep_done   // pulses after every p-bit updated once
);
    localparam int IW = (N > 1) ? $clog2(N) : 1;
    localparam int AW = $clog2(N*N+N);
    localparam logic [AW-1:0] H_BASE = AW'(N*N);   // first h address
    localparam logic [IW-1:0] LAST   = IW'(N-1);   // last p-bit index

    logic signed [7:0] J [0:N*N-1];
    logic signed [7:0] h [0:N-1];

    logic [IW-1:0] idx;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0]   rnd;   // only the upper 16 bits feed the comparator
    /* verilator lint_on UNUSEDSIGNAL */

    lfsr32 #(.SEED(SEED)) u_rng (.clk(clk), .rst_n(rst_n), .en(run), .q(rnd));

    // ---------------- config registers ----------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int k = 0; k < N*N; k++) J[k] <= '0;
            for (int k = 0; k < N;   k++) h[k] <= '0;
        end else if (cfg_we) begin
            if (cfg_addr < H_BASE) J[cfg_addr]          <= cfg_data;
            else                   h[IW'(cfg_addr - H_BASE)] <= cfg_data;
        end
    end

    // ---------------- local field for p-bit idx ----------------
    logic signed [15:0] acc;
    logic signed [23:0] scaled;   // acc * beta  (Q.4)
    logic signed [23:0] q35;      // in Q.5
    logic signed [7:0]  field;
    logic signed [7:0]  w;

    always_comb begin
        acc = {{8{h[idx][7]}}, h[idx]};                 // sign-extend
        for (int j = 0; j < N; j++) begin
            w = J[idx*N + j];
            if (j[IW-1:0] != idx) begin
                if (m[j]) acc = acc + {{8{w[7]}}, w};
                else      acc = acc - {{8{w[7]}}, w};
            end
        end
        scaled = {{8{acc[15]}}, acc} * $signed({16'd0, beta});
        q35    = scaled <<< 1;                       // Q.4 -> Q.5
        if      (q35 >  24'sd127) field = 8'sd127;   // saturate to Q3.5 range
        else if (q35 < -24'sd128) field = -8'sd128;
        else                      field = q35[7:0];
    end

    // ---------------- p-bit update (shared tanh + comparator) ----------------
    logic signed [15:0] t;
    tanh_lut u_lut (.x(field), .y(t));

    logic new_m;
    assign new_m = clamp_en[idx] ? clamp_val[idx] : (t > $signed(rnd[31:16]));

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            m          <= '0;
            idx        <= '0;
            sweep_done <= 1'b0;
        end else if (run) begin
            m[idx]     <= new_m;
            sweep_done <= (idx == LAST);
            idx        <= (idx == LAST) ? '0 : idx + 1'b1;
        end else begin
            sweep_done <= 1'b0;
        end
    end
endmodule
