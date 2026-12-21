# Manmokale

Manmokale is an application where people can communicate to each other freely: anonymous voice calls with
strangers, matched by who you want to talk to (girls / boys / anyone), the languages you speak, and how close they are.

- `backend/`: Go monolith (REST + WebSocket + matching + call tracking + future billing), Postgres
- `app/`: Flutter Android app (WebRTC audio)
- `deploy/`: Docker Compose for any Linux server (Postgres, backend, optional TURN relay)
- `docs/ARCHITECTURE.md`: design, protocol, matching, and the monetization plan

## Run locally

```bash
# 1. Backend + Postgres
docker compose -f deploy/docker-compose.yml up -d --build
curl localhost:8080/healthz

# 2. App on an Android emulator (10.0.2.2 = your machine)
cd app
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080
#   on a real phone on the same Wi-Fi: --dart-define=API_BASE_URL=http://<your-LAN-IP>:8080
```

### Run in the browser instead

```bash
make dev     # backend in Docker + app in Chrome with hot reload (http://localhost:5050)
make web     # same, but a release web build served at http://localhost:5050
make stop    # stop the backend; see the Makefile for logs, test, e2e and ports
```

Or by hand:

```bash
BACKEND_PORT=8095 docker compose -f deploy/docker-compose.yml up -d --build   # pick any free port
cd app
flutter build web --dart-define=API_BASE_URL=http://localhost:8095
cd build/web && python3 -m http.server 5050    # open http://localhost:5050
```

Ports already taken on your machine? Set `BACKEND_PORT` / `POSTGRES_PORT` (defaults 8080 / 5433).
To test a call in the browser, open the second user in an **incognito window**: normal tabs share
storage, so they would share one login.

In dev mode the OTP is printed in the backend logs and filled in automatically by the app.
To test a call you need two devices (or an emulator and a phone) logged in with different numbers.

## Production: preetoo.com

Runs on the zshala Kubernetes cluster, same GitOps flow as the zshala services:

1. Push to `master` → GitHub Actions builds `ghcr.io/manmokale/manmokale-backend` and
   `manmokale-web` (Flutter web, pointed at `https://preetoo.com`), then bumps the
   image tags in `k8s/` and commits.
2. ArgoCD (Application `manmokale`, namespace `manmokale`) syncs `k8s/`: Postgres, backend,
   web, and the Ingress with a Let's Encrypt cert.
3. Secrets live in the private `configs-prod` repo (`manmokale/prod.env`) and are loaded into
   the cluster by `infra/ansible/playbooks/deploy-manmokale.yml` (also run it after changing them).

Login is in **test mode** (`APP_ENV=staging`, OTP shown in the app) until a real SMS sender is added.

## Deploy to a standalone server (Docker Compose)

```bash
cp deploy/.env.example deploy/.env      # set secrets, APP_ENV=prod, OTP_DEV_MODE=false, PUBLIC_IP
docker compose -f deploy/docker-compose.yml --env-file deploy/.env --profile turn up -d --build
```

Put HTTPS in front of port 8080 (Caddy or Nginx; WebSockets must be proxied), open UDP 3478 and 49160-49200 for TURN, then build the app:

```bash
cd app && flutter build apk --release --dart-define=API_BASE_URL=https://api.yourdomain.com
```

## AI companions

`bots/` is a separate Go module that runs AI voice companions (local STT → LLM → TTS) as
online accounts. They announce they are AI. See [bots/README.md](bots/README.md).

## Chat bridge

`bridge/` is a separate Go service that runs a Manmokale account and connects it to
the companion chatbot backend: it sends friend requests to new profiles, greets
online friends, forwards chats to the chatbot, and sends replies, gifts and kiss
voice notes back. See [bridge/README.md](bridge/README.md).

## Configuration

- `backend/config/config.yaml`: matching radius steps, timeouts, call thresholds, billing rules
- `backend/config/strings.yaml`: all app text per language, plus the list of talk languages

## Tests

```bash
cd backend
go test ./...                                                   # matching + billing rules
BASE_URL=http://localhost:8080 go test -tags e2e ./e2e/ -v      # full flow against a running server
```
