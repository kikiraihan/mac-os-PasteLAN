.PHONY: help dev-server test ci build build-linux swift-parse version deploy rollback health logs status restart check-target

# Versi dari Resources/Info.plist (berlaku untuk Mac, server, Android)
VERSION := $(shell tr -d '\n' < Resources/Info.plist | sed -nE 's/.*<key>CFBundleShortVersionString<\/key>[[:space:]]*<string>([^<]+)<\/string>.*/\1/p')
COMMIT  := $(shell git rev-parse --short HEAD 2>/dev/null || echo lokal)

# --- Konfigurasi deploy (lihat server/CICD.md) --------------------------------
# SSH_TARGET : user@host VPS, atau alias dari ~/.ssh/config. Bisa juga ditulis di file .deploy.env (tidak di-commit):
#              SSH_TARGET=root@1.2.3.4
# SSH_PORT   : port SSH VPS
# SERVICE    : nama unit systemd di VPS
# APP_ADDR   : alamat server di VPS (PASTELAN_ADDR), untuk health check
-include .deploy.env
SSH_TARGET ?=
SSH_PORT   ?= 22
SERVICE    ?= pastelan
APP_ADDR   ?= 127.0.0.1:8080
SSH         = ssh -p $(SSH_PORT) -o ConnectTimeout=15 $(SSH_TARGET)
SUDO        = sudo_=; [ "$$(id -u)" = 0 ] || sudo_='sudo -n';

help: ## Daftar perintah
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "\033[36m%-12s\033[0m %s\n",$$1,$$2}'

# --- Lokal ---------------------------------------------------------------------
dev-server: ## Jalankan server lokal (http://127.0.0.1:8080): make dev-server ADMIN_PW=password-min-12-karakter
	@if [ -z "$(ADMIN_PW)" ]; then echo "Gunakan: make dev-server ADMIN_PW=<password acak min. 12 karakter>"; exit 1; fi
	cd server && PASTELAN_ADMIN_PASSWORD='$(ADMIN_PW)' PASTELAN_DATA=../data go run .

test: ## Tes server Go
	cd server && go test -race ./...

ci: ## Cek seperti CI server: format, vet, tes
	cd server && test -z "$$(gofmt -l .)" && go vet ./... && go test -race ./...

build: ## Build binary server untuk OS ini ke build/pastelan-server
	mkdir -p build && cd server && CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -X main.version=v$(VERSION)+$(COMMIT)" -o ../build/pastelan-server .

build-linux: ## Build binary server Linux (amd64 & arm64) ke build/
	mkdir -p build
	cd server && for a in amd64 arm64; do \
		CGO_ENABLED=0 GOOS=linux GOARCH=$$a go build -trimpath -ldflags "-s -w -X main.version=v$(VERSION)+$(COMMIT)" -o ../build/pastelan-server-linux-$$a . || exit 1; \
	done

swift-parse: ## Cek sintaks aplikasi Mac (tanpa Mac)
	swiftc -parse Sources/PasteLAN/main.swift

version: ## Versi di repo + commit terakhir
	@echo "VERSION: $(VERSION)"
	@git log -1 --format='commit : %h %s (%cr)'

# --- VPS (dijalankan dari laptop lewat SSH; VPS tidak butuh repo / Go) --------
check-target:
	@if [ -z "$(SSH_TARGET)" ]; then \
		echo "Gunakan: make $(MAKECMDGOALS) SSH_TARGET=user@ip [SSH_PORT=22]  (atau isi SSH_TARGET di .deploy.env)"; \
		exit 1; \
	fi

deploy: check-target ## Build + kirim + backup + restart + health check + auto-rollback: make deploy SSH_TARGET=user@ip
	SSH_PORT=$(SSH_PORT) SKIP_BACKUP=$(or $(SKIP_BACKUP),0) server/deploy/deploy-remote.sh $(SSH_TARGET)

rollback: check-target ## Kembali ke binary sebelum deploy terakhir (dua kali = kembali ke versi baru)
	$(SSH) '$(SUDO) $$sudo_ bash /usr/local/lib/pastelan/rollback.sh'

restart: check-target ## Restart server (juga menghapus kunci login 15 menit; riwayat clipboard ikut kosong)
	$(SSH) '$(SUDO) $$sudo_ systemctl restart $(SERVICE) && systemctl --no-pager --lines=0 status $(SERVICE)'

health: check-target ## Cek server di VPS: GET / = 200, GET /api/items tanpa token = 401
	@$(SSH) 'r=$$(curl -ks -o /dev/null -w "%{http_code}" --max-time 5 http://$(APP_ADDR)/); \
		a=$$(curl -ks -o /dev/null -w "%{http_code}" --max-time 5 -H "X-PasteLAN: 1" http://$(APP_ADDR)/api/items); \
		echo "GET / = $$r (harus 200), GET /api/items = $$a (harus 401)"; [ "$$r" = 200 ] && [ "$$a" = 401 ]'

logs: check-target ## Ikuti log server di VPS (Ctrl+C untuk keluar)
	$(SSH) -t '$(SUDO) $$sudo_ journalctl -u $(SERVICE) -f -n 50'

status: check-target ## Status service + versi yang sedang jalan
	@$(SSH) '$(SUDO) systemctl --no-pager --lines=0 status $(SERVICE); \
		$$sudo_ journalctl -u $(SERVICE) --no-pager -o cat -n 200 | grep -F "PasteLAN server" | tail -1'
