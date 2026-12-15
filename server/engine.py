"""In-memory PCM -> ASR -> guarded, language-preserving edits."""
import asyncio
from array import array
import base64
import io
import json
import re
import struct
import wave
from processing import brief
from processing.guard import REVIEW, comparison, concise_prompt, editor_input, evaluate, finalize, needs_edit, prompt
from processing.outline import plan, render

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

async def tidy(http, raw, lang):
    baseline = finalize(raw, "", lang)
    if not needs_edit(baseline, raw):
        return baseline
    try:
        payload = editor_input(baseline)
        async def draft(system, timeout):
            return await chat(http, "editor", [
                {"role":"system", "content":system},
                {"role":"user", "content":payload}
            ], min(1200, 3*len(baseline)+32), timeout)
        candidate = await draft(prompt(baseline, lang), 8)
        text, review = evaluate(baseline, candidate, lang)
        # Never feed a rejected draft back to the model or retry a semantic veto.
        if text == baseline and isinstance(candidate, str) and candidate.strip() not in ("", baseline):
            fallback = concise_prompt(baseline, lang)
            if fallback:
                text, review = evaluate(baseline, await draft(fallback, 3), lang)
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

async def _brief_batch(http, batch):
    async def request(system, data, tokens, timeout):
        return await chat(http, "editor", [
            {"role":"system", "content":system},
            {"role":"user", "content":json.dumps(data, ensure_ascii=False)}
        ], tokens, timeout)
    try:
        draft = await request(brief.PROMPT, dict(enumerate(batch)), 1200, 8)
        pending = brief.validate(batch, draft)
        if pending:
            verdict = await request(brief.REVIEW, list(pending.values()), 32, 3)
            return brief.reviewed(batch, pending, verdict)
    except Exception:
        pass
    return batch


async def assemble(http, tasks):
    parts = await asyncio.gather(*tasks)
    if outline := brief.prepare(parts):
        groups = await asyncio.gather(*(_brief_batch(http, b) for b in outline.batches()))
        return outline.render(item for group in groups for item in group)
    heading, blocks = plan(parts)
    edited = await asyncio.gather(*(tidy(http, block, lang) for block, lang in blocks))
    return render(heading, edited)
