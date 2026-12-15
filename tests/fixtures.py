"""Only local macOS 'say' output. Never pass personal recordings to the probes."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LISTS = {
    "list_tasks": "明天有三件事：\n1. 整理合同。\n2. 确认预算。\n3. 预约会议室。",
    "list_actions": "明天记得：\n1. 买牛奶。\n2. 取快递。\n3. 给妈妈打电话。",
    "list_changes": "有两件事：\n1. 下午四点半开会。\n2. 预算还没确认，先别发给客户，等我确认。",
    "list_issues": "现在有两个问题：\n1. 登录很慢。\n2. 图片打不开。",
    "list_post": "1. 登录还是很慢。\n2. 图片加载失败。",
    "list_yue": "有兩件事：\n1. 聽日約阿明食飯。\n2. 記得交報告。",
    "list_en": "1. Call Alice.\n2. Review the budget.\n3. Book the meeting room.",
    "list_natural": "1. 先把合同发给小王。\n2. 帮我订一下明天的车票。\n3. 提醒小李下午开会。",
}
KINDS = ("zh","mix","yue","en","pause","silence","long","report","explanation",
         "decision","schedule","pilot","change_en","change_yue","opinion","recipient","launch","meeting",*LISTS)


def sample(name):
    if name == "silence":
        return bytes(32000)
    if name == "long":
        return bytes(14000).join(sample(kind) for kind in ("zh","mix","yue","en")*2)
    if name not in KINDS:
        raise ValueError("unknown synthetic example")
    return (ROOT/".build/samples"/(name+".pcm")).read_bytes()


def check(name, text):
    if name in LISTS:
        if name == "list_changes":
            text = text.replace("下午4点半","下午四点半")
        assert text == LISTS[name], name
        return
    if name == "decision":
        assert text == "预算还没确认，先别发给客户，等我确认。"
        return
    if name == "opinion":
        assert text == "预算还没确认，我觉得先别发给客户，等我确认。"
        return
    if name == "recipient":
        assert text == "先别给小李发报告，等我确认。"
        return
    if name == "launch":
        assert text == "测试还没做完，我觉得我们先别上线，等测试通过。"
        return
    if name == "meeting":
        assert text in ("我们周四下午三点开会。", "我们周四下午3点开会。")
        return
    if name == "schedule":
        assert "周五" in text and "地点不变" in text and "周三" not in text
        return
    if name == "pilot":
        assert text.count("小范围") == 1
        assert all(word in text for word in ("我觉得", "效果", "决定", "推广"))
        assert "要不要" in text or "是否" in text
        return
    if name == "change_en":
        assert "draft" in text and "Bob" in text and "Alice" not in text
        return
    if name == "change_yue":
        assert "後日開會" in text and "地點唔使改" in text and "聽日" not in text
        return
    if name == "silence":
        assert not text
        return
    if name == "report":
        assert all(word in text for word in ("报告", "预算", "还没", "先不要", "客户", "明天下午"))
        assert "四点半" in text or "4点半" in text.replace(" ", "")
        assert "我觉得" not in text and text.count("写完") == 1
        return
    if name == "explanation":
        assert all(word in text for word in ("我觉得", "展览", "第一阶段", "场地", "还没", "海报", "志愿者", "确认", "通知"))
        assert "而且而且" not in text and text.count("选好") == 1
        assert ("已选好" in text or "选好了" in text) and not any(w in text for w in ("没选好", "未选好", "没选定"))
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
