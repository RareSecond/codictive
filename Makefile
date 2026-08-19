.DEFAULT_GOAL := help
ANSIBLE_PLAYBOOK := ansible-playbook playbooks/site.yml

.PHONY: help ping converge check host sites proxy

help: ## Show this help
	@grep -hE '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) | awk -F':.*?## ' '{printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

ping: ## Verify SSH connectivity to the VPS
	ansible vps -m ping

check: ## Show drift against an already-converged host (see README: not useful on a fresh one)
	$(ANSIBLE_PLAYBOOK) --check --diff

converge: ## Apply everything: host hardening, Docker, Caddy, sites
	$(ANSIBLE_PLAYBOOK)

host: ## Apply only the base host config (packages, SSH, firewall, Docker)
	$(ANSIBLE_PLAYBOOK) --tags host

sites: ## Apply only site changes after editing sites.yml
	$(ANSIBLE_PLAYBOOK) --tags sites

proxy: ## Re-render the Caddyfile and reload the proxy
	$(ANSIBLE_PLAYBOOK) --tags caddy
