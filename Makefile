UVM_SRC ?= ../1800.2-2020.3.2/src
JOBS ?= 6
OBJ ?= build/obj
RTL := $(sort $(wildcard rtl/*.sv))
TB := tb/bus_if.sv tb/protocol_test_pkg.sv tb/tb_top.sv
SIM := $(OBJ)/Vtb_top
FLAGS := --binary --timing --assert --top-module tb_top --Mdir $(OBJ) -j $(JOBS) \
         -DUVM_NO_DPI -I$(UVM_SRC) -Wno-TIMESCALEMOD -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
         -Wno-fatal -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0"

.PHONY: all test lint compile vectors
all: test

lint:
	verilator --lint-only -Wall --top-module protocol_asic $(RTL)

compile: $(SIM)
$(SIM): $(RTL) $(TB) Makefile
	mkdir -p build
	verilator $(FLAGS) $(UVM_SRC)/uvm_pkg.sv $(RTL) $(TB) > build/compile.log 2>&1 || { tail -60 build/compile.log; exit 1; }

vectors:
	mkdir -p build
	python3 firmware/regression.py

test: lint compile vectors
	$(SIM) +VECTORS=build/vectors.txt > build/results.log 2>&1 || { tail -50 build/results.log; exit 1; }
	python3 tb/check_results.py
