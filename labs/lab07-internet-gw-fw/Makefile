TOPO := lab07-internet-gw-fw.clab.yml
FW_IMAGE := sp-lab-fw:local

.PHONY: help build-fw deploy destroy inspect status verify-baseline verify verify-failover

help:
	@echo "Lab 7 — Managed Internet Gateway & Stateful Firewall (VPRN-999)"
	@echo ""
	@echo "Targets:"
	@echo "  make build-fw         Build local Alpine nftables/conntrack firewall image ($(FW_IMAGE))"
	@echo "  make deploy           Ensure $(FW_IMAGE) exists and deploy all 15 nodes ($(TOPO))"
	@echo "  make destroy          Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make inspect          Inspect running nodes and management IPs (alias: status)"
	@echo "  make verify-baseline  Verify starting state (Cust-A Internet live, Cust-B VPRN-200 internal only)"
	@echo "  make verify           Run full verification (Cust-A + Cust-B Internet, SNAT, isolation)"
	@echo "  make verify-failover  Run full verification including sr1a FW cpe-check failover & recovery"

build-fw:
	docker build -t $(FW_IMAGE) ../../docker/firewall

deploy:
	@docker image inspect $(FW_IMAGE) >/dev/null 2>&1 || $(MAKE) build-fw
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
