.DEFAULT_GOAL := help
PHASE_APP ?= codictive
PHASE_ENV ?= production
PHASE_RUN = phase run --app "$(PHASE_APP)" --env "$(PHASE_ENV)"
ANSIBLE_PLAYBOOK := python3 scripts/ansible.py ansible-playbook playbooks/site.yml

.PHONY: help validate ping converge check host sites proxy gains

help: ## Show this help
	@grep -hE '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) | awk -F':.*?## ' '{printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

validate: ## Check playbook syntax without contacting the VPS
	ansible-playbook playbooks/site.yml --syntax-check

ping: ## Verify SSH connectivity to the VPS
	$(PHASE_RUN) "python3 scripts/ansible.py ansible vps -m ping"

check: ## Show drift against an already-converged host (see README: not useful on a fresh one)
	$(PHASE_RUN) "$(ANSIBLE_PLAYBOOK) --check --diff"

converge: ## Apply everything: host hardening, Docker, Caddy, sites
	$(PHASE_RUN) "$(ANSIBLE_PLAYBOOK)"

host: ## Apply only the base host config (packages, SSH, firewall, Docker)
	$(PHASE_RUN) "$(ANSIBLE_PLAYBOOK) --tags host"

sites: ## Apply only site changes after editing sites.yml
	$(PHASE_RUN) "$(ANSIBLE_PLAYBOOK) --tags sites"

proxy: ## Re-render the Caddyfile and reload the proxy
	$(PHASE_RUN) "$(ANSIBLE_PLAYBOOK) --tags caddy"

gains: ## Provision GAINS configuration and its production Phase token
	$(PHASE_RUN) "$(ANSIBLE_PLAYBOOK) --tags gains"
