`timescale 1ns/1ps
// Probabilistic bit (p-bit).
//
//   m = sgn( tanh(I) - r ),   r ~ Uniform(-1, 1)
//
// so that  E[m] = tanh(I).  I is the input field in signed Q3.5,
// r is a 16-bit random word interpreted as signed Q1.15.
// Output m is a single bit: 1 means +1, 0 means -1.
module pbit (
    input  logic              clk,
    input  logic              rst_n,
    input  logic              en,
    input  logic signed [7:0] field,  // Q3.5
    input  logic       [15:0] rnd,    // uniform random bits
    output logic              m
);
    logic signed [15:0] t;

    tanh_lut u_lut (.x(field), .y(t));

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)  m <= 1'b0;
        else if (en) m <= (t > $signed(rnd));
    end
endmodule
