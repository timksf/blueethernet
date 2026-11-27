# SPDX-License-Identifier: MIT

###
# DO NOT CHANGE
###
TOP_MODULE=mkUdpRgmiiAxiLite
MAIN_MODULE=UdpRgmiiCsr
TESTBENCH_MODULE=mkTestbench
IGNORE_MODULES=mkTestbench mkTestsMainTest
TESTBENCH_FILE=test/Testbench.bsv
TEST_DIR=$(CURDIR)/test

# Initialize
-include .bsv_tools
BSV_TOOLS ?= $(abspath $(CURDIR)/../dep/BSVTools)
VIVADO_ADD_PARAMS := ''
CONSTRAINT_FILES := ''
EXTRA_BSV_LIBS:=
EXTRA_LIBRARIES:=
RUN_FLAGS:=

PROJECT_NAME=BlueEthernet

ifeq ($(RUN_TEST),)
RUN_TEST=TestsMainTest
endif

# Default flags
EXTRA_FLAGS=-D "RUN_TEST=$(RUN_TEST)" -D "TESTNAME=mk$(RUN_TEST)"
EXTRA_FLAGS+=-show-schedule -D "BSV_TIMESCALE=1ns/1ps" -aggressive-conditions

###
# User configuration
###

CXX_NO_OPT := 1

VERILOG_SIM := iverilog

SYNTH_TARGET:=
PNR_OPTIONS:=
CONSTRAINT_FILES:=
YOSYS_CUSTOM_COMMANDS:=

# Do not change: Load libraries such as BlueAXI or BlueLib
ifneq ("$(wildcard $(CURDIR)/libraries/*/*.mk)", "")
include $(CURDIR)/libraries/*/*.mk
endif

include $(CURDIR)/../BlueEthernet.mk

# Do not change: Include base makefile
include $(BSV_TOOLS)/scripts/rules.mk

# Wrappers of upstream RTL simulate in Icarus Verilog, the native BSV blocks in Bluesim.
bsc_libdir := $(shell $(BSV) -help 2>&1 | sed -n 's/^Bluespec directory: //p')
lib_path   := +:$(CURDIR)/test:$(subst $(SPACE),:,$(EXTRA_BSV_LIBS))
rtl_search := $(BLUEETHERNET_RTL):$(BLUEETHERNET_UPSTREAM)/rtl:$(BLUEETHERNET_UPSTREAM)/lib/axis/rtl
rtl_y      := $(foreach d,$(subst :, ,$(rtl_search)) $(bsc_libdir)/Verilog,-y $(d))
test_build := $(abspath build/test)
doc_build  := $(abspath build/csr-docs)

tests := regs mdio traffic udp traffic-stack rgmii rgmii100

.PHONY: test $(addprefix test-,$(tests)) csr_docs
test: $(addprefix test-,$(tests))

# $(1) name, $(2) top module, $(3) test package, $(4) timeout
define bluesim_test
	mkdir -p $(test_build)/$(1)
	$(BSV) -u -sim -aggressive-conditions -p $(lib_path) -bdir $(test_build)/$(1) -simdir $(test_build)/$(1) \
		-info-dir $(test_build)/$(1) -g $(2) test/$(3).bsv
	$(BSV) -sim -e $(2) -p +:$(test_build)/$(1) -bdir $(test_build)/$(1) -simdir $(test_build)/$(1) -o $(test_build)/$(1)/test
	cd $(test_build)/$(1) && timeout $(4) ./test | tee run.log
	grep -q '^PASS:' $(test_build)/$(1)/run.log
endef

# BSV top module linked by bsc against the RTL
define vsim_test
	mkdir -p $(test_build)/$(1)
	$(BSV) -u -verilog -aggressive-conditions -p $(lib_path) -bdir $(test_build)/$(1) -vdir $(test_build)/$(1) \
		-info-dir $(test_build)/$(1) -g $(2) test/$(3).bsv
	$(BSV) -verilog -e $(2) -vsim iverilog -p +:$(test_build)/$(1) -bdir $(test_build)/$(1) -vdir $(test_build)/$(1) \
		-vsearch +:$(rtl_search) -o $(test_build)/$(1)/test
	cd $(test_build)/$(1) && timeout $(4) ./test | grep -v 'protocol error' | tee run.log
	grep -q '^PASS:' $(test_build)/$(1)/run.log
endef

# BSV module under a Verilog harness $(5) that provides the clocks
define harness_test
	mkdir -p $(test_build)/$(1)
	$(BSV) -u -verilog -aggressive-conditions -p $(lib_path) -bdir $(test_build)/$(1) -vdir $(test_build)/$(1) \
		-info-dir $(test_build)/$(1) -g $(2) test/$(3).bsv
	iverilog -g2012 -s $(5) $(rtl_y) -o $(test_build)/$(1)/test $(test_build)/$(1)/$(2).v test/$(5).v
	cd $(test_build)/$(1) && timeout $(4) vvp -n test | tee run.log
	grep -q '^PASS:' $(test_build)/$(1)/run.log
endef

test-regs:
	$(call bluesim_test,regs,mkTestEthernetRegs,TestEthernetRegs,30s)

test-mdio:
	$(call bluesim_test,mdio,mkTestMdio,TestMdio,30s)
	$(BSV) -u -verilog -aggressive-conditions -p $(lib_path) -bdir $(test_build)/mdio -vdir $(test_build)/mdio \
		-info-dir $(test_build)/mdio -g mkMdioAxiLiteElab test/TestMdio.bsv
	iverilog -g2012 -s mkMdioAxiLiteElab -y $(bsc_libdir)/Verilog -o $(test_build)/mdio/elab $(test_build)/mdio/mkMdioAxiLiteElab.v

test-traffic:
	$(call bluesim_test,traffic,mkTestUdpTraffic,TestUdpTraffic,30s)

test-udp:
	$(call vsim_test,udp,mkTestEthernetUdp,TestEthernetUdp,60s)

test-traffic-stack:
	$(call vsim_test,traffic-stack,mkTestUdpTrafficStack,TestUdpTrafficStack,600s)

test-rgmii:
	$(call harness_test,rgmii,mkTestEthernetRgmii,TestEthernetRgmii,60s,test_rgmii)

test-rgmii100:
	$(call harness_test,rgmii100,mkTestRgmii100Mac,TestRgmii100Mac,120s,test_rgmii100)

# register tables of the Ethernet endpoint, the MDIO controller and the traffic generator from BlueCSR
csr_docs:
	mkdir -p $(doc_build)
	$(BSV) -u -sim -aggressive-conditions -p $(lib_path) -bdir $(doc_build) -simdir $(doc_build) -info-dir $(doc_build) \
		-steps-warn-interval 2000000 -g mkDocEthernet test/DocEthernet.bsv
	$(BSV) -sim -e mkDocEthernet -p +:$(doc_build) -bdir $(doc_build) -simdir $(doc_build) -o $(doc_build)/doc
	cd $(doc_build) && ./doc
	cp $(doc_build)/registers.md ../docs/registers.md
