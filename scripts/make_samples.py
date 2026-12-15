"""Generate non-personal Mandarin, English and Cantonese samples with macOS voices."""
from pathlib import Path
import subprocess
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = {
    "list_tasks": ("Tingting", "明天有三件事。第一，整理合同。第二，确认预算。第三，预约会议室。"),
    "list_actions": ("Tingting", "明天记得买牛奶，取快递，还有给妈妈打电话。"),
    "list_changes": ("Tingting", "有两件事。第一，下午三点，不对，四点半开会。第二，预算还没确认，先别发给客户，等我确认。"),
    "list_issues": ("Tingting", "现在有两个问题，一个是登录很慢，另一个是图片打不开。"),
    "list_post": ("Tingting", "登录还是很慢。这第一。第二，图片加载失败。"),
    "list_yue": ("Sinji", "有兩件事，第一，聽日約阿明食飯。第二，記得交報告。"),
    "list_en": ("Samantha", "First, call Alice. Second, review the budget. Third, book the meeting room."),
    "list_natural": ("Tingting", "先把合同发给小王，然后帮我订一下明天的车票，另外提醒小李下午开会。"),
    "decision": ("Tingting", "今天就发给客户。预算还没确认。算了，先别发，等我确认。"),
    "opinion": ("Tingting", "我觉得今天就发给客户。预算还没确认。算了，先别发，等我确认。"),
    "recipient": ("Tingting", "今天给小李发报告，算了，先别发，等我确认。"),
    "launch": ("Tingting", "我觉得我们先上线吧。测试还没做完。算了，先别上线，等测试通过。"),
    "meeting": ("Tingting", "我们周三上午十点开会，不对，改到周四下午三点。"),
    "schedule": ("Tingting", "时间先定周三，地点不变。等一下，时间改成周五。"),
    "pilot": ("Tingting", "那个，我觉得就是说，我们可以先做一个小范围的测试，先小范围试一下，看看效果怎么样，然后再决定要不要推广。"),
    "change_en": ("Samantha", "Send the draft to Alice. Actually, send it to Bob instead."),
    "change_yue": ("Sinji", "聽日開會，講錯，改做後日開會。地點唔使改。"),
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
