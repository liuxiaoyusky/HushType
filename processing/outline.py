"""Group a single dictation before editing. Only the renderer adds list numbers."""
import re

from .guard import item_language, text_blocks
from .repairs import QUOTED, has_revision


_ZH = "零一二三四五六七八九十"
_EN = "first second third fourth fifth sixth seventh eighth ninth tenth".split()
_NUM = r"[一二三四五六七八九十]|10|[1-9]"
_LABEL = re.compile(
    r"(?:^|(?<=[，,。！？；;：:、\n])|(?<=\.)(?=\s|第))\s*(?:(?:然[后後]呢?|[还還]有|跟住)[，, ]*)?"
    r"(?:"
    rf"第(?P<ordinal>{_NUM})(?![0-9一二三四五六七八九十百千年季度期版章次名天步轮輪星期周页頁排段行场場笔筆阶階位])"
    r"(?![个個](?:客[户戶]|版本|人|[项項]目|月|星期|[产產]品|孩子|文件)|[点點][\d零一二三四五六七八九])"
    r"(?:件事[情項项]?|[个個](?:[问問][题題]|事情|建[议議]|要求)?|[点點项項]|[樣样]嘢)?"
    r"(?:的[话話])?呢?(?:就?[是係])?"
    rf"|(?P<brief>{_NUM})[是係]"
    r"|(?P<pair>(?:另(?:外)?一?|[还還]有一|一)[个個](?:[问問][题題])?[是係])"
    rf"|(?P<digit>{_NUM})(?:、|[，,](?![0-9])|\.(?=\s))"
    r"|(?P<order>首先|其次|最[后後])"
    rf"|(?P<english>{'|'.join(_EN)})(?:ly)?(?=[,.:])"
    r")\s*[，,、:：]?\s*", re.I
)
_COUNT = re.compile(r"(?P<n>[二两兩三四五六七八九十几幾]|10|[2-9])"
                    r"(?:件事|[个個](?:事情?|[问問][题題]|任[务務]|要求|建[议議])|[項项]|(?<=[这這下有提说說讲講].)[点點]$)")
_HEAD = re.compile(r"^([^，,。！？；;：:\n]{1,40})[，,。；;：:]\s*")
_JOINER = re.compile(r"^(?:(?:另外|[还還]有|仲有)(?:一(?:件事|[个個]事情?))?(?:就?[是係])?|然[后後]|跟住|最[后後]|[并並]且|and\b)[，, ]*",re.I)
_BOUNDARY = re.compile(r"(?<=[，、；;。！？])|(?<=,)(?![0-9])|(?<=\.)\s+")
# Bare pauses need evidence of independent actions, not just consecutive clauses.
_ACTION = re.compile(
    r"^(?:(?:今天|明天|后天|後日|聽日|今日|今晚|明晚|(?:下|这|這)?(?:周|週|星期)[一二三四五六日天]|"
    r"上午|下午|早上|晚上|[0-9一二两兩三四五六七八九十]{1,3}[点點]半?|请|請|[帮幫]我|我们|我們|你|我|先|要|需要|记得|記得|[还還]要|[并並])\s*)*"
    r"(?:[买買取交订訂约約寄写寫做修付换換查找跑拿送领領办辦去接](?!的|得|到|了)|\b(?:buy|call|book|email|send|review|schedule|pick up)\b"
    r"|[给給].{1,12}(?:打[电電][话話]|[发發寄送])|把.{1,16}(?:[发發给給转轉寄送交])"
    r"|[开開][会會]|[发發][给給送]|整理|[确確][认認]|[联聯][系絡]|[预預][约約]|提醒|安排|提交|收集|完成|"
    r"准[备備]|準備|跟[进進]|[处處]理|更新|[检檢]查|核[对對]|修改|[优優]化|测试|測試|開發|开发|上线|上線|添加|[记記][录錄]|"
    r"清理|取消|支付|通知|打印|回复|回覆|[报報]名|[报報][销銷]|[见見]客户|打[电電][话話])",re.I
)
_DEPENDENT = re.compile(r"^(?:等|如果|只要|除非|因为|因為|所以|但|不过|不過|或者|或是|还是|還是|"
                        r"先[别別不]|不要|唔好|[没沒]有|[还還][没沒]|再|才|就|否则|否則|"
                        r"(?:and )?(?:if|until|unless|because|but|or|so that|then)\b)",re.I)


def _number(word):
    if word in ("两","兩"):
        return 2
    return int(word) if word.isdecimal() else _ZH.index(word)


def _label_number(m):
    if m["order"]:
        return {"首先":1,"其次":2,"最后":3,"最後":3}[m["order"]]
    if m["english"]:
        return _EN.index(m["english"].lower().removesuffix("ly"))+1
    if m["pair"]:
        return 1 if m["pair"].startswith("一") else 2
    return _number(m["ordinal"] or m["brief"] or m["digit"])


def _marked(text, labels):
    heading = text[:labels[0].start()].rstrip(" ，,。.:：；;")
    if re.fullmatch(r"(?:嗯|呃|那个|那個|嗰個|然后|然後|[Uu]m)?",heading):
        heading = ""
    items = []
    for i, m in enumerate(labels):
        n = _label_number(m)
        if m["pair"] and i == 1 and labels[0]["pair"]:
            n = 2
        end = labels[i+1].start() if i+1 < len(labels) else len(text)
        body = text[m.end():end].strip().rstrip(" ，,、;；")
        body = re.sub(r"[，,]然[后後]呢?$", "", body)
        body = re.sub(r"^(?:就[是係][，, ]*|(?:那个|那個|嗰個)[，,]\s*)+(?=\w)", "", body)
        if not body and i+1 < len(labels) and _label_number(labels[i+1]) == n:
            continue  # Spoken restart, e.g. “第一，第一就是……”.
        if n != len(items)+1 or not body:
            return None
        items.append(body)
    return heading,items


def _unmarked(text):
    heading = ""
    head = _HEAD.match(text)
    declared = head and (_COUNT.search(head[1]) or head[1].endswith(("清单","清單","待办事项","待辦事項","要做的")))
    if declared:
        heading, text = head[1], text[head.end():]
    elif match := re.match(r"^(?:明天|今天|后天|聽日|今日)(?:记得|記得|需要|要做的事[情]?)",text):
        heading, text = match[0], text[match.end():]
    if not heading and (has_revision(text) or re.search(r"如果|除非|要是|或者|还是|還是|例如|比如|https?://",text)):
        return None
    # Do not split the comma after a spoken connector into its own item.
    text = re.sub(r"(另外|[还還]有|然[后後]|跟住|仲有)[，, ]+(?=\w)",r"\1",text)
    if heading:
        # Short adjacent errands can arrive with no ASR pause between them.
        text = re.sub(r"^([买買][\u3400-\u9fff]{1,6}?)(?=[取拿寄]快[递遞]|[交缴繳][电電水网網][费費])",r"\1，",text)
    pieces = [p for p in _BOUNDARY.split(text) if p.strip()]
    items = []
    for part in pieces:
        body = part.strip()
        link = _JOINER.match(body)
        clause = body[link.end():] if link else body
        separate = (not items or (link and link[0].startswith(("另外","还有","還有","仲有")))
                    or (not _DEPENDENT.match(clause) and (
                        (_ACTION.match(clause) and (_ACTION.match(items[-1]) or heading))
                        or (declared and not link))))
        if separate and clause.rstrip(" ，,。;；、"):
            items.append(clause if items else body)
        elif items:
            items[-1] += part
    return heading,[item.rstrip(" ，,、;；") for item in items]


def plan(parts):
    """Return a heading (None for prose), plus independent editing units."""
    blocks = list(text_blocks(parts))
    plain = (None,blocks)
    if not blocks:
        return plain
    text = render(None,(t for t,_ in blocks))
    if QUOTED.search(text) or re.search(r"(?:他|她|佢|老板|老闆|客户|客戶)[说說講][，,：:]",text):
        return plain
    # Speakers sometimes finish their first point with “这是第一。第二，…”.
    tail = re.search(r"(?<=[，,。！？；;])\s*[这這][是係]?第[一1](?:[点點项項]|件事|[个個](?:[问問][题題])?)?"
                     r"[。；;，,]?\s*(?=第[二2])",text)
    if tail:
        head = _HEAD.match(text)
        start = head.end() if head and _COUNT.search(head[1]) else 0
        text = text[:start]+"第一，"+text[start:tail.start()]+text[tail.end():]
    if text.startswith("第") or _COUNT.search(text[:24]):
        text = re.sub(r"(?<=[\u3400-\u9fff])(?:然[后後])?(?=第[一二三四五六七八九十])", "，", text)
    labels = list(_LABEL.finditer(text))
    match = _marked(text,labels) if labels else _unmarked(text)
    if not match:
        return plain
    heading,items = match
    if not 2 <= len(items) <= 20 or any(len(item)>640 or not re.search(r"\w",item) for item in items):
        return plain
    count = _COUNT.search(heading)
    if count and count["n"] not in "几幾" and _number(count["n"]) != len(items):
        return plain
    return heading,[(item,item_language(item,blocks[0][1])) for item in items]


def render(heading, parts):
    if heading is not None:
        title = heading+(":\n" if heading.isascii() else "：\n") if heading else ""
        lines = []
        for i,item in enumerate(parts,1):
            if item.isascii() and re.match(r"^[a-z]+\s",item):
                item = item[0].upper()+item[1:]
            lines.append(f"{i}. {item}")
        return title+"\n".join(lines)
    text = ""
    for part in parts:
        if not part:
            continue
        if text and re.search(r"[a-zA-Z0-9.!?]$",text) and part[0].isascii():
            text += " "
        text += part
    return text
