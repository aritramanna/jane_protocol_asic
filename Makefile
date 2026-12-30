UVM_SRC ?= ../1800.2-2020.3.2/src
JOBS ?= 6
OBJ ?= build/obj
WAVE_OBJ ?= build/obj_wave
WAVE_DIR ?= build/waves
CASE ?= uart_tx_521_a6
SURFER ?= surfer
SURFER_DIR ?= tb/surfer
WAVE_CASES := host_readback uart_tx_521_a6 uart_rx_521_stop1 spi_mode0_a5 \
	i2c_150_read1_stretch90_nack0 jtag_dr_8 ps2_1800_badparity0_stop1 \
	swd_read1_ack1_corrupt0 can_tx_2_none can_rx_2_none \
	usb_token_none ethernet_tx_60 ethernet_rx_60_none debug_step_call_ret
RTL := $(sort $(wildcard rtl/*.sv))
TB := tb/bus_if.sv tb/protocol_test_pkg.sv tb/tb_top.sv
TB_UVM := tb/uvm/objects/bus_item.sv \
	tb/uvm/components/protocol_scoreboard.sv \
	tb/uvm/components/protocol_driver.sv \
	tb/uvm/sequences/vector_sequence.sv \
	tb/uvm/components/protocol_env.sv \
	tb/uvm/tests/protocol_test.sv
SIM := $(OBJ)/Vtb_top
WAVE_SIM := $(WAVE_OBJ)/Vtb_top
FLAGS := --binary --timing --assert --coverage-user --top-module tb_top --Mdir $(OBJ) -j $(JOBS) \
	-DUVM_NO_DPI -I$(UVM_SRC) -Itb -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
         -Wno-fatal -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0"
WAVE_FLAGS := --binary --timing --assert --trace --trace-structs -DWAVE_TRACE \
	--top-module tb_top --Mdir $(WAVE_OBJ) -j $(JOBS) \
	-DUVM_NO_DPI -I$(UVM_SRC) -Itb -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
         -Wno-fatal -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0"

.PHONY: all test lint compile vectors wave-compile wave waves view
all: test

lint:
	verilator --lint-only -Wall --top-module protocol_asic $(RTL)

compile: $(SIM)
$(SIM): $(RTL) $(TB) $(TB_UVM) Makefile
	mkdir -p build
	verilator $(FLAGS) $(UVM_SRC)/uvm_pkg.sv $(RTL) $(TB) > build/compile.log 2>&1 || { tail -60 build/compile.log; exit 1; }

wave-compile: $(WAVE_SIM)
$(WAVE_SIM): $(RTL) $(TB) $(TB_UVM) Makefile
	mkdir -p $(WAVE_OBJ)
	verilator $(WAVE_FLAGS) $(UVM_SRC)/uvm_pkg.sv $(RTL) $(TB) > build/wave_compile.log 2>&1 || { tail -60 build/wave_compile.log; exit 1; }

vectors:
	mkdir -p build
	python3 firmware/regression.py

test: lint compile vectors
	$(SIM) +VECTORS=build/vectors.txt +verilator+coverage+file+build/coverage.dat > build/results.log 2>&1 || { tail -50 build/results.log; exit 1; }
	python3 tb/check_results.py
	python3 tb/coverage_report.py build/coverage.dat build/coverage_report.txt

wave: $(WAVE_SIM)
	@test -f build/vectors.txt || $(MAKE) vectors
	mkdir -p $(WAVE_DIR)
	$(WAVE_SIM) +VECTORS=build/vectors.txt +CASE=$(CASE) +WAVE=$(WAVE_DIR)/$(CASE).vcd > build/wave_$(CASE).log 2>&1 || { tail -40 build/wave_$(CASE).log; exit 1; }
	@grep -E "^CASE |^SUMMARY " build/wave_$(CASE).log

waves: $(WAVE_SIM)
	@test -f build/vectors.txt || $(MAKE) vectors
	@for c in $(WAVE_CASES); do $(MAKE) wave CASE=$$c || exit 1; done

view:
	@test -f $(WAVE_DIR)/$(CASE).vcd || $(MAKE) wave CASE=$(CASE)
	@ron="$(SURFER_DIR)/$(CASE).surf.ron"; \
	sucl="$(SURFER_DIR)/$(CASE).sucl"; \
	if [ -f "$$ron" ]; then $(SURFER) -s "$$ron" "$(WAVE_DIR)/$(CASE).vcd"; \
	elif [ -f "$$sucl" ]; then $(SURFER) -c "$$sucl" "$(WAVE_DIR)/$(CASE).vcd"; \
	else $(SURFER) "$(WAVE_DIR)/$(CASE).vcd"; fi
