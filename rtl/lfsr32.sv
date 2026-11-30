`timescale 1ns/1ps
// 32-bit xorshift pseudo-random generator (Marsaglia, shifts 13/17/5).
// Full period 2^32 - 1 over non-zero states. One new word per enabled cycle.
module lfsr32 #(
    parameter logic [31:0] SEED = 32'h2545_F491
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        en,
    output logic [31:0] q
);
    logic [31:0] s1, s2, s3;

    always_comb begin
        s1 = q  ^ (q  << 13);
        s2 = s1 ^ (s1 >> 17);
        s3 = s2 ^ (s2 << 5);
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)  q <= (SEED == 32'd0) ? 32'd1 : SEED;  // never lock up in zero state
        else if (en) q <= s3;
    end
endmodule
