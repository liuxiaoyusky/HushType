"""In-memory PCM -> ASR -> guarded, language-preserving edits."""
import asyncio
from array import array
import base64
import io
import re
import struct
import wave
from processing.guard import REVIEW, comparison, editor_input, evaluate, finalize, needs_edit, prompt, text_blocks

RATE = 16000
BPS = 2 * RATE
MAX_SECONDS = 300
LANGS = {"cantonese": "yue", "chinese": "zh", "english": "en"}

_QUOTED = re.compile(r'“[^”]*”|「[^」]*」|『[^』]*』|"[^"]*"|‘[^’]*’|(?:^|(?<=\s))\x27[^\x27]*\x27')

# These sounds only justify replaying the audio. Text alone cannot distinguish
# an English subscription name from an instruction to look more closely.
_PLAN_SOUND = re.compile(
    r"(?P<lead>头杆|頭桿)?靠近看(?!看)"
    r"|(?<![a-z0-9_-])(?:卡丁|扣丁|carding|cording|poaching|putting|calling|coating)\s*plan(?![a-z0-9_-])",
    re.I,
)
_PLAN_CONTEXT = re.compile(
    r"额度|額度|用量|用咗[几幾]多|用了多少|[试試][用下]|订阅|訂閱|续费|續費|重置|开通|開通|套餐"
    r"|(?<![a-z])(?:token|API)(?![a-z])", re.I
)


def _plan_ambiguity(text):
    match = _PLAN_SOUND.search(text)
    if not match or not re.search(r"[\u3400-\u9fff]", text):
        return None
    if _QUOTED.search(text) or re.search(r"://|www\.|@|`", text, re.I):
        return None
    sound = match[0].lower()
    before = text[:match.start()].rstrip()
    if match["lead"] and before and not before.endswith(("个", "個")):
        return None
    if sound == "靠近看" and not re.search(r"(?<![们們哋])[一二两兩三四五六七八九十几幾\d][个個]$", before):
        return None
    if sound.startswith("calling") and re.search(r"[电電][话話]|通[话話]|[话話][费費]", text):
        return None
    if sound.startswith(("靠近看", "calling", "putting", "coating")) and not _PLAN_CONTEXT.search(text):
        return None
    return match


def _confirm_plan(text, match, replay):
    # The ASR can switch sentence-final period style when it hears English.
    if text.endswith(("。", ".")) and replay.endswith(("。", ".")):
        replay = replay[:-1] + text[-1]
    before, after = text[:match.start()].rstrip(), text[match.end():].lstrip()
    if not replay.startswith(before) or not replay.endswith(after):
        return text
    term = replay[len(before):len(replay)-len(after)].strip(" ").lower()
    # Never introduce "token" unless the first pass heard its syllables too.
    if term == "coding plan" or (match["lead"] and term == "token coding plan"):
        return replay
    return text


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

async def _transcribe(http, pcm, timeout, context=""):
    audio = base64.b64encode(wav_data(pcm)).decode("ascii")
    messages = [{"role":"user","content":[
        {"type":"audio_url","audio_url":{"url":"data:audio/wav;base64,"+audio}}
    ]}]
    if context:
        messages.insert(0, {"role":"system", "content":context})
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
    match = _plan_ambiguity(text)
    if match:
        try:
            replay, _ = await _transcribe(http, pcm, min(timeout, 3), "coding plan")
            confirmed = _confirm_plan(text, match, replay)
            # Coating is a distinct technical term. A hint alone is too weak.
            if confirmed != text and match[0].lower().startswith("coating"):
                audio = await asyncio.to_thread(_resample, pcm, 105)
                unprompted, _ = await _transcribe(http, audio, min(timeout, 3))
                if _confirm_plan(text, match, unprompted) != confirmed:
                    return text, lang
            text = confirmed
        except Exception:
            pass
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
    if not needs_edit(baseline):
        return baseline
    try:
        candidate = await chat(http, "editor", [
            {"role":"system", "content":prompt(baseline, lang)},
            {"role":"user", "content":editor_input(baseline)}
        ], min(1200, 3*len(baseline)+32), 8)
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

async def assemble(http, tasks):
    parts = await asyncio.gather(*tasks)
    blocks = text_blocks(parts)
    return join_text(await asyncio.gather(*(tidy(http, block, lang) for block, lang in blocks)))

def join_text(parts):
    text = ""
    for part in parts:
        if not part:
            continue
        if text and re.search(r"[a-zA-Z0-9.!?]$",text) and part[0].isascii():
            text += " "
        text += part
    return text
