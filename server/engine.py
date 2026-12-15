"""In-memory PCM -> ASR -> guarded, language-preserving edits."""
import asyncio
from array import array
import base64
import io
import re
import struct
import wave
from . import draft_context
from processing.guard import REVIEW, comparison, editor_input, evaluate, finalize, needs_edit, prompt, text_blocks

RATE = 16000
BPS = 2 * RATE
MAX_SECONDS = 300
LANGS = {"cantonese": "yue", "chinese": "zh", "english": "en"}

def wav_data(pcm):
    out = io.BytesIO()
    with wave.open(out, "wb") as f:
        f.setparams((1, 2, RATE, 0, "NONE", ""))
        f.writeframes(pcm)
    return out.getvalue()

def cut(pcm):
    """Prefer a pause in the last few seconds; never split an Int16."""
    start = 17 * BPS
    window = BPS // 5
    def energy(i):
        return sum(abs(x[0]) for x in struct.iter_unpack("<h", pcm[i:i+window]))
    return min(range(start, 23*BPS, window), key=energy) + window//2

def split_result(result):
    result = result.strip()
    header, marker, text = result.partition("<asr_text>")
    if marker:
        lang = LANGS.get(header.removeprefix("language ").strip().lower(), "auto")
        return text.strip(), lang
    return result, "auto"

async def chat(http, model, messages, tokens, timeout):
    async with http.post(f"http://{model}:8000/v1/chat/completions", json={
        "model": model, "messages": messages, "temperature": 0,
        "max_tokens": tokens, "stream": False,
    }, timeout=timeout) as response:
        response.raise_for_status()
        answer = (await response.json())["choices"][0]
        if answer["finish_reason"] == "length":
            raise ValueError("truncated")
        return answer["message"]["content"]

async def _transcribe(http, pcm, timeout):
    audio = base64.b64encode(wav_data(pcm)).decode("ascii")
    messages = [{"role":"user","content":[
        {"type":"audio_url","audio_url":{"url":"data:audio/wav;base64,"+audio}}
    ]}]
    answer = await chat(http, "asr", messages, 512, timeout)
    return split_result(answer)

def _resample(pcm, percent):
    samples = array("h", pcm)
    out = array("h")
    for offset in range(0, (len(samples)-1)*100, percent):
        i, r = divmod(offset, 100)
        out.append((samples[i]*(100-r) + samples[i+1]*r)//100)
    return out.tobytes()

async def recognize(http, pcm, timeout=24):
    if len(pcm) < BPS // 6 or not any(pcm):
        return "", "auto"
    text, lang = await _transcribe(http, pcm, timeout)
    # A hesitating Cantonese speaker can get a spurious Mandarin negation.
    # Require both independent speed variants to hear the same pause and
    # agree on every other character. Never remove a negation on text alone.
    pause = re.sub(r"([系係])不(?=冇)", r"\1，", text)
    if lang == "yue" and pause != text:
        try:
            for speed in (95, 105):
                audio = await asyncio.to_thread(_resample, pcm, speed)
                if await _transcribe(http, audio, 3) != (pause, lang):
                    return text, lang
            return pause, lang
        except Exception:
            pass
    return text, lang

async def tidy(http, raw, lang, *, context=""):
    baseline = finalize(raw, "", lang)
    if not needs_edit(baseline):
        return baseline
    try:
        system, body = draft_context.editor_request(prompt(baseline, lang), editor_input(baseline), context)
        candidate = await chat(http, "editor", [
            {"role":"system", "content":system},
            {"role":"user", "content":body}
        ], min(1200, 3*len(baseline)+32), 8)
        if draft_context.copied(context, baseline, candidate):
            return baseline
        text, review = evaluate(baseline, candidate, lang)
        if not review:
            return text
        answer = await chat(http, "editor", [
            {"role":"system", "content":REVIEW},
            {"role":"user", "content":comparison(baseline, text)}
        ], 5, 3)
        if isinstance(answer, str) and answer.strip() == "OK":
            return text
    except Exception:
        # An outage or truncated reply must never replace the speaker's words.
        pass
    return baseline

async def assemble(http, tasks, *, context=""):
    parts = await asyncio.gather(*tasks)
    if context:
        parts = [(draft_context.spelling(text, context), lang) for text, lang in parts]
    blocks = text_blocks(parts)
    hints = {"context": context} if context else {}
    return join_text(await asyncio.gather(*(tidy(http, block, lang, **hints) for block, lang in blocks)))

def join_text(parts):
    text = ""
    for part in parts:
        if not part:
            continue
        if text and re.search(r"[a-zA-Z0-9.!?]$",text) and part[0].isascii():
            text += " "
        text += part
    return text
