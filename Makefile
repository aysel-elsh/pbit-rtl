RTL   := rtl/tanh_lut.sv rtl/lfsr32.sv rtl/pbit.sv rtl/pbit_network.sv rtl/beta_schedule.sv
TESTS := tb_lfsr32 tb_pbit tb_and_gate tb_maxcut tb_anneal tb_multiplier
BUILD := build

.PHONY: all lint test synth clean $(TESTS)

all: lint test synth

# tanh LUT is generated, not committed
rtl/tanh_lut.sv: scripts/gen_tanh_lut.py
	python3 scripts/gen_tanh_lut.py

lint: rtl/tanh_lut.sv
	verilator --lint-only -Wall -Wno-DECLFILENAME -Irtl --top-module pbit_network $(RTL)
	verilator --lint-only -Wall -Wno-DECLFILENAME -Irtl --top-module pbit $(RTL)
	verilator --lint-only -Wall -Wno-DECLFILENAME -Irtl --top-module beta_schedule $(RTL)
	@echo "lint clean"

$(BUILD):
	mkdir -p $(BUILD)

# the spin-glass instance for tb_anneal is generated too
tb/sk16.svh: scripts/gen_sk16.py
	python3 scripts/gen_sk16.py

$(TESTS): rtl/tanh_lut.sv tb/sk16.svh | $(BUILD)
	iverilog -g2012 -Wall -Itb -o $(BUILD)/$@.vvp $(RTL) tb/$@.sv
	vvp -n $(BUILD)/$@.vvp | tee $(BUILD)/$@.log
	@grep -q "^PASS $@" $(BUILD)/$@.log

test: $(TESTS)
	@echo "all tests passed"

synth: rtl/tanh_lut.sv | $(BUILD)
	yosys -q -s synth/synth.ys
	@echo "see build/synth_stats.txt"

clean:
	rm -rf $(BUILD) rtl/tanh_lut.sv tb/sk16.svh
