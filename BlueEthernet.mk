# SPDX-License-Identifier: MIT
# BSVTools library integration for BlueEthernet.
ifndef BLUEETHERNET_MK_INCLUDED
BLUEETHERNET_MK_INCLUDED := 1

BLUEETHERNET_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
BLUEETHERNET_SRC  := $(BLUEETHERNET_ROOT)/hdl/src
BLUEETHERNET_RTL  := $(BLUEETHERNET_ROOT)/hdl/rtl

# Prefer the project's libraries, falling back to bundled dependencies.
BLUEETHERNET_BLUEAXI_MK := $(firstword $(wildcard $(CURDIR)/libraries/*/BlueAXI.mk) $(BLUEETHERNET_ROOT)/dep/BlueAXI/BlueAXI.mk)
include $(BLUEETHERNET_BLUEAXI_MK)
BLUEETHERNET_BLUECSR_MK := $(firstword $(wildcard $(CURDIR)/libraries/*/BlueCSR.mk) $(BLUEETHERNET_ROOT)/dep/bluecsr/BlueCSR.mk)
include $(BLUEETHERNET_BLUECSR_MK)
BLUEETHERNET_UPSTREAM := $(firstword $(patsubst %/rtl,%,$(wildcard $(CURDIR)/libraries/verilog-ethernet/rtl)) $(BLUEETHERNET_ROOT)/dep/verilog-ethernet)

# Upstream RTL replaced by hdl/rtl or left out
#   udp_checksum_gen.v accepts a header while the previous one still fills the last FIFO slot
#   eth_mac_1g_rgmii_fifo.v passes application configuration into the MAC clocks without synchronizers
#   iddr.v and oddr.v have no ECP5 branch, the copies add TARGET "LATTICE"
#   ssio_sdr_in_diff.v passes IODDR_STYLE to ssio_sdr_in without declaring it
BLUEETHERNET_RTL_EXCLUDE  := udp_checksum_gen.v eth_mac_1g_rgmii_fifo.v iddr.v oddr.v ssio_sdr_in_diff.v
BLUEETHERNET_UPSTREAM_RTL := $(filter-out $(addprefix %/,$(BLUEETHERNET_RTL_EXCLUDE)), \
                               $(wildcard $(BLUEETHERNET_UPSTREAM)/rtl/*.v))

EXTRA_BSV_LIBS    += $(BLUEETHERNET_SRC) $(BLUEETHERNET_SRC)/wrap $(BLUEETHERNET_SRC)/stack
VERILOGDIR_EXTRAS += $(wildcard $(BLUEETHERNET_RTL)/*.v) $(BLUEETHERNET_UPSTREAM_RTL) $(BLUEETHERNET_UPSTREAM)/lib/axis/rtl

$(info Adding BlueEthernet from $(BLUEETHERNET_SRC))

endif
