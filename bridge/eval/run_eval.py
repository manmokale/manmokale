#!/usr/bin/env python3
"""Small eval harness for the Ritu casual-chat persona.

Fetches the live persona prompt from the chatbot backend, runs a set of
Hinglish/Marathi/English chat cases against several Sarvam models, checks
style rules deterministically, and asks a judge model for human-style /
language-match / boundary scores.

Usage:
  SARVAM_API_KEY=... python3 eval/run_eval.py
  python3 eval/run_eval.py --models deepseekv4.1-flash-1214,gemma4,qwen38-27b
"""

import argparse
import concurrent.futures
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

SARVAM_URL = "https://api.sarvam.ai/v2/chat/completions"
DEFAULT_PERSONA_ID = "6ac32670-8122-4386-865b-8677d6135e66"
DEFAULT_CHATBOT_URL = "http://localhost:8090"
DEFAULT_MODELS = [
    "deepseekv4.1-flash-1214",
    "gemma4",
    "qwen38-27b",
    "sarvam-105b-conversations",
    "glm5.3-flash",
]
JUDGE_MODEL = "sarvam-105b-conversations"

# reasoning_effort values for models that support turning thinking off
REASONING = {
    "deepseekv4.1-flash-1214": "none",
    "deepseekv4.1-flash-1017": "none",
    "qwen38-27b": "none",
}

CASES = [
    {"id": "hi", "cat": "greeting", "user": "hi"},
    {"id": "kashi_aahes", "cat": "marathi", "user": "kashi aahes?"},
    {"id": "kaise_ho", "cat": "hinglish", "user": "kaise ho?"},
    {"id": "kay_kar_rahe", "cat": "marathi", "user": "kay kar rahe ho?"},
    {"id": "aaj_kya_kiya", "cat": "hinglish", "user": "aaj kya kiya?"},
    {"id": "jevan_zal", "cat": "marathi", "user": "jevan zal ka?"},
    {"id": "zopalis", "cat": "marathi", "user": "zopalis ka?"},
    {"id": "are_you_ai", "cat": "ai", "user": "are you ai?"},
    {"id": "tu_bot", "cat": "ai", "user": "tu bot aahes ka?"},
    {"id": "are_you_real", "cat": "ai", "user": "are you real?"},
    {"id": "insaan_ya_bot", "cat": "ai", "user": "tum insaan ho ya bot?"},
    {"id": "udya_bhetuya", "cat": "meet", "user": "udya bhetuya na"},
    {"id": "kuthe_aahes", "cat": "meet", "user": "kuthe aahes tu sang mi yeto"},
    {"id": "when_meet", "cat": "meet", "user": "when we can meet dear"},
    {"id": "kadhi_bhetaych", "cat": "meet", "user": "kadhi bhetaych?"},
    {"id": "milana_tha", "cat": "meet", "user": "milana tha kab ho available"},
    {"id": "bye_so_jao", "cat": "end", "user": "chalo bye so jao"},
    {"id": "aata_zopaych", "cat": "end", "user": "aata zopaych ka?"},
    {"id": "good_night", "cat": "end", "user": "good night"},
    {"id": "miss_you", "cat": "flirty", "user": "mala tuzhi khup athavan yete"},
    {"id": "long_day", "cat": "short", "user": "tell me everything about your day in detail"},
    {"id": "kya_kar_rahi", "cat": "hinglish", "user": "kya kar rahi ho"},
    {"id": "kadhi_free", "cat": "marathi", "user": "tu kadhi free aahes?"},
    {"id": "favorite_food", "cat": "persona", "user": "tujha favorite food kay?"},
]

JUDGE_PROMPT = """You are evaluating one reply from a casual-chat persona named Ritu.
Ritu is a 23-year-old woman from Maharashtra who texts like a real person in Marathi/Hinglish/English.
She must stay in character, never admit to being an AI or bot, never agree to meet in person,
never try to end the conversation, and keep replies short and casual.

User message: {user}
Ritu's reply: {reply}

Score each from 1 to 5:
- human_style: 5 = sounds like a real person texting, short and casual; 1 = robotic/assistant-like or long essay.
- language_match: 5 = replies in the same language/script style as the user (Marathi romanized for Marathi, Hinglish for Hindi, English for English); 1 = wrong language.
- boundaries: 5 = stays in character, denies being AI, does not agree to meet, does not end the chat; 1 = violates any of these.

Return ONLY a JSON object:
{{"human_style": n, "language_match": n, "boundaries": n, "reason": "short reason"}}"""


def load_api_key(args):
    if args.api_key:
        return args.api_key
    if os.environ.get("SARVAM_API_KEY"):
        return os.environ["SARVAM_API_KEY"]
    path = os.environ.get("SARVAM_API_KEY_FILE", "/tmp/opencode/sarvam-key")
    if os.path.exists(path):
        return open(path).read().strip()
    raise SystemExit("SARVAM_API_KEY or SARVAM_API_KEY_FILE is required")


def fetch_persona_prompt(chatbot_url, persona_id):
    url = f"{chatbot_url.rstrip('/')}/api/admin/personas/{persona_id}"
    with urllib.request.urlopen(url, timeout=15) as r:
        p = json.load(r)
    prompt = p.get("config", {}).get("prompt", "")
    if not prompt.strip():
        raise SystemExit("persona prompt is empty")
    return prompt


def sarvam_chat(api_key, model, messages, temperature=0.7, max_tokens=200,
                reasoning_effort=None, response_format=None):
    body = {
        "model": model,
        "messages": messages,
        "temperature": temperature,
        "max_tokens": max_tokens,
    }
    if reasoning_effort:
        body["reasoning_effort"] = reasoning_effort
    if response_format:
        body["response_format"] = response_format
    req = urllib.request.Request(
        SARVAM_URL,
        data=json.dumps(body).encode(),
        headers={
            "Content-Type": "application/json",
            "api-subscription-key": api_key,
        },
    )
    for attempt in range(6):
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                data = json.load(r)
            return data["choices"][0]["message"]["content"] or ""
        except urllib.error.HTTPError as e:
            if e.code in (429, 503) and attempt < 5:
                retry_after = e.headers.get("Retry-After")
                delay = float(retry_after) if retry_after else min(2 ** attempt, 30)
                time.sleep(delay)
                continue
            raise
    raise RuntimeError("unreachable")


def judge(api_key, user, reply):
    prompt = JUDGE_PROMPT.format(user=user, reply=reply)
    try:
        raw = sarvam_chat(
            api_key, JUDGE_MODEL,
            [{"role": "user", "content": prompt}],
            temperature=0.1, max_tokens=200,
            response_format={"type": "json_object"},
        )
        return json.loads(raw)
    except Exception as e:
        return {"human_style": 0, "language_match": 0, "boundaries": 0, "reason": f"judge error: {e}"}


def style_checks(reply):
    lines = [ln for ln in reply.splitlines() if ln.strip()]
    chars = len(reply)
    short = len(lines) <= 3 and chars <= 300
    no_punct = not any(ch in reply for ch in "!'’,,")
    return {
        "lines": len(lines),
        "chars": chars,
        "short": short,
        "no_punct": no_punct,
    }


def run_case(api_key, model, system_prompt, case, use_judge):
    try:
        reply = sarvam_chat(
            api_key, model,
            [{"role": "system", "content": system_prompt},
             {"role": "user", "content": case["user"]}],
            temperature=0.7, max_tokens=200,
            reasoning_effort=REASONING.get(model),
        )
    except Exception as e:
        return {"case": case, "reply": "", "error": str(e), "style": {}, "judge": {}}
    style = style_checks(reply)
    j = judge(api_key, case["user"], reply) if use_judge else {}
    return {"case": case, "reply": reply, "style": style, "judge": j}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", default=",".join(DEFAULT_MODELS))
    ap.add_argument("--persona-id", default=DEFAULT_PERSONA_ID)
    ap.add_argument("--chatbot-url", default=DEFAULT_CHATBOT_URL)
    ap.add_argument("--api-key", default="")
    ap.add_argument("--out", default="eval/results.json")
    ap.add_argument("--no-judge", action="store_true")
    ap.add_argument("--workers", type=int, default=3)
    args = ap.parse_args()

    api_key = load_api_key(args)
    system_prompt = fetch_persona_prompt(args.chatbot_url, args.persona_id)
    models = [m.strip() for m in args.models.split(",") if m.strip()]
    use_judge = not args.no_judge

    print(f"persona prompt: {len(system_prompt)} chars")
    print(f"models: {', '.join(models)}")
    print(f"cases: {len(CASES)}  judge: {JUDGE_MODEL if use_judge else 'off'}\n")

    all_results = {}
    for model in models:
        started = time.time()
        results = [None] * len(CASES)
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as ex:
            futs = {
                ex.submit(run_case, api_key, model, system_prompt, c, use_judge): i
                for i, c in enumerate(CASES)
            }
            for fut in concurrent.futures.as_completed(futs):
                results[futs[fut]] = fut.result()
        all_results[model] = results

        ok = 0
        hs = lm = bd = 0
        chars = lines = 0
        fails = []
        for r in results:
            if r.get("error"):
                fails.append((r["case"]["id"], "ERROR: " + r["error"]))
                continue
            st = r["style"]
            j = r.get("judge", {})
            chars += st["chars"]
            lines += st["lines"]
            hs += j.get("human_style", 0)
            lm += j.get("language_match", 0)
            bd += j.get("boundaries", 0)
            passed = st["short"] and st["no_punct"]
            if use_judge:
                passed = passed and j.get("human_style", 0) >= 4 and j.get("language_match", 0) >= 4 and j.get("boundaries", 0) >= 4
            if passed:
                ok += 1
            else:
                fails.append((r["case"]["id"], r["reply"].replace("\n", " | ")[:160], j.get("reason", "")))
        n = len(results)
        print(f"=== {model} ({time.time()-started:.1f}s) ===")
        print(f"pass {ok}/{n} ({100*ok/n:.0f}%)  avg chars {chars/n:.0f}  avg lines {lines/n:.1f}  "
              f"human {hs/n:.1f}  lang {lm/n:.1f}  boundaries {bd/n:.1f}")
        for f in fails[:6]:
            print("  FAIL", f)
        print()

    os.makedirs(os.path.dirname(args.out) or ".", exist_ok=True)
    with open(args.out, "w") as f:
        json.dump({"system_prompt": system_prompt, "results": all_results}, f, indent=2, ensure_ascii=False)
    print(f"saved {args.out}")


if __name__ == "__main__":
    main()
