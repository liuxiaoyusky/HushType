"""Only local macOS 'say' output. Never pass personal recordings to the probes."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KINDS = ("zh","mix","yue","en","pause","silence","long","report","explanation")


def sample(name):
    if name == "silence":
        return bytes(32000)
    if name == "long":
        return bytes(14000).join(sample(kind) for kind in ("zh","mix","yue","en")*2)
    if name not in KINDS:
        raise ValueError("unknown synthetic example")
    return (ROOT/".build/samples"/(name+".pcm")).read_bytes()


def check(name, text):
    if name == "silence":
        assert not text
        return
    if name == "report":
        assert all(word in text for word in ("报告", "预算", "还没", "先不要", "客户", "明天下午"))
        assert "四点半" in text or "4点半" in text.replace(" ", "")
        assert "我觉得" not in text and text.count("写完") == 1
        return
    if name == "explanation":
        assert all(word in text for word in ("我觉得", "展览", "第一阶段", "还没", "海报", "志愿者", "确认", "通知"))
        assert "而且而且" not in text and text.count("选好了") == 1
        return
    expected = {
        "zh": ("明天", "四点半"),
        "mix": ("这个", "project", "还没", "不要", "客户"),
        "en": ("Thursday", "do not send"),
        "yue": ("聽日", "冇", "唔好", "時間"),
    }
    if name == "pause":
        name = "yue"
    for k in (expected.keys() if name == "long" else [name]):
        for token in expected[k]:
            if text.count(token) < (2 if name == "long" else 1):
                raise AssertionError(f"{name}: missing {k} marker {token}")
    assert not any(word in text for word in ("三点","3点","Tuesday","今日","不冇"))
