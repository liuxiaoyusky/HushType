"""Mac-only SenseVoice worker. Bounded in-memory utterances arrive over stdin."""
import contextlib
import http.client
import json
import logging
import os
from pathlib import Path
import sys
import struct
import time

ROOT = Path(__file__).resolve().parent
sys.path[:0] = [str(ROOT.parent), str(ROOT.parent/"vendor"), str(ROOT.parent/".build"/"vendor")]
os.environ.update(HF_HUB_OFFLINE="1", MODELSCOPE_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                  DO_NOT_TRACK="1", TOKENIZERS_PARALLELISM="false")
from processing import brief
from processing.guard import REVIEW, comparison, editor_input, evaluate, finalize, needs_edit, prompt
from processing.outline import plan, render


def _chat(system, data, tokens, timeout):
    # Explicit loopback, no system proxy or redirects. Never pull a missing model.
    conn = http.client.HTTPConnection("127.0.0.1", 11434, timeout=timeout)
    try:
        body = json.dumps({"model":"qwen3.5:9b", "stream":False, "think":False,
            "options":{"temperature":0, "num_ctx":4096, "num_predict":tokens}, "keep_alive":"3m",
            "messages":[{"role":"system","content":system},{"role":"user","content":data}]})
        conn.request("POST","/api/chat",body,{"Content-Type":"application/json"})
        response = conn.getresponse()
        if response.status == 200:
            reply = json.loads(response.read(65536))
            if reply.get("done_reason") != "length":
                return reply["message"]["content"]
    except (OSError, http.client.HTTPException, KeyError, ValueError, TypeError, AttributeError):
        pass
    finally:
        conn.close()
    return ""


def edit(text, lang, deadline=None):
    baseline = finalize(text, "", lang)
    if not needs_edit(baseline, text):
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
    else:
        instruction += ("\n优先删除多余的词句，尽量用原句中的词。保留全部含否定的原话，例如「要不要、保存不了、没有反应」，不要替换同义词。"
                        "保留原来的空格、数字、人称、标点风格。只输出精炼后的结果。")
    candidate = _chat(instruction, editor_input(baseline), min(1200, 3*len(baseline)+32), timeout)
    proposed, review = evaluate(baseline, candidate, lang)
    if not review:
        return proposed
    timeout = remaining(10)
    if timeout < 1:
        return baseline
    answer = _chat(REVIEW, comparison(baseline, proposed), 5, timeout)
    return proposed if isinstance(answer, str) and answer.strip() == "OK" else baseline


def load():
    import sherpa_onnx
    path = Path(os.environ.get("HUSH_MODEL_DIR", sys.prefix))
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


def run(model, blob):
    import numpy as np
    # Reserve time to return the recognized words before the Mac's 125 s worker timeout.
    deadline = time.monotonic() + 100
    if len(blob) % 2 or len(blob) > 16000*2*300:
        raise ValueError("invalid audio")
    samples = np.frombuffer(blob, dtype="<i2").astype(np.float32) / 32768
    output = []
    while len(samples) > 2400:
        end = segment_length(samples)
        chunk, samples = samples[:end], samples[end:]
        if np.max(np.abs(chunk)) < 0.002:
            continue
        stream = model.create_stream()
        stream.accept_waveform(16000, chunk)
        model.decode_stream(stream)
        result = stream.result
        if result.text.strip():
            output.append((result.text.strip(), result.lang.strip("<|>")))
    return assemble(output, deadline)


def _brief_batch(batch, deadline):
    def remaining(limit):
        return limit if deadline is None else min(limit, deadline - time.monotonic())
    timeout = remaining(min(35, 10+sum(map(len, batch))//16))
    if timeout < 1:
        return batch
    draft = _chat(brief.PROMPT, json.dumps(dict(enumerate(batch)), ensure_ascii=False), 1200, timeout)
    pending = brief.validate(batch, draft)
    timeout = remaining(10)
    if not pending or timeout < 1:
        return batch
    verdict = _chat(brief.REVIEW, json.dumps(list(pending.values()), ensure_ascii=False), 32, timeout)
    return brief.reviewed(batch, pending, verdict)


def assemble(parts, deadline):
    if outline := brief.prepare(parts):
        return outline.render(item for b in outline.batches() for item in _brief_batch(b, deadline))
    heading, blocks = plan(parts)
    return render(heading, (edit(block, lang, deadline) for block, lang in blocks))


def serve(output):
    model = load()
    source = sys.stdin.buffer
    while header := source.read(4):
        size, = struct.unpack("!I", header)
        if size > 16000*2*300 or size % 2:
            return
        pcm = source.read(size)
        if len(pcm) != size:
            return
        text = run(model, pcm).encode("utf-8")
        output.write(struct.pack("!I", len(text)) + text)
        output.flush()
        del pcm, text


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    output = sys.stdout.buffer
    with contextlib.redirect_stdout(sys.stderr):
        if "--worker" in sys.argv:
            serve(output)
        else:
            output.write(run(load(), sys.stdin.buffer.read(16000 * 2 * 300 + 1)).encode("utf-8"))
