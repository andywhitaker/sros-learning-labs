TOPO := lab05-evpn-elan.clab.yml

.PHONY: help deploy destroy status verify verify-failover

help:
	@echo "Lab 5 -- Pure L2 EVPN-MPLS E-LAN (Remote 7250 IXR-e2n PEs + Dual-Homed Colo Routers)"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status           Inspect running nodes and management IPs"
	@echo "  make verify           Run automated control-plane and data-plane verification"
	@echo "  make verify-failover  Run full verification including live Headend ESI colo failover"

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
