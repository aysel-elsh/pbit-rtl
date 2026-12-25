# pbit-rtl

[![ci](https://github.com/aysel-elsh/pbit-rtl/actions/workflows/ci.yml/badge.svg)](https://github.com/aysel-elsh/pbit-rtl/actions/workflows/ci.yml)

Synthesizable **SystemVerilog p-bits** (probabilistic bits) and a coupled p-bit network that samples a Boltzmann distribution in hardware. Includes self-checking testbenches, Verilator lint, Yosys synthesis, and CI.

The demo: a 3-p-bit network wired as an **invertible AND gate**. It computes `C = A AND B` forwards, and when you clamp the output it runs *backwards* and infers the inputs.

## Why p-bits

A p-bit is a bit that flips randomly, biased by its input:

```
m = sgn( tanh(I) - r ),   r ~ Uniform(-1, 1)      =>   E[m] = tanh(I)
```

Wire many together with weights `J` and biases `h` and the network naturally spends most of its time in low-energy states of

```
E(m) = -( sum_{i<j} J_ij m_i m_j  +  sum_i h_i m_i )
```

That makes it a native sampler for Ising / Boltzmann-machine problems (optimization, probabilistic inference, generative models) using a comparator, a small LUT and an RNG instead of floating-point matrix math. This repo is the RTL side of my low-power AI hardware research at the FAU AI Sandbox; [pbit-energy-bench](https://github.com/aysel-elsh/pbit-energy-bench) is the software/energy-measurement side.

## Architecture

```
            config port (J, h)            beta (Q4.4)
                   |                          |
   m[N-1:0] --> [ local field  I_idx = beta*(h_idx + sum_j J_idx,j m_j) ] --saturate--> Q3.5
                                                                                     |
                                                                              [ tanh LUT ] -> Q1.15
                                                                                     |
   lfsr32 (xorshift) -- upper 16 bits ------------------------------------> [  t > r ? ]
                                                                                     |
                                     clamp_en / clamp_val ---> [ mux ] ---> m[idx] (registered)
   idx: round-robin counter (sequential Gibbs update, one p-bit per cycle)
```

| Module | What it does |
|---|---|
| `rtl/lfsr32.sv` | 32-bit xorshift RNG, full period, can't lock up at zero |
| `rtl/tanh_lut.sv` | 256-entry tanh table, Q3.5 in, Q1.15 out (generated at build time by `scripts/gen_tanh_lut.py`) |
| `rtl/pbit.sv` | Standalone p-bit cell |
| `rtl/pbit_network.sv` | N coupled p-bits: config registers, local-field accumulator with saturation, shared tanh + comparator, clamping, sweep-done pulse |
| `rtl/beta_schedule.sv` | On-chip annealing: ramps `beta` from a start to an end value, a set number of sweeps per step, then restarts hot. No host in the loop |

**Design choices**
- **Sequential (Gibbs) update.** Coupled p-bits that flip on the same cycle stop sampling the right distribution. Updating one per cycle keeps it correct and lets every p-bit share one LUT, one comparator and one RNG. A graph-colored parallel update is the next step for speed.
- **Fixed point everywhere.** Weights/biases are signed 8-bit integers, `beta` is Q4.4, the field is saturated to Q3.5, `tanh` is Q1.15. No multipliers per p-bit except the single `beta` scale.
- **Clamping** turns the sampler into an inference engine: fix any subset of bits and the rest settle on consistent values.

## Results (Icarus Verilog simulation)

**Single p-bit, 20,000 samples per point** — measured `<m>` tracks `tanh(I)` within 0.011 everywhere:

| I | -2.0 | -1.0 | -0.5 | 0.0 | +0.5 | +1.0 | +2.0 |
|---|---|---|---|---|---|---|---|
| measured `<m>` | -0.960 | -0.766 | -0.470 | -0.006 | +0.472 | +0.761 | +0.964 |
| tanh(I) | -0.964 | -0.762 | -0.462 | 0.000 | +0.462 | +0.762 | +0.964 |

**Invertible AND gate** (`J_AB=-1, J_AC=J_BC=+2, h_A=h_B=+1, h_C=-2`, beta = 1.0, 20,000 sweeps)

| Mode | Result |
|---|---|
| Free run | 98.7% of time in the 4 valid truth-table rows (each ~25%) |
| Clamp C = +1 (backwards) | infers A = B = +1 in **96.3%** of sweeps |
| Clamp A = +1, B = -1 (forwards) | infers C = -1 in **98.1%** of sweeps |

**Max-Cut on the Petersen graph** (10 p-bits, 15 edges, every edge `J = -1`, 20,000 sweeps per beta)

With antiferromagnetic couplings the Ising energy is `E = |edges| - 2 * cut`, so the ground states are exactly the maximum cuts. The Petersen graph isn't bipartite: the best split cuts 12 of its 15 edges (10 of the 1,024 states do it), and a random split cuts 7.5.

| beta | 0.25 | 0.5 | 1.0 | 2.0 |
|---|---|---|---|---|
| mean cut | 9.25 | 10.40 | 11.34 | 11.89 |
| sweeps on a max cut | 5.8% | 16.8% | 48.2% | **89.8%** |
| optimal states visited | 10 / 10 | 10 / 10 | 10 / 10 | 10 / 10 |

Turning beta up is the hardware version of annealing: the same weights, a colder sampler, more time on the best answers. It keeps moving between all 10 optima instead of locking into one.

**On-chip annealing** (`rtl/beta_schedule.sv`, 16-p-bit spin glass, 1,000 trials of 32 sweeps each)

The test problem couples every pair of 16 spins with a random `J = +1` or `-1` (seeded, from `scripts/gen_sk16.py`). The couplings contradict each other, so the landscape is full of local minima. The exact ground state (E = -44, 2 states) comes from brute force over all 65,536 states.

| 32 sweeps of | ended on the ground state | mean final energy |
|---|---|---|
| anneal: beta 0.25 → 4.0 in 16 steps, run by the hardware schedule | **91.9%** | -43.38 |
| quench: one random sweep, then 31 sweeps at beta 4.0 | 64.0% | -40.91 |

Same hardware, same number of sweeps: warming up slowly finds the best answer far more often than jumping straight to a cold sampler, which freezes into whichever local minimum is nearby. On the easier Petersen Max-Cut problem both reach the optimum about 99.9% of the time, which is why the test uses a spin glass.

**Invertible 2x2-bit multiplier** (`tb/tb_multiplier.sv`, 12 p-bits: 4 AND gates + 2 half adders)

The network is built by adding up the energy of each gate. Clamp the inputs and it multiplies; clamp the product and it **factors**. Gate weights come from integer linear programming, so that a gate's valid truth-table rows are exactly its ground states (AND: the same weights as above, energy gap 4; half adder: no hidden p-bit, weights doubled to a gap of 4). A check of all 4,096 states confirms that the 16 ground states are exactly the 16 rows of the multiplication table.

Each run anneals with `beta_schedule` (beta 0.125 → 2.0, 256 sweeps), then reads the free p-bits:

| Clamp | Result |
|---|---|
| p = 3 | 1 × 3 or 3 × 1 in **100%** of 200 anneals (97 / 103) |
| p = 6 | 2 × 3 or 3 × 2 in **99.5%** (103 / 96) |
| p = 9 | 3 × 3 in **99.5%** |
| p = 4 | 2 × 2 in **93.0%** (the hardest case: one answer against 17 states one broken gate away) |
| a, b (all 16 inputs) | correct product in **93.0%** of anneals on average, 84% for the worst input |

Two things this showed:
- **The half adder's weight matters.** With the smallest weights (gap 2), clamping p = 4 leaves 11 wrong answers only 2 energy units above the right one. All 11 are local minima, and the network found 2 × 2 only about a third of the time. Doubling the adder weights fixed factoring.
- **Multiplying is the harder direction.** At beta 2.0 the right product holds 99.7% of the Boltzmann weight, but a network started at random and run at that fixed beta is right only about 65% of the time after 400 sweeps, even in exact floating-point math. It gets stuck in wrong states that need several p-bits to flip together. Annealing brings it to 93%. Stronger adders help factoring but hurt multiplying, so this is a trade-off, not a bug. Parallel tempering or hidden p-bits are the usual fixes.

**RNG:** mean of the signed output 0.0003 (ideal 0), chi-squared 11.2 over 16 bins (critical value at p = 0.001 is 37.7).

**Synthesis (Yosys, generic gates, N = 3):** 1,696 cells including 134 flip-flops.

## Run it

```bash
sudo apt-get install iverilog verilator yosys
make lint     # Verilator -Wall, zero warnings
make test     # all self-checking testbenches, prints PASS/FAIL
make synth    # gate count in build/synth_stats.txt
```

## Roadmap

- [ ] Graph-colored parallel update (all p-bits of one color flip per cycle)
- [ ] Per-p-bit RNG lanes and an RNG-quality study (LFSR vs xorshift vs ring oscillators)
- [ ] FPGA bring-up with a UART config/readout interface
- [x] Max-Cut demo (Petersen graph, `tb/tb_maxcut.sv`)
- [x] Invertible 2x2-bit multiplier with a 4-bit product (`tb/tb_multiplier.sv`)
- [ ] 3x3-bit multiplier, plus parallel tempering for the forward-direction traps
- [x] On-chip beta schedule (`rtl/beta_schedule.sv`, `tb/tb_anneal.sv`)
- [ ] Waveform screenshots and a timing report

## References

- K. Y. Camsari, R. Faria, B. M. Sutton, S. Datta, "Stochastic p-bits for invertible logic," *Physical Review X* 7, 031014 (2017).
- G. Marsaglia, "Xorshift RNGs," *Journal of Statistical Software* 8(14) (2003).

MIT licensed. Issues and PRs welcome.
