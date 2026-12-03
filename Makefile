TOPO := sp-collapsed-core.clab.yml
FW_IMAGE := sp-lab-fw:local

.PHONY: help build-fw deploy destroy status verify

help:
	@echo "Nokia 7750 SR-1 SP Collapsed Core / PE / Internet Gateway Lab"
	@echo ""
	@echo "Targets:"
	@echo "  make build-fw   Build local Alpine nftables/conntrack stand-in firewall image ($(FW_IMAGE))"
	@echo "  make deploy     Deploy the 21-node Containerlab topology ($(TOPO))"
	@echo "  make destroy    Destroy the Containerlab topology and clean up lab runtime state"
	@echo "  make status     Inspect running nodes and management IPs"
	@echo "  make verify     Run end-to-end automated control-plane and data-plane verification"

build-fw:
	docker build -t $(FW_IMAGE) docker/firewall

deploy: build-fw
	sudo containerlab deploy -t $(TOPO) --reconfigure

destroy:
	sudo containerlab destroy -t $(TOPO) --cleanup

status:
	sudo containerlab inspect -t $(TOPO)

verify:
	./scripts/verify.sh
