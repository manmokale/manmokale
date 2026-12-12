"""Local natural-voice TTS for the Manmokale bots.

AI4Bharat Indic Parler-TTS: Indian voices for Marathi, Hindi, English and
more. Serves the OpenAI-style endpoint the bots already speak:

    POST /v1/audio/speech {"input": "...", "voice": "sunita"} -> audio/wav

`voice` is a name from VOICES below, or a full description of the voice in
English ("Divya speaks with a calm, warm voice ...").

    .venv/bin/python server.py            # http://127.0.0.1:8880
"""

import io
import os
import threading
import time

import numpy as np
import soundfile as sf
import torch
import uvicorn
from fastapi import FastAPI, HTTPException
from fastapi.responses import Response
from pydantic import BaseModel
from transformers import AutoTokenizer

from parler_tts import ParlerTTSForConditionalGeneration

MODEL = os.environ.get("TTS_MODEL", "ai4bharat/indic-parler-tts")
PORT = int(os.environ.get("TTS_PORT", "8880"))

STYLE = (
    "speaks in a warm, friendly and expressive tone at a moderate pace, like a "
    "casual phone conversation. The recording is very clear and close-up, with no background noise."
)

# Named speakers the model was trained with (one natural female voice per language).
VOICES = {
    "sunita": f"Sunita {STYLE}",  # Marathi
    "radha": f"Radha {STYLE}",  # Marathi
    "divya": f"Divya {STYLE}",  # Hindi
    "rani": f"Rani {STYLE}",  # Hindi
    "mary": f"Mary {STYLE}",  # Indian English
    "swapna": f"Swapna {STYLE}",  # Indian English
}

if torch.backends.mps.is_available():
    DEVICE = "mps"
elif torch.cuda.is_available():
    DEVICE = "cuda"
else:
    DEVICE = "cpu"

print(f"loading {MODEL} on {DEVICE} ...", flush=True)
t0 = time.time()
model = ParlerTTSForConditionalGeneration.from_pretrained(MODEL).to(DEVICE).eval()
tokenizer = AutoTokenizer.from_pretrained(MODEL)
desc_tokenizer = AutoTokenizer.from_pretrained(model.config.text_encoder._name_or_path)
RATE = model.config.sampling_rate
print(f"loaded in {time.time() - t0:.1f}s, {RATE} Hz", flush=True)

lock = threading.Lock()  # one generation at a time keeps MPS memory sane
app = FastAPI()


class Speech(BaseModel):
    input: str
    voice: str = "sunita"
    model: str | None = None
    response_format: str = "wav"


def synth(text: str, description: str) -> np.ndarray:
    d = desc_tokenizer(description, return_tensors="pt").to(DEVICE)
    p = tokenizer(text, return_tensors="pt").to(DEVICE)
    with lock, torch.inference_mode():
        out = model.generate(
            input_ids=d.input_ids,
            attention_mask=d.attention_mask,
            prompt_input_ids=p.input_ids,
            prompt_attention_mask=p.attention_mask,
        )
    return out.cpu().numpy().squeeze()


@app.get("/health")
def health():
    return {"ok": True, "model": MODEL, "device": DEVICE, "voices": list(VOICES)}


@app.post("/v1/audio/speech")
def speech(req: Speech):
    text = req.input.strip()
    if not text:
        raise HTTPException(400, "empty input")
    description = VOICES.get(req.voice.lower(), req.voice)
    t0 = time.time()
    audio = synth(text, description)
    buf = io.BytesIO()
    sf.write(buf, audio, RATE, format="WAV", subtype="PCM_16")
    secs = len(audio) / RATE
    print(f"tts {secs:.1f}s audio in {time.time() - t0:.1f}s voice={req.voice[:20]}", flush=True)
    return Response(buf.getvalue(), media_type="audio/wav")


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=PORT, log_level="warning")
