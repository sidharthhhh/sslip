SHELL := /bin/bash
.DEFAULT_GOAL := help

APP_NAME       := health-api
PORT           ?= 8080
NODE_MAJOR     ?= 22
NGINX_AVAIL    := /etc/nginx/sites-available/$(APP_NAME)
NGINX_ENABLED  := /etc/nginx/sites-enabled/$(APP_NAME)
NGINX_TEMPLATE := nginx/health-api.conf.template
EMAIL          ?=
IP             ?=
DOMAIN         ?=

# Run commands with sudo only when not already root
SUDO := $(shell [ "$$(id -u)" -ne 0 ] && echo sudo || true)

.PHONY: help setup install ufw pm2 nginx ssl deploy status logs

help: ## Show available targets
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

setup: install ufw pm2 nginx ssl status ## Full EC2 setup: install deps, UFW, PM2 + reboot service, Nginx + sslip.io, HTTPS

install: ## Install Node.js, PM2, Nginx, Certbot, UFW, and rsync on Ubuntu
	@echo "==> Updating apt packages and installing system tools..."
	$(SUDO) apt-get update -y
	$(SUDO) DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg rsync nginx certbot python3-certbot-nginx ufw
	@if ! command -v node >/dev/null 2>&1; then \
		echo "==> Installing Node.js $(NODE_MAJOR).x LTS..."; \
		curl -fsSL https://deb.nodesource.com/setup_$(NODE_MAJOR).x | $(SUDO) -E bash -; \
		$(SUDO) apt-get install -y nodejs; \
	else \
		echo "==> Node.js already installed: $$(node -v)"; \
	fi
	@if ! command -v pm2 >/dev/null 2>&1; then \
		echo "==> Installing PM2 globally..."; \
		$(SUDO) npm install -g pm2; \
	else \
		echo "==> PM2 already installed: $$(pm2 -v)"; \
	fi
	$(SUDO) systemctl enable nginx
	$(SUDO) systemctl start nginx

ufw: ## Configure UFW firewall (allow SSH, HTTP, HTTPS; block port 8080 externally)
	@echo "==> Configuring UFW firewall..."
	$(SUDO) ufw default deny incoming
	$(SUDO) ufw default allow outgoing
	$(SUDO) ufw allow OpenSSH
	$(SUDO) ufw allow 80/tcp
	$(SUDO) ufw allow 443/tcp
	$(SUDO) ufw --force enable
	$(SUDO) ufw status verbose

pm2: ## Start/reload app with PM2 and enable auto-restart on reboot
	@echo "==> Starting $(APP_NAME) with PM2..."
	@if pm2 describe $(APP_NAME) >/dev/null 2>&1; then \
		PORT=$(PORT) pm2 reload ecosystem.config.cjs --update-env; \
	else \
		PORT=$(PORT) pm2 start ecosystem.config.cjs; \
	fi
	pm2 save
	@echo "==> Configuring PM2 systemd startup service for reboot..."
	@STARTUP_CMD=$$(pm2 startup systemd -u "$$(whoami)" --hp "$$HOME" 2>&1 | grep -oE 'sudo .*pm2 startup.*' | tail -n 1); \
	if [ -n "$$STARTUP_CMD" ]; then \
		echo "Running: $$STARTUP_CMD"; \
		eval "$$STARTUP_CMD"; \
	else \
		$(SUDO) env PATH="$$PATH:$$(dirname $$(command -v node))" $$(command -v pm2) startup systemd -u "$$(whoami)" --hp "$$HOME" || true; \
	fi
	pm2 save

nginx: ## Configure Nginx reverse proxy using EC2-PUBLIC-IP.sslip.io
	@PUBLIC_IP="$(IP)"; \
	if [ -z "$$PUBLIC_IP" ]; then \
		TOKEN=$$(curl -fsS --max-time 2 -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60" 2>/dev/null || true); \
		if [ -n "$$TOKEN" ]; then \
			PUBLIC_IP=$$(curl -fsS --max-time 2 -H "X-aws-ec2-metadata-token: $$TOKEN" "http://169.254.169.254/latest/meta-data/public-ipv4" 2>/dev/null || true); \
		fi; \
	fi; \
	if [ -z "$$PUBLIC_IP" ]; then \
		PUBLIC_IP=$$(curl -fsS --max-time 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]' || true); \
	fi; \
	if [ -z "$$PUBLIC_IP" ]; then \
		PUBLIC_IP=$$(curl -fsS --max-time 5 https://ifconfig.me 2>/dev/null | tr -d '[:space:]' || true); \
	fi; \
	TARGET_DOMAIN="$(DOMAIN)"; \
	if [ -z "$$TARGET_DOMAIN" ]; then \
		if [ -z "$$PUBLIC_IP" ]; then \
			echo "ERROR: Could not detect EC2 public IP. Pass it manually: make nginx IP=<YOUR_EC2_IP>"; \
			exit 1; \
		fi; \
		TARGET_DOMAIN="$${PUBLIC_IP}.sslip.io"; \
	fi; \
	echo "==> Configuring Nginx for http://$${TARGET_DOMAIN} -> http://127.0.0.1:$(PORT)"; \
	sed -e "s/__DOMAIN__/$${TARGET_DOMAIN}/g" -e "s/__PORT__/$(PORT)/g" "$(NGINX_TEMPLATE)" | $(SUDO) tee "$(NGINX_AVAIL)" >/dev/null; \
	$(SUDO) ln -sf "$(NGINX_AVAIL)" "$(NGINX_ENABLED)"; \
	$(SUDO) rm -f /etc/nginx/sites-enabled/default; \
	$(SUDO) nginx -t; \
	$(SUDO) systemctl enable nginx; \
	$(SUDO) systemctl reload nginx; \
	echo "==> Nginx configured for $${TARGET_DOMAIN}"

ssl: ## Request/configure HTTPS certificate via Let's Encrypt (Certbot)
	@TARGET_DOMAIN="$(DOMAIN)"; \
	if [ -z "$$TARGET_DOMAIN" ] && [ -f "$(NGINX_AVAIL)" ]; then \
		TARGET_DOMAIN=$$(grep -m1 -oE 'server_name[[:space:]]+[^;]+' "$(NGINX_AVAIL)" | awk '{print $$2}'); \
	fi; \
	if [ -z "$$TARGET_DOMAIN" ]; then \
		echo "ERROR: Domain not found. Run 'make nginx' first or pass DOMAIN=<IP>.sslip.io"; \
		exit 1; \
	fi; \
	echo "==> Attempting HTTPS setup via Certbot for $${TARGET_DOMAIN}..."; \
	if [ -n "$(EMAIL)" ]; then \
		$(SUDO) certbot --nginx -d "$${TARGET_DOMAIN}" --non-interactive --agree-tos -m "$(EMAIL)" --redirect || \
			echo "WARN: Certbot failed (ensure TCP ports 80 & 443 are open in EC2 Security Group, or rate limit not hit). App remains available over HTTP."; \
	else \
		$(SUDO) certbot --nginx -d "$${TARGET_DOMAIN}" --non-interactive --agree-tos --register-unsafely-without-email --redirect || \
			echo "WARN: Certbot failed (ensure TCP ports 80 & 443 are open in EC2 Security Group, or rate limit not hit). App remains available over HTTP."; \
	fi

deploy: ## Redeploy app (auto-runs full setup on first deploy if node/pm2/nginx missing)
	@if ! command -v node >/dev/null 2>&1 || ! command -v pm2 >/dev/null 2>&1 || ! command -v nginx >/dev/null 2>&1; then \
		echo "==> First-time server detected (missing node/pm2/nginx). Running full setup..."; \
		$(MAKE) setup; \
	else \
		echo "==> Reloading $(APP_NAME)..."; \
		if pm2 describe $(APP_NAME) >/dev/null 2>&1; then \
			PORT=$(PORT) pm2 reload ecosystem.config.cjs --update-env; \
		else \
			PORT=$(PORT) pm2 start ecosystem.config.cjs; \
		fi; \
		pm2 save; \
		if [ ! -f "$(NGINX_ENABLED)" ]; then \
			$(MAKE) nginx; \
			$(MAKE) ssl; \
		fi; \
		if command -v ufw >/dev/null 2>&1 && ! $(SUDO) ufw status | grep -q "Status: active"; then \
			$(MAKE) ufw; \
		fi; \
		$(MAKE) status; \
	fi

status: ## Show PM2, Nginx, and local health endpoint status
	@pm2 status || true
	@$(SUDO) systemctl status nginx --no-pager -l | head -n 10 || true
	@curl -fsS http://127.0.0.1:$(PORT)/health && echo "" || echo "Health check unreachable on port $(PORT)"

logs: ## Tail PM2 logs
	pm2 logs $(APP_NAME) --lines 50
