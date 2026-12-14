TOPO := lab03-sr-mpls-evpn-vpws.clab.yml

.PHONY: help deploy destroy inspect status verify-baseline verify

help:
	@echo "Lab 3 — SR-MPLS Underlay & Basic EVPN-VPWS (RFC 8214)"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make inspect          Inspect running nodes and management IPs"
	@echo "  make status           Alias for make inspect"
	@echo "  make verify-baseline  Verify starting state (Customer A working, Customer B unconfigured)"
	@echo "  make verify           Run full completion verification (SR-MPLS, iBGP EVPN, Cust-A + Cust-B)"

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
