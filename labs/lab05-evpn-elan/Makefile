TOPO := lab05-evpn-elan.clab.yml

.PHONY: help deploy destroy inspect status verify-baseline verify verify-failover

help:
	@echo "Lab 5 — Pure L2 EVPN-MPLS E-LAN (Cust-A VPLS-100 Reference / Cust-B VPLS-200 Hands-On)"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make inspect          Inspect running nodes and management IPs"
	@echo "  make verify-baseline  Verify starting state (Cust-A VPLS-100 working, Cust-B VPLS-200 unconfigured)"
	@echo "  make verify           Run full completion verification (Cust-A + Cust-B E-LAN, MAC/IMET, DF, isolation)"
	@echo "  make verify-failover  Run full verification including live Headend ESI colo failover & recovery"

deploy:
	sudo containerlab deploy -t $(TOPO) --reconfigure

destroy:
	sudo containerlab destroy -t $(TOPO) --cleanup

inspect:
	sudo containerlab inspect -t $(TOPO)

status: inspect

verify-baseline:
	./scripts/verify.sh --baseline

verify:
	./scripts/verify.sh

verify-failover:
	./scripts/verify.sh --failover
