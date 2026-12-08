TOPO := lab06-vprn-fw-internet.clab.yml
FW_IMAGE := sp-lab-fw:local

.PHONY: help build-fw deploy destroy status verify verify-failover

help:
	@echo "Lab 6 -- EVPN-IRB + Customer VPRNs + Collapsed FW NAT Hairpin + Internet VPRN-999"
	@echo ""
	@echo "Targets:"
	@echo "  make build-fw         Build local Alpine nftables/conntrack firewall image ($(FW_IMAGE))"
	@echo "  make deploy           Build FW image (if needed) and deploy all 15 nodes ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status           Inspect running nodes and management IPs"
	@echo "  make verify           Run automated underlay, EVPN-IRB, VPRN-999, SNAT & isolation checks"
	@echo "  make verify-failover  Run full verification including sr1a FW cpe-check failover & recovery"

build-fw:
	docker build -t $(FW_IMAGE) ../../docker/firewall

deploy: build-fw
	sudo containerlab deploy -t $(TOPO) --reconfigure

destroy:
	sudo containerlab destroy -t $(TOPO) --cleanup

status:
	sudo containerlab inspect -t $(TOPO)

verify:
	./scripts/verify.sh

verify-failover:
	./scripts/verify.sh --failover
