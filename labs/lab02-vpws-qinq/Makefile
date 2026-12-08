TOPO := lab02-vpws-qinq.clab.yml

.PHONY: help deploy destroy status verify verify-baseline

help:
	@echo "Lab 2 — Full QinQ L2 VPWS (Epipe) Preserving Customer Inner VLANs to Colo Trunks"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 12-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status           Inspect running nodes and management IPs"
	@echo "  make verify-baseline  Verify starting state (Customer A QinQ working, Customer B PE routers unconfigured)"
	@echo "  make verify           Run full completion verification (Customer A + Customer B QinQ end-to-end)"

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
