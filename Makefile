# Local development. `make dev` always uses the local backend stack in Docker
# (production's CORS only allows its own domain, so a localhost web app can't
# call it). The other app runs talk to the PRODUCTION backend by default:
# real accounts, calls, wallets and messages. Add LOCAL=1 to use the local
# backend stack in Docker instead.
#
#   make dev            local backend + app in Chrome, hot reload (press r / R)
#   make android        app on the USB-connected Android phone, debug, hot reload
#   make ios            app on the connected iPhone, debug, hot reload
#   make ios-release    release build installed on the connected iPhone
#   make web            release web build served at http://localhost:$(WEB_PORT)
#   make lan            same, for phones on your Wi-Fi: http://<this Mac's IP>:$(WEB_PORT)
#   make backend        just the local backend stack (Postgres, MinIO, API)
#   make logs           follow local backend logs
#   make stop           stop the local backend stack
#   make test           Go unit tests + Flutter analyze
#   make e2e            end-to-end tests (always the local backend, never prod)
#   make admin          local backend + the admin app in Chrome on
#                       http://localhost:$(ADMIN_PORT); sign in through
#                       `make dev` (running too), or paste the token
#                       $(PAYOUT_ADMIN_TOKEN) under "Use a token instead"
#
#   make android LOCAL=1       against the local backend (starts it first)
#   make android DEVICE=<id>   pick a phone when several are connected
#   make ios-release LOCAL=1   iPhone against this Mac's backend (same Wi-Fi)
#
# Ports can be changed: make dev PORT=8096 WEB_PORT=5051

PORT      ?= 8095
WEB_PORT  ?= 5050
ADMIN_PORT ?= 5060
# Local photo/media store (MinIO); with LOCAL=1 the phone reaches it via adb reverse.
MINIO_PORT ?= 9010
PROD_API  := https://preetoo.com
LOCAL_API := http://localhost:$(PORT)
# Local-only token for the payouts admin API (/v1/admin/payouts).
PAYOUT_ADMIN_TOKEN ?= dev-payout-admin
COMPOSE   := BACKEND_PORT=$(PORT) PAYOUT_ADMIN_TOKEN=$(PAYOUT_ADMIN_TOKEN) docker compose -f deploy/docker-compose.yml
ADB       ?= $(or $(shell command -v adb 2>/dev/null),$(HOME)/Library/Android/sdk/platform-tools/adb)

# This Mac's Wi-Fi address (macOS: en0; set LAN_IP=... if yours differs).
LAN_IP   ?= $(shell ipconfig getifaddr en0 2>/dev/null || hostname -I 2>/dev/null | cut -d' ' -f1)

# Which backend app runs use: production unless LOCAL=1.
ifdef LOCAL
API     := $(LOCAL_API)
LAN_API := http://$(LAN_IP):$(PORT)
NEEDS   := backend
else
API     := $(PROD_API)
LAN_API := $(PROD_API)
NEEDS   :=
endif

.PHONY: dev android ios ios-release web lan backend wait logs stop test e2e admin

dev: backend
	@echo "App -> $(LOCAL_API)"
	cd app && flutter run -d chrome --web-port=$(WEB_PORT) --dart-define=API_BASE_URL=$(LOCAL_API) --dart-define=ADMIN_URL=http://localhost:$(ADMIN_PORT)

# The first Android phone `flutter devices` sees (USB debugging on), in debug
# mode with hot reload. With LOCAL=1 the phone reaches the Mac's backend
# through `adb reverse`, so localhost works on the phone too.
android: $(NEEDS)
	@id="$(DEVICE)"; \
	if [ -z "$$id" ]; then \
	  id=$$(flutter devices --machine 2>/dev/null | python3 -c 'import json,sys; d=[x["id"] for x in json.load(sys.stdin) if x.get("targetPlatform","").startswith("android")]; print(d[0] if d else "")'); \
	fi; \
	if [ -z "$$id" ]; then echo "No Android phone found: connect it by USB with USB debugging on, then check 'flutter devices'."; exit 1; fi; \
	if [ -n "$(LOCAL)" ]; then "$(ADB)" -s $$id reverse tcp:$(PORT) tcp:$(PORT) && "$(ADB)" -s $$id reverse tcp:$(MINIO_PORT) tcp:$(MINIO_PORT); fi; \
	echo "App on $$id -> $(API)"; \
	cd app && flutter run -d $$id --debug --dart-define=API_BASE_URL=$(API)

# The first physical iPhone `flutter devices` sees (USB, or Wi-Fi once paired
# in Xcode). An iPhone has no adb reverse, so LOCAL=1 points it at this Mac's
# Wi-Fi address instead of localhost.
IOS_DEVICE = id="$(DEVICE)"; \
	if [ -z "$$id" ]; then \
	  id=$$(flutter devices --machine 2>/dev/null | python3 -c 'import json,sys; d=[x["id"] for x in json.load(sys.stdin) if x.get("targetPlatform")=="ios" and not x.get("emulator")]; print(d[0] if d else "")'); \
	fi; \
	if [ -z "$$id" ]; then echo "No iPhone found: connect it, unlock it, trust this Mac, then check 'flutter devices'."; exit 1; fi

ios: $(NEEDS)
	@$(IOS_DEVICE); \
	echo "App on $$id -> $(LAN_API)"; \
	cd app && flutter run -d $$id --debug --dart-define=API_BASE_URL=$(LAN_API)

# Release builds keep working after the cable is unplugged (debug ones don't
# start without Xcode or flutter attached).
ios-release: $(NEEDS)
	@$(IOS_DEVICE); \
	echo "Release build for $$id -> $(LAN_API)"; \
	cd app && flutter build ios --release --dart-define=API_BASE_URL=$(LAN_API) && \
	flutter install -d $$id --release

web: $(NEEDS)
	@echo "App -> $(API)"
	cd app && flutter build web --release --dart-define=API_BASE_URL=$(API)
	@echo "Open http://localhost:$(WEB_PORT)  (Ctrl-C to stop serving)"
	cd app/build/web && python3 -m http.server $(WEB_PORT) --bind 127.0.0.1

# Serves the web build to the whole Wi-Fi network. With LOCAL=1 it's built
# against this Mac's address (phones can't reach its "localhost"). Browsers
# only allow the microphone on https or localhost, so on a phone over plain
# http this is for looking around, not for calls.
lan: $(NEEDS)
	cd app && flutter build web --release --dart-define=API_BASE_URL=$(LAN_API)
	@echo "On your phone open http://$(LAN_IP):$(WEB_PORT)  (Ctrl-C to stop)"
	cd app/build/web && python3 -m http.server $(WEB_PORT) --bind 0.0.0.0

# The admin app signs in through `make dev`'s app, like admin.preetoo.com
# does through preetoo.com.
admin: backend
	cd admin && flutter run -d chrome --web-port=$(ADMIN_PORT) --dart-define=API_BASE_URL=$(LOCAL_API) --dart-define=MAIN_URL=http://localhost:$(WEB_PORT)

backend:
	$(COMPOSE) up -d --build
	@$(MAKE) --no-print-directory wait

# Waits for the local API to answer (up to ~60 s).
wait:
	@printf "Waiting for $(LOCAL_API) "; \
	for i in $$(seq 1 60); do \
	  if curl -fs $(LOCAL_API)/healthz >/dev/null; then echo " ready"; exit 0; fi; \
	  printf "."; sleep 1; \
	done; echo " backend did not start: run 'make logs'"; exit 1

logs:
	$(COMPOSE) logs -f backend

stop:
	$(COMPOSE) down

test:
	cd backend && go vet ./... && go test ./...
	cd app && flutter analyze
	cd admin && flutter analyze

e2e:
	cd backend && BASE_URL=$(LOCAL_API) PAYOUT_ADMIN_TOKEN=$(PAYOUT_ADMIN_TOKEN) go test -tags e2e ./e2e/ -count=1
