"""Generate non-personal Mandarin, English and Cantonese samples with macOS voices."""
from pathlib import Path
import subprocess
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = {
    "zh": ("Tingting", "嗯，那个，我们明天下午三点，不对，四点半见吧。"),
    "mix": ("Tingting", "这个 project 我还没确认，先不要发给客户。"),
    "yue": ("Sinji", "我聽日應該係冇時間過嚟，唔好幫我改時間。"),
    "pause": ("Sinji", "我聽日呢，應該係，呃，冇時間過嚟，唔好幫我改時間。"),
    "en": ("Samantha", "Let's meet on Tuesday, sorry, Thursday. Please do not send the invite yet."),
    "report": ("Tingting", "嗯，我想说的就是，那个，报告我们已经写完了，写完了。但是预算还没确认，所以就是先不要发给客户，等明天下午四点半确认了，再发。"),
    "explanation": ("Tingting", "我觉得这次展览呢，第一阶段的场地已经选好了，选好了。但是现在海报还没有印好，就是印刷还在排队，而且而且志愿者名单还需要确认。等确认以后我们再通知大家。"),
}


def make(directory):
    directory.mkdir(exist_ok=True, parents=True)
    for name, (voice, text) in SAMPLES.items():
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"sample.wav"
            subprocess.run(["say", "-v", voice, "-o", str(path), "--data-format=LEI16@16000", text], check=True)
            with wave.open(str(path), "rb") as f:
                assert (f.getnchannels(), f.getsampwidth(), f.getframerate()) == (1, 2, 16000)
                pcm = f.readframes(f.getnframes())
                if len(pcm) < 32000 or not any(pcm):
                    raise ValueError("macOS failed to synthesize "+name)
                (directory/(name+".pcm")).write_bytes(pcm)
                print(name, round(len(pcm)/32000, 2), "seconds")


if __name__ == "__main__":
    make(ROOT/".build/samples")
