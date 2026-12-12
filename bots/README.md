# Manmokale AI companions (bots)

A separate Go program that keeps AI voice companions online on a Manmokale
server. Each account in `accounts.yaml` logs in, searches like a normal user,
and talks on calls with a local pipeline:

```
caller's voice ─WebRTC (PCMU)─▶ VAD ─▶ whisper.cpp (STT) ─▶ LLM ─▶ TTS ─▶ WebRTC ─▶ caller
```

Every bot is openly AI: its display name ends in `· AI`, and the first thing it
says on every call is that it is an AI (`talk.disclosure`, built-in lines for
mr/hi/en). The system prompt tells it never to claim to be human.

## Run

```sh
cp config.example.yaml config.yaml
cp accounts.example.yaml accounts.yaml

# speech to text
whisper-server -m ~/.cache/whisper-cpp/ggml-large-v3-turbo.bin --port 8178
# replies (any OpenAI-compatible server; bigger models speak better Marathi)
llama-server -hf ggml-org/gemma-3-4b-it-GGUF --port 8179

go build -o bin/bots ./cmd/bots
./bin/bots -check -lang mr        # TTS → STT → LLM self-test
./bin/bots                        # run all bots (-only Ananya for one, -debug to log text)
```

## Languages

The talk language is the first entry in an account's `languages` that the
caller also speaks: `[mr, hi, en]` means Marathi whenever possible. Use `[mr]`
for Marathi-only bots.

## Voices

`tts.provider: say` uses macOS voices (Lekha reads Marathi and Hindi), which is
fine for development. For natural voices, run a local TTS server and set
`provider: openai` (Kokoro-FastAPI, openedai-speech…) or `provider: piper`.

## Accounts

`phone` logs in through the server's dev OTP mode (staging). Where real SMS
is on, put a `token` instead. Tokens are cached in `.tokens.json`. The
`config.yaml`, `accounts.yaml` and `.tokens.json` files are git-ignored.

`want: male` (the default) also stops bots from matching each other.
