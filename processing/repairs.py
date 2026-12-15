"""Resolve only corrections grounded in the utterance, before checking model edits."""
import re


_RESTART = re.compile(
    r"(?P<part>我[觉覺]得|我[认認][为為]|我[们們]|[这這那嗰呢][个個]|"
    r"我们可以|我想[说講]|[应應][该該]|可能|其[实實]|就[是係]|是不是|[我它他她][还還]是[会會])"
    r"(?:[，,、 ]*(?P=part))+"
)
_ECHO = re.compile(r"([\u3400-\u9fff]{3,28})(?:[，, ]+\1)+(?=[，,。！？；]|$)")
_EN_ECHO = re.compile(r"\b(I think|I believe|I guess|(?:I|we|you|they) (?:should|could|can|will|need to|want to|have to))"
                      r"(?:,\s+\1)+\b", re.I)
_CUE = (r"[ \t]*[，,。]?[ \t]*(?:(?:哦|啊|噢|等一下|等等)[，, ]*)?"
        r"(?:我?(?:剛才|刚才|剛剛|刚刚)?我?(?:[说說][错錯]了?|講錯咗?|讲错了?)|"
        r"不[对對]|唔啱|唔係[，,]|哦不|噢不|我改一下|我重[說说]一下|改[成到為为做])"
        r"[，, \t]*(?:[还還]是|[应應][该該]是|改[到成為为做]|改一下[，, ]*|是)?[ \t]*")
_DAY = (r"(?<![上下这這本今大])(?:(?:上上?|下下?|这|這|本|今)?(?:星期|周|週|禮拜|礼拜)[一二三四五六日天]"
        r"|今天|明天|大?[后後]天|今日|聽日|後日|今晚|明晚|(?:上上?|下下?|这|這|本)[周週](?![一二三四五六日天]))")
_NUMBER = r"零〇一二兩两三四五六七八九十"
_HOUR = (rf"(?<![有第共0-9{_NUMBER}])(?:[0-9]{{1,2}}|[{_NUMBER}]{{1,3}})[點点]"
         rf"(?:半|鐘|钟|(?:[0-9]{{1,2}}|[{_NUMBER}]{{1,3}})分)?(?![半鐘钟0-9{_NUMBER}])")
_PERIOD = r"上午|下午|中午|晚上|早上|朝早|晏晝|夜晚"
_NOT_CONTRAST = r"(?![ \t]*(?:也|都|又|同樣|同样|才|更|呢?[？?]|不|没|沒|未|唔|[还還][有要]|太早|太晚))"
_TIME = re.compile(rf"(?P<before>{_PERIOD})?{_HOUR}{_CUE}"
                   rf"(?P<after>{_PERIOD})?(?P<hour>{_HOUR}){_NOT_CONTRAST}")
_DATE = re.compile(rf"{_DAY}(?:再)?(?P<verb>[\u3400-\u9fff]{{1,7}})?{_CUE}"
                   rf"(?P<final>{_DAY}(?(verb)(?P=verb))){_NOT_CONTRAST}")
_CLOCK = rf"(?:{_PERIOD}){_HOUR}"
_MOVED = re.compile(rf"{_DAY}(?P<clock>{_CLOCK})?(?P<event>(?:去|到|飞往|飛往|出发|出發|开会|開會|见面|見面|交稿|出差)"
                    rf"[\u3400-\u9fff]{{0,6}})[，,。](?:哦|噢)?(?:不对|不對|[说說][错錯]了|講錯)?"
                    rf"[，, ]*改[到成為为做](?P<final>{_DAY}(?(clock){_CLOCK}))(?=[，,。；]|$)")
_DIGITS = rf"(?:[0-9]{{1,3}}(?:,[0-9]{{3}})+|[0-9]+)(?:\.[0-9]+)?|[{_NUMBER}百千万萬亿億]+"
_NUM_START = rf"(?<![0-9.+\-{_NUMBER}百千万萬亿億])(?<!\d,)"
_MONEY = re.compile(
    rf"{_NUM_START}(?:{_DIGITS})(?:[万萬亿億千百]\d+){{0,3}}[万萬亿億千百]?元{_CUE}"
    rf"(?P<amount>(?:{_DIGITS})[万萬亿億千百])(?=[，,。；！!]|$)"
)
_QUANTITY = re.compile(
    rf"{_NUM_START}(?:{_DIGITS})\s*"
    r"(?P<unit>万元|萬元|美元|港元|公里|分钟|分鐘|小时|小時|[万萬亿億千百元块塊%％份个個人次张張件米台本天箱杯])"
    rf"(?P<item>(?![{_NUMBER}百千万萬亿億])[\u3400-\u9fff]{{1,5}})?{_CUE}(?P<final>(?:{_DIGITS})\s*(?P=unit))"
    rf"(?(item)(?P=item)?)(?=[，,。；！!]|$|{_PERIOD})"
)


_TO = r"(?:[发發寄交送转轉][给給]|發?[俾畀]|通知|联系|聯絡)"
# A new sentence starts outside the previous negation. A comma still shares its context.
_START = r"(?P<start>^|[，,]|(?<=[。；]))"
_PERSON = r"(?:[A-Za-z][A-Za-z'-]{0,39}|[小老阿][\u3400-\u9fff]|(?![小老阿])[\u3400-\u9fff]{2,3}?)"
_RECIPIENT = re.compile(
    rf"{_START}(?P<prefix>[^，,。；！？?!\n]{{0,24}}?)(?P<action>{_TO})\s*{_PERSON}"
    rf"(?P<purpose>审批|審批|审核|審核|确认|確認|签字|簽字|核实|核實|过目|過目|看)?"
    rf"(?P<cue>{_CUE})(?:最后|最後)?(?P=action)\s*(?P<name>{_PERSON})(?(purpose)(?P=purpose)?)(?=[，,。！？；]|$)"
)
_EN_RECIPIENT = re.compile(
    r"(?:^|(?<=[.!?] ))(?P<verb>send|give|forward|show|email) (?P<item>[^.,?!;]{1,48}?) to [A-Z][a-zA-Z'-]+"
    r"[,.]\s+(?:actually|sorry|I mean|no),?\s+(?P=verb) (?:it|(?P=item)) to "
    r"(?P<name>[A-Z][a-zA-Z'-]+ instead)(?=[.,!]|$)", re.I
)
_EN_HOLD = re.compile(
    r"^(?P<lead>(?:I think )?we should|let['’]s) (?P<verb>ship|send|submit) "
    r"(?P<item>it|(?:the|this) [\w-]+(?: [\w-]+){0,3}) (?:today|now)[.,]\s+"
    r"actually,? let['’]s (?P<action>hold off|wait) until (?P<condition>[^,.!?;\n]{1,72})(?=\.?$)", re.I
)
# Match the same subject on both sides. Keep any independent material in the middle.
_RESCHEDULE = re.compile(
    rf"(?P<label>时间|時間|日期|开会时间|開會時間)(?P<plan>(?:先|暂时|暫時)?(?:是|定在?|安排在))"
    rf"{_DAY}(?P<between>[，,。][^？?！!\n]{{1,56}}?[，,。])"
    rf"(?:等一下|等等|不对|不對|算了|我改一下)[，, ]*(?P=label)改[到成為为做](?P<day>{_DAY})(?=[，,。]|$)"
)
_SLOT = rf"{_DAY}{_CLOCK}"
_MEETING = re.compile(
    rf"{_SLOT}(?P<where>[，,。]地[点點](?:在|是)[^，,。！？?!\n]{{1,20}})[，,。]"
    rf"(?:啊|哦)?不[对對][，, ]*(?:改|[调調]整)到(?P<final>{_SLOT})(?:[，,]地[点點]不[变變])?(?=[。；]|$)"
)
# An explicit repair can repeat the superseded words: “X。说错了，不是 X，是 Y”.
_RECALLED = re.compile(
    r"(?P<old>[\u3400-\u9fffA-Za-z0-9]{2,24})[。，,][啊哦]?(?:我)?(?:刚才|剛才)?"
    r"(?:[说說][错錯]了|講錯咗?)[，, ]*(?:不是|唔係)(?P=old)[，, ]*(?:而?是|而?係)(?=\w)"
)
_CHOICE = re.compile(
    r"(?P<verb>选用|選用|改用|设为|設為|换成|換成|选|選|用)[\u3400-\u9fff]{2,6}"
    r"[，,。](?:不对|不對|[说說][错錯]了)[，, ]*(?:我[说說]的是|改用|换成|換成)"
    r"(?P<choice>[\u3400-\u9fff]{2,6})(?=[，,。]|$)"
)
# A reversal can elide its object. Require opposite polarity, the same action,
# and either an identical object or no new object.
_STOP = r"(?:先|暂时|暫時)?(?:[别別]|不要|不用|不|唔好|唔使)"
_PENDING = r"(?:还没|還沒|仲未|仍未|尚未|还差|還差|[没沒未]有?(?=确认|確認|核实|核實|签字|簽字|做完|通过|通過))"
_JOINED_REASON = re.compile(
    rf"(?P<to>[给給](?:客户|客戶|同事|供应商|供應商))?(?P<why>[\u3400-\u9fff]{{1,6}}{_PENDING}[\u3400-\u9fff]{{1,10}})"
)
_REVERSE = re.compile(
    rf"{_START}(?P<subject>(?:我[觉覺]得|我[认認][为為])?"
    r"(?:我[们們]?|你[们們]?|咱们|[这這那][个個][\u3400-\u9fff]{1,4}?)?)"
    r"(?P<when>今天|明天|今晚|现在|現在|聽日|今日|马上|馬上|立即)?"
    rf"(?:(?P<old_stop>{_STOP})|就|先|直接|马上|馬上)?"
    rf"(?P<item>把[\u3400-\u9fff]{{1,8}}?|[给給]{_PERSON}(?=[发發]))?"
    r"(?P<verb>通知|提交|发布|發佈|上线|上線|取消|发送|發送|发|發|寄|交|转|轉|给|給|签|簽|买|買|订|訂|做|删|刪|改)"
    r"(?P<object>[^，,。；！？?!\n]{0,24})[，,。；]?(?:哦[对對]了[，, ]+)?"
    r"(?P<reason>(?:[^，,。；！？?!\n]{2,32}?(?:[，,。；]|(?=算[了啦]))){0,3}?)"
    r"(?:(?:然[后後]|嗯)?(?:算[了啦]|等等|等一下|不[对對]|[还還]是算了|唔係)|"
    r"我[刚剛]?想了想[，, ]*(?:之前[说說]的)?|(?<=[，,。；])(?P<implicit>(?=先(?:不要|[别別]|唔好))))[，, ]*"
    rf"(?P<change>(?:[还還]是)?(?P<stop>{_STOP})|[还還]是|照常)(?P=verb)"
    r"(?P=object)?(?P<end>了|啦|住|吧)?(?:(?=[，,。；！!]|$)|"
    r"(?P<wait>(?=等(?:[我你他她佢]|[\u3400-\u9fff]{1,8}(?:通过|通過|确认|確認|签字|簽字)))))"
)
QUOTED = re.compile(r'“[^”]*”|「[^」]*」|『[^』]*』|"[^"]*"|‘[^’]*’|(?:^|(?<=\s))\x27[^\x27]*\x27')
_SIGNALS = re.compile(r"不[对對]|[说說][错錯]|講錯|唔係|唔啱|算[了啦]|改(?:成|到|为|為|做|一下)|我[刚剛]?想了想|"
                      r"等一下|哦不|重[来來说說]|"
                      r"\b(?:actually|i mean|make that|scratch that|sorry|rather)\b", re.I)


def _hold(m):
    if re.search(r"\b(?:another|different|other|else|instead)\b", m["condition"], re.I):
        return m[0]
    verb = {"ship":"shipping", "send":"sending", "submit":"submitting"}[m["verb"].lower()]
    item = verb + " " + m["item"]
    until = " until " + m["condition"]
    if m["action"].lower() == "wait":
        return m["lead"] + " wait" + until + " before " + item
    return m["lead"] + " hold off on " + item + until


def _recipient(m):
    prefix = m["prefix"]
    if re.search(r"如果|除非|假如|要是|(?:他|她|佢)[说說講]", prefix):
        return m[0]
    if re.search(r"[不没沒未别別唔冇]|禁止", prefix):
        # Changing a name alone must not transfer a prohibition to someone else.
        if not re.fullmatch(r"不要把[\u3400-\u9fff]{1,8}", prefix) or "改成" not in m["cue"]:
            return m[0]
        prefix = prefix[2:]
    space = " " if m["name"].isascii() else ""
    return m["start"] + prefix + m["action"] + space + m["name"] + (m["purpose"] or "")


def _reverse(m):
    if bool(m["old_stop"]) == bool(m["stop"]):
        return m[0]
    obj = m["object"]
    reasons = re.findall(r"[^，,。；]+", m["reason"])
    # ASR can lose the pause between the recipient and a pending prerequisite.
    joined = _JOINED_REASON.fullmatch(obj)
    if joined and not reasons and (joined["to"] or m["verb"] in ("上线","上線")):
        obj, reasons = joined["to"] or "", [joined["why"]]
    if re.search(r"如果|除非|要是|假如|否则|否則|或者|还是|還是|但|[未没沒不别別唔]|再|然后|然後",
                 m["subject"] + (m["item"] or "") + obj):
        return m[0]
    if any(not re.search(_PENDING + r"|因为|因為", part)
           or re.search(r"不用|不要|[别別]|另外|或者|如果|假如", part) for part in reasons):
        return m[0]
    if m["implicit"] is not None and (not reasons or not any(re.search(_PENDING, part) for part in reasons)):
        return m[0]
    obj = obj.removesuffix("吧")
    if m["stop"] and len(obj) > 2:
        obj = obj.removeprefix("一下")
    when = m["when"] if m["old_stop"] else ""
    return (m["start"] + "".join(part + "，" for part in reasons) + m["subject"] + (when or "")
            + m["change"] + (m["item"] or "") + m["verb"] + obj + (m["end"] or "")
            + ("，" if m["wait"] is not None else ""))


def has_revision(text):
    return bool(_SIGNALS.search(text))


_SECOND_REJECTION = re.compile(
    r"[，,。； \t]*(?:(?:应该|應該|可能)[ \t]*)?(?:也|都|又|同[样樣]|[还還]是|仍然|一[样樣])[ \t]*"
    r"(?:[不没沒未唔冇]|太早|太晚)"
)


def _resolve(pattern, replacement, text):
    def substitute(m):
        # A pause before "也不行" does not turn two rejected options into a correction.
        if _SECOND_REJECTION.match(text, m.end()):
            return m[0]
        # A change inside a quote, hypothetical or prohibition has ambiguous scope.
        before = re.split(r"[。；！？?!\n]", text[max(0, m.start()-64):m.start()])[-1]
        clause = re.split(r"[，,]", before)[-1]
        if (re.search(r"如果|除非|假如|要是|(?:他|她|佢|别人|別人)[说說講]|[说說講][，,:：]?$", before)
                or re.search(r"不(?![对對])|没|沒|未|[别別]|唔|禁止|原本|原来|上次|之前|以前|原先", clause)):
            return m[0]
        return replacement(m) if callable(replacement) else m.expand(replacement)
    return pattern.sub(substitute, text)


def repair(text):
    text = re.sub(r"^我想[说說]的就是[，, ]*那[个個][，, ]*(?=[\u3400-\u9fff]{1,8}我[们們]已[经經])", "", text)
    text = re.sub(r"所以就是(?=先[别別不]|[暂暫][时時])", "所以", text)
    text = re.sub(r"^我[想要][说說]的(?:就)?是[，, ]*(?:就是[，, ]*)?(?=我|咱|你|请|請)", "", text)
    text = re.sub(r"^我想講呢[，, ]+其實呢[，, ]*(?=呢[份個件次]|我|佢)", "", text)
    text = re.sub(r"^(?:那个[，, ]*)?(我觉得|我认为)[，, ]*就是说呢?[，, ]*(?=我们|这个|现在|你)", r"\1", text)
    text = re.sub(r"^就我我+(?=感觉|觉得|认为)", "我", text)
    text = re.sub(r"([还還])\1+(?=[没沒未])", r"\1", text)
    text = re.sub(r"(先做一[个個次]([\u3400-\u9fff]{2,6})的[测測][试試])[，, ]+先\2[试試]一下(?=[，,。；]|$)", r"\1", text)
    text = re.sub(r"(包括|比如|例如)前[后後][，, ]+(?=\1前[面邊边].{1,16}[后後])", "", text)
    text = re.sub(r"([没沒]有|缺少|需要)一[个個]([\u3400-\u9fff]{2,7})的[，,、 ]*([\u3400-\u9fff]{2,7})的"
                  r"(?:这么|這麼|这样|這樣)一[个個](过程|過程|功能|流程|环节|環節)", r"\1\2、\3的\4", text)
    text = re.sub(r"(?<=[，,])(?:就是[说說]|怎[么麼][说說]呢|[呃嗯]+)[，, ]+", "", text)
    text = re.sub(r"(^|[，,。])([我你他她这這])\2+(?=[\u3400-\u9fff])",r"\1\2",text)
    # A repeated reaction or an interrupted prefix has only one negative.
    text = re.sub(r"(我(?:也|还)?没(?:看懂|听懂|明白|理解))(?:[，,。 ]+\1)+", r"\1", text)
    text = re.sub(r"(不要搞|不要让|不要把|不应该把)(?:[，, ]*\1)+(?=[\w])", r"\1", text)
    text = _RESTART.sub(r"\g<part>",text)
    # Preserve deliberate emphasis such as “很重要，很重要” and repeated numbers.
    text = re.sub(r"([未没沒][做睇看写寫讀读交改講说]完)(?:[，, ]*\1)+", r"\1", text)
    text = re.sub(r"([没沒未](?:确认|確認|核实|核實|签字|簽字))([^，,。；！？?!\n]{1,16})[，, ]+\1(?=[，,。；]|$)",
                  r"\1\2", text)
    text = _ECHO.sub(lambda m: m[1] if re.search(r"确认|確認|[试試]|已经|已經|[写寫]完|了$|^先(?:提交|通知|发送|發送)",m[1]) else m[0],text)
    text = _EN_ECHO.sub(r"\1",text)
    if not has_revision(text) and not (re.search(_PENDING, text) and re.search(r"先(?:不要|[别別]|唔好)", text)):
        return text
    text = _resolve(_RECALLED, "", text)
    text = _resolve(_CHOICE, r"\g<verb>\g<choice>", text)
    text = _resolve(_RESCHEDULE, lambda m: m["label"]+m["plan"]+m["day"]+m["between"][:-1], text)
    text = _resolve(_MEETING, r"\g<final>\g<where>", text)
    text = _EN_RECIPIENT.sub(r"\g<verb> \g<item> to \g<name>",text)
    text = _EN_HOLD.sub(_hold, text)
    for _ in range(4):
        previous = text
        text = _resolve(_REVERSE, _reverse, text)
        text = _resolve(_TIME, lambda m: (m["after"] or m["before"] or "") + m["hour"], text)
        text = _resolve(_DATE, r"\g<final>", text)
        text = _resolve(_MOVED, r"\g<final>\g<event>", text)
        text = _resolve(_MONEY, r"\g<amount>元", text)
        text = _resolve(_QUANTITY, lambda m: m["final"] + (m["item"] or ""), text)
        text = _resolve(_RECIPIENT, _recipient, text)
        if text == previous:
            break
    return text
