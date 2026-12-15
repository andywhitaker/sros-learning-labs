TOPO := lab03-headend-evpn-mh.clab.yml

.PHONY: help deploy destroy inspect status verify-baseline verify verify-failover

help:
	@echo "Lab 3 — Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make inspect          Inspect running nodes and management IPs"
	@echo "  make status           Alias for make inspect"
	@echo "  make verify-baseline  Verify starting state (Cust-A & ESI-AGG1 live, Cust-B unconfigured)"
	@echo "  make verify           Run full completion verification (Customer A + Customer B end-to-end)"
	@echo "  make verify-failover  Run full verification + asymmetric single-link failover & recovery"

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
