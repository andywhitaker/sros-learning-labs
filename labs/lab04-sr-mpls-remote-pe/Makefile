TOPO := lab04-sr-mpls-remote-pe.clab.yml

.PHONY: help deploy destroy status verify verify-failover

help:
	@echo "Lab 4 - End-to-End SR-MPLS & RFC 8214 EVPN-VPWS to Remote 7250 IXR-e2n Access PEs"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status           Inspect running nodes and management IPs"
	@echo "  make verify           Run automated control-plane and data-plane verification"
	@echo "  make verify-failover  Run full verification including headend colo ESI failover & recovery"

deploy:
	sudo containerlab deploy -t $(TOPO) --reconfigure

destroy:
	sudo containerlab destroy -t $(TOPO) --cleanup

status:
	sudo containerlab inspect -t $(TOPO)

verify:
	./scripts/verify.sh

verify-failover:
	./scripts/verify.sh --failover
