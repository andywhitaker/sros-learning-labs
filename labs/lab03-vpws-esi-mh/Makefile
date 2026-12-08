TOPO := lab03-vpws-esi-mh.clab.yml

.PHONY: help deploy destroy status verify verify-failover

help:
	@echo "Lab 3 — 1-Sided vs. 2-Sided EVPN-VPWS All-Active ESI Multihoming (RFC 8214)"
	@echo ""
	@echo "Targets:"
	@echo "  make deploy           Deploy the 13-node Containerlab topology ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status           Inspect running nodes and management IPs"
	@echo "  make verify           Run automated control-plane and data-plane verification"
	@echo "  make verify-failover  Run full verification including access-side & colo-side ESI failover tests"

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
