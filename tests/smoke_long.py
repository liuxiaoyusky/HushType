"""Synthetic long dictation. No microphone, history or real chat data."""
import asyncio
from array import array
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import wave


SPEECH = (
    "我觉得这个下载页面上信息块太多了，然后就是，我也没看懂，我也没看懂。"
    "那个连接 AI 助手自动提醒更新，到底是什么意思？"
    "我觉得这些配置不应该放在 Skill 的下载页面。"
    "现在打开页面还要去看每一个选项是什么意思，看完以后，还是不知道应该点哪里。我的建议是精简下载页面，把更新配置从这里移走。"
    "我希望整个更新流程对用户来说是无感的，用户应该不用管这些配置。"
    "我的意思是，第一次下载的时候就安装更新工具，不对，就是第一次使用 Skill Hub 的时候，自动安装负责检查更新的工具。"
    "然后呢，以后每次使用 Skill Hub 的时候。都自动检查有没有新版本。"
    "如果有新版本，就提供一条可以一键复制的提示词，让 AI 助手完成更新。"
    "我觉得这样就够了。更新的时候，用户只需要确认一下就可以了，剩下的事情交给助手去做。"
    "不要搞，不要搞手动更新，不要让用户再去手动下载新版本。"
)


def synthesize():
    samples = array("h")
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory)/"speech.wav"
        for part in re.split(r"(Skill(?: Hub)?|AI)", SPEECH):
            english = part.isascii()
            voice, speed = ("Samantha", "145") if english else ("Tingting", "100")
            subprocess.run(["say", "-v", voice, "-r", speed, "-o", str(path),
                            "--data-format=LEI16@16000", part.strip()], check=True, timeout=45)
            with wave.open(str(path), "rb") as f:
                assert (f.getnchannels(), f.getframerate(), f.getsampwidth()) == (1, 16000, 2)
                segment = array("h", f.readframes(f.getnframes()))
            start = next(i for i,v in enumerate(segment) if abs(v)>145)
            end = next(i for i,v in enumerate(reversed(segment)) if abs(v)>145)
            samples += segment[max(0, start-400):len(segment)-max(0, end-800)]
    assert 85 * 16000 <= len(samples) <= 105 * 16000
    # Extend natural pauses to exercise a 105-second stream without changing pitch.
    pauses = []
    for i in range(16000, len(samples)-16000, 1600):
        if (not pauses or i-pauses[-1] > 48000) and max(map(abs, samples[i:i+1600])) < 100:
            pauses.append(i)
    assert pauses
    extra = max(0, 105*16000-len(samples))
    for n, i in reversed(list(enumerate(pauses))):
        samples[i:i] = array("h", [0]) * (extra//len(pauses) + (n < extra%len(pauses)))
    return samples.tobytes()


async def online(pcm):
    from aiohttp import ClientSession
    from server import engine
    async with ClientSession(trust_env=False) as http:
        parts = []
        while len(pcm) > 24 * engine.BPS:
            cut = engine.cut(pcm)
            parts.append(await engine.recognize(http, pcm[:cut]))
            pcm = pcm[cut:]
        parts.append(await engine.recognize(http, pcm))
        start = time.monotonic()
        result = await engine.assemble(http, [asyncio.sleep(0, result=p) for p in parts])
        print("editor seconds", round(time.monotonic()-start, 2))
        return result


if __name__ == "__main__":
    if sys.argv[1:] == ["--synthesize"]:
        sys.stdout.buffer.write(synthesize())
        sys.exit()
    pcm = sys.stdin.buffer.read()
    print("audio seconds", round(len(pcm)/32000, 2))
    if sys.argv[1:] == ["--online"]:
        start = time.monotonic()
        text = asyncio.run(online(pcm))
    else:
        from processing import offline
        model = offline.load()
        start = time.monotonic()
        text = offline.run(model, pcm)
    print("processing seconds", round(time.monotonic()-start, 2))
    terms = re.sub(r"\s+", "", text).lower()
    for term in ("太多", "ai助手", "下载页面",
                 "第一次使用skillhub", "自动安装", "每次使用skillhub", "自动检查", "提示词", "一键", "手动", "无感"):
        assert term in terms, "missing " + term
    for term in ("第一次下载", "自动更新", "我也没看懂我也没看懂", "不对，就是", "不要搞，不要搞"):
        assert term not in terms, "unexpected " + term
    assert text.count("我也没看懂") <= 1 and "\n\n" in text
    assert not re.search(r"(?m)^(?:- |\d+\. |目前的问题|优化建议|核心诉求)", text)
    assert "AI" in text.split("\n\n")[0]
    print("long feedback passed, characters", len(text))
