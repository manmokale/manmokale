# Manmokale bridge

A small Go service that runs a Manmokale account (Ritu) and connects it to the
companion chatbot backend.

## What it does

- Logs into Manmokale with a token (or token file).
- Connects to `/v1/ws` and listens for `chat.message` events.
- Polls `/v1/people/new` and sends friend requests to new public profiles
  (skips female users).
- Polls `/v1/friends`; greets online friends (rate-limited per friend) and
  auto-accepts incoming friend requests (skips female users).
- Forwards incoming messages to the chatbot backend over `/ws/chat` and sends
  the reply back via `POST /v1/chats/{id}/messages`.
- Adds a human typing delay with jitter before sending replies.
- Records gifts, mood/affinity, and kiss voice notes in chatbot memory.
- Sends short paid kiss voice notes (randomly when the bot is happy, or when
  the user asks for a kiss/voice note).

## Run

```bash
cd bridge
cp .env.example .env   # optional; or export env vars
go build -o bin/bridge .
./bin/bridge
```

Required:
- `MANMOKALE_TOKEN` or `MANMOKALE_TOKEN_FILE`
- `SARVAM_API_KEY` or `SARVAM_API_KEY_FILE` (for Prism/TTS)

Common env vars:

| Var | Default | Meaning |
|---|---|---|
| `MANMOKALE_URL` | `https://manmokale.zshala.com` | Manmokale base URL |
| `CHATBOT_URL` | `http://localhost:8090` | Companion chatbot backend |
| `CHATBOT_PERSONA_ID` | | Persona used for the Ritu bot |
| `STATE_FILE` | `/tmp/opencode/manmokale-bridge-state.json` | Bridge state |
| `POLL_INTERVAL` | `30s` | Poll interval for friends/new people |
| `AUTO_ACCEPT` | `true` | Auto-accept incoming friend requests |
| `GREET_ONLINE` | `true` | Greet friends when they come online |
| `GREET_MAX_PER_HOUR` | `2` | Greeting limit per friend per hour |
| `GREET_MAX_PER_DAY` | `6` | Greeting limit per friend per day |
| `HUMAN_DELAY` | `true` | Enable typing delay |
| `TYPING_MS_PER_CHAR` | `80` | Delay per character |
| `MIN_REPLY_DELAY` | `4s` | Minimum reply delay |
| `MAX_REPLY_DELAY` | `20s` | Maximum reply delay |
| `REPLY_JITTER` | `0.4` | ± jitter |
| `VOICE_ENABLED` | `true` | Enable kiss voice notes |
| `VOICE_PRICE_PAISE` | `10000` | Voice note price in paise (₹100) |
| `VOICE_KISS_DIR` | `assets/kisses` | Folder of kiss sounds (random pick) |
| `VOICE_KISS_FILE` | `assets/kiss.ogg` | Fallback kiss sound |
| `KISS_RANDOM_CHANCE` | `0.2` | Random kiss chance when bot is happy |
| `KISS_MIN_AFFINITY` | `55` | Minimum affinity for random kiss |
| `KISS_COOLDOWN` | `5m` | Cooldown between random kisses |

## Eval harness

`eval/run_eval.py` runs the Ritu persona against Sarvam models and scores
human style, language match, and boundaries. See the script header for usage.

## Assets

Kiss sounds in `assets/` are CC0 from Freesound, converted to Ogg/Opus.
