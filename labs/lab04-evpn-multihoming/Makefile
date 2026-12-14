TOPO := lab04-evpn-multihoming.clab.yml

.PHONY: help deploy destroy inspect status verify-baseline verify verify-failover

help:
	@echo "Lab 4 — EVPN Multihoming (All-Active ESI, LACP & Aliasing)"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make inspect          Inspect running nodes and management IPs"
	@echo "  make verify-baseline  Verify starting state (Cust-A ESI & aliasing live, Cust-B unconfigured)"
	@echo "  make verify           Run full completion verification (Cust-A + Cust-B ESI, aliasing, isolation)"
	@echo "  make verify-failover  Run full verification including headend colo ESI failover & automatic recovery"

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
