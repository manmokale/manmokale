# Local development. `make dev` starts the backend stack in Docker and runs
# the app in Chrome with hot reload (press r / R in the terminal).
#
#   make dev            backend + app in Chrome (hot reload)
#   make web            backend + release web build served at http://localhost:$(WEB_PORT)
#   make lan            same, but for phones on your Wi-Fi: http://<this Mac's IP>:$(WEB_PORT)
#   make backend        just the backend stack (Postgres, MinIO, API)
#   make logs           follow backend logs
#   make stop           stop the backend stack
#   make test           Go unit tests + Flutter analyze
#   make e2e            end-to-end tests against the local backend
#
# Ports can be changed: make dev PORT=8096 WEB_PORT=5051

PORT     ?= 8095
WEB_PORT ?= 5050
API      := http://localhost:$(PORT)
COMPOSE  := BACKEND_PORT=$(PORT) docker compose -f deploy/docker-compose.yml

# This Mac's Wi-Fi address (macOS: en0; set LAN_IP=... if yours differs).
LAN_IP   ?= $(shell ipconfig getifaddr en0 2>/dev/null || hostname -I 2>/dev/null | cut -d' ' -f1)

.PHONY: dev web lan backend wait logs stop test e2e

dev: backend
	cd app && flutter run -d chrome --web-port=$(WEB_PORT) --dart-define=API_BASE_URL=$(API)

web: backend
	cd app && flutter build web --release --dart-define=API_BASE_URL=$(API)
	@echo "Open http://localhost:$(WEB_PORT)  (Ctrl-C to stop serving)"
	cd app/build/web && python3 -m http.server $(WEB_PORT) --bind 127.0.0.1

# Phones can't reach "localhost": build against the Wi-Fi address and serve
# to the whole network. Browsers only allow the microphone on https or
# localhost, so on a phone this is for looking around, not for calls.
lan: backend
	cd app && flutter build web --release --dart-define=API_BASE_URL=http://$(LAN_IP):$(PORT)
	@echo "On your phone open http://$(LAN_IP):$(WEB_PORT)  (Ctrl-C to stop)"
	cd app/build/web && python3 -m http.server $(WEB_PORT) --bind 0.0.0.0

backend:
	$(COMPOSE) up -d --build
	@$(MAKE) --no-print-directory wait

# Waits for the API to answer (up to ~60 s).
wait:
	@printf "Waiting for $(API) "; \
	for i in $$(seq 1 60); do \
	  if curl -fs $(API)/healthz >/dev/null; then echo " ready"; exit 0; fi; \
	  printf "."; sleep 1; \
	done; echo " backend did not start: run 'make logs'"; exit 1

logs:
	$(COMPOSE) logs -f backend

stop:
	$(COMPOSE) down

test:
	cd backend && go vet ./... && go test ./...
	cd app && flutter analyze

e2e:
	cd backend && BASE_URL=$(API) go test -tags e2e ./e2e/ -count=1
