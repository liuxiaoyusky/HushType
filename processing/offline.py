"""Mac and home-server SenseVoice worker. Audio arrives only over stdin."""
import contextlib
import http.client
import json
import logging
import os
from pathlib import Path
import re
import sys
import struct
import time

ROOT = Path(__file__).resolve().parent
sys.path[:0] = [str(ROOT.parent), str(ROOT.parent/"vendor"), str(ROOT.parent/".build"/"vendor")]
from processing import runtime

os.environ.update(HF_HUB_OFFLINE="1", MODELSCOPE_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                  DO_NOT_TRACK="1", TOKENIZERS_PARALLELISM="false")
from processing.guard import REVIEW, comparison, editor_input, evaluate, finalize, needs_edit, prompt, text_blocks


def _post(route, payload, timeout, limit):
    conn = http.client.HTTPConnection("127.0.0.1", 11434, timeout=timeout)
    try:
        conn.request("POST",route,json.dumps(payload),{"Content-Type":"application/json"})
        response = conn.getresponse()
        if response.status == 200:
            raw = response.read(limit+1)
            if len(raw) <= limit:
                reply = json.loads(raw)
                if isinstance(reply,dict) and not any(reply.get(k) for k in ("remote_host","remote_model","error")):
                    return reply
    except (OSError, http.client.HTTPException, ValueError):
        pass
    finally:
        conn.close()
    return {}


def local_model(name, timeout=2):
    # A loopback Ollama can also serve cloud aliases. Check before sending text.
    info = _post("/api/show", {"model":name}, timeout, 2*1024*1024)
    return isinstance(info.get("model_info"),dict) and bool(info["model_info"])


def _chat(system, data, tokens, timeout):
    name = runtime.read(Path(sys.prefix))["ollama_model"]
    end = time.monotonic()+timeout
    if name == "off" or not local_model(name, min(timeout,2)):
        return ""
    remaining = end-time.monotonic()
    if remaining <= 0:
        return ""
    reply = _post("/api/chat", {"model":name, "stream":False, "think":False,
        "options":{"temperature":0, "num_ctx":4096, "num_predict":tokens}, "keep_alive":"3m",
        "messages":[{"role":"system","content":system},{"role":"user","content":data}]}, remaining, 65536)
    message = reply.get("message")
    if reply.get("done") is not True or reply.get("done_reason") == "length" or not isinstance(message,dict):
        return ""
    content = message.get("content")
    return content if isinstance(content,str) else ""


def edit(text, lang, deadline=None):
    baseline = finalize(text, "", lang)
    if not needs_edit(baseline):
        return baseline
    def remaining(limit):
        return limit if deadline is None else min(limit, deadline - time.monotonic())

    timeout = remaining(5 if len(baseline) < 30 else min(35, 10+len(baseline)//16))
    if timeout < 1:
        return baseline
    instruction = prompt(baseline, lang)
    if baseline.startswith(("我想说", "我想講")):
        instruction += ("\n删去开场白「我想说的就是、我想講」以及不必要的重复，不要把它们改写成观点。"
                        "只保留原文里有的态度，禁止添加示例中的词。不得添加「我觉得」或「应该」。数字和标点格式跟随原文。")
    candidate = _chat(instruction, editor_input(baseline), min(1200, 3*len(baseline)+32), timeout)
    proposed, review = evaluate(baseline, candidate, lang)
    if not review:
        return proposed
    timeout = remaining(10)
    if timeout < 1:
        return baseline
    answer = _chat(REVIEW, comparison(baseline, proposed), 5, timeout)
    return proposed if isinstance(answer, str) and answer.strip() == "OK" else baseline


class FunASR:
    def __init__(self, folder):
        runtime.require_files(folder, "funasr")
        from funasr import AutoModel
        path = str(folder/"funasr")
        self.model = AutoModel(model=path, model_path=path, device="cpu", ncpu=2,
                               disable_update=True, disable_pbar=True, trust_remote_code=False)

    def recognize(self, samples):
        result = self.model.generate(input=samples, fs=16000, language="auto", use_itn=True,
                                     batch_size=1, cache={}, disable_pbar=True)
        if not result:
            return "", "auto"
        text = result[0]["text"].strip()
        tag = re.match(r"<\|(zh|yue|en|ja|ko|nospeech)\|>", text)
        lang = tag[1] if tag else "auto"
        if lang == "nospeech":
            return "", "auto"
        return re.sub(r"^(?:<\|[^|<>]{1,40}\|>)+", "", text).strip(), lang


def load(asr=None):
    path = Path(sys.prefix)
    if (asr or runtime.read(path)["asr"]) == "funasr":
        return FunASR(path)
    runtime.require_files(path, "sherpa")
    import sherpa_onnx
    return sherpa_onnx.OfflineRecognizer.from_sense_voice(
        model=str(path/"model.int8.onnx"), tokens=str(path/"tokens.txt"),
        provider="cpu", language="auto", num_threads=2, use_itn=True,
    )


def segment_length(samples):
    """Let SenseVoice detect a new language after a natural pause."""
    import numpy as np
    if len(samples) < 2 * 16000:
        return len(samples)
    window = samples[:24 * 16000]
    levels = np.max(np.abs(window[:len(window)//320*320]).reshape(-1, 320), axis=1)
    threshold = min(0.02, max(0.005, np.quantile(levels, 0.1) * 1.8))
    quiet = levels < threshold
    for start, stop in np.flatnonzero(np.diff(np.r_[False, quiet, False])).reshape(-1, 2):
        if start >= 50 and stop-start >= 25 and stop*320 + 4000 < len(samples):
            return int((start+stop)*160)
    if len(samples) <= 24*16000:
        return len(samples)
    # Continuous speech still needs a bounded segment.
    levels = np.abs(samples[17*16000:23*16000]).reshape(-1,3200).mean(axis=1)
    return 17*16000 + int(levels.argmin())*3200 + 1600


def run(model, blob, budget=100):
    import numpy as np
    # Reserve time to return the recognized words before the Mac's 125 s worker timeout.
    deadline = time.monotonic() + budget
    if len(blob) % 2 or len(blob) > 16000*2*300:
        raise ValueError("invalid audio")
    samples = np.frombuffer(blob, dtype="<i2").astype(np.float32) / 32768
    output = []
    while len(samples) > 2400:
        end = segment_length(samples)
        chunk, samples = samples[:end], samples[end:]
        if np.max(np.abs(chunk)) < 0.002:
            continue
        if isinstance(model, FunASR):
            text, lang = model.recognize(chunk)
            if text:
                output.append((text, lang))
            continue
        stream = model.create_stream()
        stream.accept_waveform(16000, chunk)
        model.decode_stream(stream)
        result = stream.result
        if result.text.strip():
            output.append((result.text.strip(), result.lang.strip("<|>")))
    return " ".join(edit(block, lang, deadline) for block, lang in text_blocks(output))


def serve(output, budget=100):
    model = load()
    source = sys.stdin.buffer
    while header := source.read(4):
        size, = struct.unpack("!I", header)
        if size > 16000*2*300 or size % 2:
            return
        pcm = source.read(size)
        if len(pcm) != size:
            return
        text = run(model, pcm, budget).encode("utf-8")
        output.write(struct.pack("!I", len(text)) + text)
        output.flush()
        del pcm, text


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    output = sys.stdout.buffer
    with contextlib.redirect_stdout(sys.stderr):
        if "--check" in sys.argv:
            load()
            name = runtime.read(Path(sys.prefix))["ollama_model"]
            status = "off" if name == "off" else "local" if local_model(name) else "unavailable (basic cleanup only)"
            output.write(f"ASR ready | Ollama: {status}\n".encode())
        elif "--worker" in sys.argv:
            serve(output, budget=23 if "--home" in sys.argv else 100)
        else:
            output.write(run(load(), sys.stdin.buffer.read(16000 * 2 * 300 + 1)).encode("utf-8"))
