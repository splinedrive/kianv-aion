# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# KianV AION top-level Makefile
BUILD   ?= build

.PHONY: bios arty debian
bios:
	python3 fpga/arty.py --build --no-compile-gateware --output-dir $(BUILD)/arty

arty:
	@test -x /opt/Xilinx/2025.2/Vivado/bin/vivado || { echo "Install Vivado 2025.2 under /opt/Xilinx first"; exit 1; }
	python3 fpga/arty.py --build

debian:
	mkdir -p $(BUILD)/debian/context/modules
	cp sw/debian/Dockerfile sw/debian/aion-demo sw/debian/aion-info sw/debian/profile-aion.sh $(BUILD)/debian/context/
	kernel=$$(nix build --no-link --print-out-paths .#linux) && \
	  cp "$$kernel/modules.builtin" "$$kernel/modules.builtin.modinfo" $(BUILD)/debian/context/modules/
	docker build -t aion-debian $(BUILD)/debian/context
