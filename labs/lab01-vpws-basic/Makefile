TOPO := lab01-vpws-basic.clab.yml

.PHONY: help deploy destroy status verify verify-baseline

help:
	@echo "Lab 1 — Basic L2 VPWS (Epipe) with Outer VLAN Tagging & Colo Trunk Handoff"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 12-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status           Inspect running nodes and management IPs"
	@echo "  make verify-baseline  Verify starting state (Customer A working, Customer B PE routers unconfigured)"
	@echo "  make verify           Run full completion verification (Customer A + Customer B end-to-end)"

deploy:
	sudo containerlab deploy -t $(TOPO) --reconfigure

destroy:
	sudo containerlab destroy -t $(TOPO) --cleanup

status:
	sudo containerlab inspect -t $(TOPO)

verify-baseline:
	./scripts/verify.sh --baseline

verify:
	./scripts/verify.sh
