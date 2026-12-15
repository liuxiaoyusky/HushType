"""Synthetic dictation only. Exercise the text paths even when both LLMs are unavailable."""
import json
import unittest
from unittest.mock import AsyncMock, patch

from processing import guard, offline
from server import engine


class SpeechRepairs(unittest.IsolatedAsyncioTestCase):
    async def both(self, raw, expected, lang="zh"):
        with patch.object(engine,"chat", AsyncMock(side_effect=TimeoutError())), \
             patch.object(offline,"_chat",return_value=""):
            self.assertEqual(await engine.tidy(None,raw,lang),expected)
            self.assertEqual(offline.edit(raw,lang),expected)
            self.assertEqual(offline.edit(expected,lang),expected)

    async def test_false_starts_and_repeated_phrases(self):
        for raw, expected, lang in [
            ("我我我觉得，这个这个方案呢，就是说，我们先试试，我们先试试。", "我觉得，这个方案呢，我们先试试。","zh"),
            ("嗯，我想说的是，就是我们先试试，先试试。", "我们先试试。","zh"),
            ("这个 design 还没确认，还没确认，先别发给同事。", "这个 design 还没确认，先别发给同事。","zh"),
            ("我觉得，我觉得这事可能要再等等。", "我觉得这事可能要再等等。","zh"),
            ("我覺得，我覺得呢個方案可以試下，可以試下。", "我覺得呢個方案可以試下。","yue"),
            ("我想講呢，其實呢呢份文件我仲未睇完，未睇完，所以先唔好發俾阿明。", "呢份文件我仲未睇完，所以先唔好發俾阿明。","yue"),
            ("我想講呢，其實呢，呢份文件我仲未睇完未睇完，所以先唔好發。", "呢份文件我仲未睇完，所以先唔好發。","yue"),
            ("我我覺得呢個項目呢個階段仲未做完。", "我覺得呢個項目呢個階段仲未做完。","yue"),
            ("那个，我觉得就是说，我们还还没准备好。", "我觉得我们还没准备好。","zh"),
            ("就我我感觉这个这个功能一般。", "我感觉这个功能一般。","zh"),
            ("我想说的是我不是不喜欢这个提议，我只是不确定能不能按时完成。","我不是不喜欢这个提议，我只是不确定能不能按时完成。","zh"),
            ("比如前后，比如前面的花园和后面的池塘。", "比如前面的花园和后面的池塘。","zh"),
            ("我觉得这个、这个、这个水壶，它还是会，它还是会漏水。","我觉得这个水壶，它还是会漏水。","zh"),
            ("我想问是不是，是不是还有别的选择？","我想问是不是还有别的选择？","zh"),
            ("先做一个小范围的测试，先小范围试一下，看看效果再决定要不要推广。","先做一个小范围的测试，看看效果再决定要不要推广。","zh"),
            ("先做一次内部的测试，先内部试一下，稍后再说。","先做一次内部的测试，稍后再说。","zh"),
            ("它没有一个检查格式的，核对数据的这么一个过程。", "它没有检查格式、核对数据的过程。","zh"),
            ("I think, I think we should, we should try this first.", "I think we should try this first.","en"),
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,expected,lang)

    async def test_current_value_becomes_the_protected_fact(self):
        for raw, expected, lang in [
            ("预算是三万，不对，是五万。", "预算是五万。","zh"),
            ("预算先定三万，改成五万。", "预算先定五万。","zh"),
            ("那就下午两点，改到三点半吧。", "那就下午三点半吧。","zh"),
            ("预算1,200元，不对，800元。", "预算800元。","zh"),
            ("预算是1,250.50元，不对，改成1,450.25元。", "预算是1,450.25元。","zh"),
            ("帮我订两张票，不对，三张，等我确认再买。", "帮我订三张票，等我确认再买。","zh"),
            ("帮我订两张票，不对，三张票下午3点的等我确认后再买。", "帮我订三张票下午3点的等我确认后再买。","zh"),
            ("我们下周一去上海，哦不对，改到下周三，酒店不用换。", "我们下周三去上海，酒店不用换。","zh"),
            ("明天下午三点，不对，上午九点开会。", "明天上午九点开会。","zh"),
            ("先定周三，不对，周四，不对，周五。", "先定周五。","zh"),
            ("明天开会。刚才说错了，改成后天开会。", "后天开会。","zh"),
            ("我们下周再看，哦不，还是这周看吧。", "我们这周看吧。","zh"),
            ("时间先定周三，地点不变。等一下，时间改成周五。", "时间先定周五，地点不变。","zh"),
            ("会议先安排在星期二上午九点，地点在一楼，啊不对，调整到周四下午两点，地点不变。",
             "会议先安排在周四下午两点，地点在一楼。","zh"),
            ("第一版发给 Alice，不对，改成发给 Bob。","第一版发给 Bob。","zh"),
            ("聽日開會，講錯，改做後日開會。", "後日開會。","yue"),
            ("聽日發俾阿明。唔係，改為發俾阿玲，先唔好發俾客戶。", "聽日發俾阿玲，先唔好發俾客戶。","yue"),
            ("Send the draft to Alice. Actually, send it to Bob instead.", "Send the draft to Bob instead.","en"),
            ("I think we should ship it today. Actually, let's hold off until Alice confirms the budget.",
             "I think we should hold off on shipping it until Alice confirms the budget.","en"),
            ("Let's send the report now. Actually, let's wait until Bob confirms.",
             "Let's wait until Bob confirms before sending the report.","en"),
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,expected,lang)

    async def test_repair_does_not_splice_value_or_transfer_negation(self):
        for raw, expected in [
            ("不要把文件发给小王，不对，改成发给小李。", "把文件发给小李。"),
            ("明天把报告发给小王审批，不对，改成发给小李。", "明天把报告发给小李审批。"),
            ("预算两万五千元，不对，改成三万。", "预算三万元。"),
            ("预算2万5千元，不对，改成3万。", "预算3万元。"),
            ("发给李明看，不对，改成发给张伟。", "发给张伟看。"),
            ("预算两万五千元，不对，改成三万元。", "预算三万元。"),
            ("下下周三开会，改到下周四。", "下周四开会。"),
            ("下下周三，不对，下周五。", "下周五。"),
            ("下午三点不对，四点半也不行。", "下午三点不对，四点半也不行。"),
            ("上午十点不对，十一点三十分也不对。", "上午十点不对，十一点三十分也不对。"),
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,expected)

    async def test_paused_second_rejection_preserves_both_choices(self):
        for raw, lang in [
            ("下午三点不对，四点半，也不行。", "zh"),
            ("周四不对，周五，应该也没空。", "zh"),
            ("下周三开会，改到下周五，也不行。", "zh"),
            ("聽日唔啱，後日，都唔得。", "yue"),
            ("预算三万元不对，五万元，也不对。", "zh"),
            ("预算两万五千元不对，三万，还是不够。", "zh"),
            ("把文件发给小王，不对，改成发给小李，也不对。", "zh"),
        ]:
            with self.subTest(raw=raw):
                await self.both(raw, raw, lang)
        await self.both("明天不对，后天，不用改地点。", "后天，不用改地点。")
        await self.both("下午三点，不对，四点半，不见不散。", "下午四点半，不见不散。")

    async def test_complete_reschedule_and_personal_decision(self):
        for raw, expected in [
            ("嗯，那个，我觉得，我觉得今天就发给客户。预算还没确认。算了，先别发，等我确认。",
             "预算还没确认，我觉得先别发给客户，等我确认。"),
            ("我觉得我们先上线吧，测试还没做完。算了，先别上线，等测试通过。",
             "测试还没做完，我觉得我们先别上线，等测试通过。"),
            ("我觉得我们先上线吧，测试还没做完算了，先别上线等测试通过。",
             "测试还没做完，我觉得我们先别上线，等测试通过。"),
            ("我们先提交申请，材料还没备齐算了先别提交等我通知。","材料还没备齐，我们先别提交申请，等我通知。"),
            ("今天给小李发报告，算了，先别发，等我确认。","先别给小李发报告，等我确认。"),
            ("我认为我们明天就给客户发材料，算了，还是先不要发。","我认为我们还是先不要给客户发材料。"),
            ("我们周三上午十点开会，不对，改到周四下午三点。","我们周四下午三点开会。"),
            ("明天上午十点开会，不对，改到明天下午三点，地点照旧。","明天下午三点开会，地点照旧。"),
            ("下下周三下午三点半见面，改到下周四上午九点。","下周四上午九点见面。"),
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,expected)
        for raw in [
            "周三上午十点开会，周四下午三点也开会。",
            "周三上午十点开会，不对，改到周四。", "周三下午三点开会，改到周四下午四点也不行。",
            "如果周三下午三点开会，改到周四下午四点。", "我觉得不是不能发给客户，先别发，等我核对一下。",
            "我觉得今天给小李发报告，算了，先别发给小王。", "今天给小李发报告，明天先别发。",
            "我觉得我们先上线，另外一个页面还没做完算了，先别上线。",
            "先提交申请，客户已经确认算了，先别提交。",
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,raw)

    async def test_previous_sentence_negation_and_reported_speech(self):
        change = "今天就发给客户。预算还没确认。算了，先别发，等我确认。"
        await self.both("先别通知团队。"+change, "先别通知团队。预算还没确认，先别发给客户，等我确认。")
        await self.both("昨天没开会。把材料发给老王审批，不对，改成发给老刘。","昨天没开会。把材料发给老刘审批。")
        for lead in ("老板说，", "小王说，", "客户说，", "如果通过，"):
            await self.both(lead+change,lead+change)

    def test_numbers_survive_split_recognition(self):
        for left, right in [("预算是1.", "5万元。"), ("日期是12/", "15。"), ("时间是10:", "30。"),
                            ("预算是1", ".5万元。"), ("预算是1,", "250元。")]:
            with self.subTest(left=left):
                self.assertEqual(list(guard.text_blocks([(left,"zh"),(right,"zh")])), [(left+right,"zh")])
        self.assertEqual(list(guard.text_blocks([("We agree.","en"),("5 days.","en")])),[("We agree. 5 days.","en")])

    async def test_changed_decision_keeps_the_reason_recipient_and_condition(self):
        for raw, expected in [
            ("今天就发给客户。预算还没确认。算了，先别发，等我确认。", "预算还没确认，先别发给客户，等我确认。"),
            ("今天就发给客户。预算还没确认。财务还没签字。算了，先别发，等我确认。", "预算还没确认，财务还没签字，先别发给客户，等我确认。"),
            ("今天就发给客户预算还没确认算了先别发等我确认", "预算还没确认，先别发给客户，等我确认。"),
            ("今天就上线测试还没做完，等一下，先别上线，等测试通过再说。", "测试还没做完，先别上线，等测试通过再说。"),
            ("今天就发给客户。算了，先别发。等一下，还是发吧。", "还是发给客户吧。"),
            ("我们今天就发给客户，算了，先不发，等我确认。", "我们先不发给客户，等我确认。"),
            ("今天就发给客户。预算没确认。算了，不要发了，等我确认。", "预算没确认，不要发给客户了，等我确认。"),
            ("发给客户吧。我刚想了想，之前说的先不发了，等我跟财务再对一下。", "先不发给客户了，等我跟财务再对一下。"),
            ("先提交申请，先提交申请，然后等一下，先不要提交，我还要再核对一遍。", "先不要提交申请，我还要再核对一遍。"),
            ("先发一下周报吧，哦对了，里面的数据我还没确认。先不要发了，等我确认再给大家。", "里面的数据我还没确认，先不要发周报了，等我确认再给大家。"),
            ("这个版本先发给客户，算了，先别发给客户，等我确认。","这个版本先别发给客户，等我确认。"),
            ("通知大家开会。不对，先别通知，等我确认时间。","先别通知大家开会，等我确认时间。"),
            ("先别发给客户。等一下，还是发给客户吧。","还是发给客户吧。"),
            ("今天先不要提交报告。算了，还是提交吧。","今天还是提交报告吧。"),
            ("明天先把方案发给客户。不对，别发给客户，先发给同事看看。","别把方案发给客户，先发给同事看看。"),
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,expected)
        parts = [("今天就发给客户。", "zh"), ("预算还没确认。", "zh"), ("算了，先别发，等我确认。", "zh")]
        await self.both("聽日就發俾客戶。預算仲未確認。算啦，先唔好發，等我確認。",
                        "預算仲未確認，先唔好發俾客戶，等我確認。","yue")
        with patch.object(engine,"chat",AsyncMock(side_effect=TimeoutError())):
            self.assertEqual(await engine.assemble(None,[AsyncMock(return_value=p)() for p in parts]),
                             "预算还没确认，先别发给客户，等我确认。")

    async def test_no_last_sentence_wins_for_distinct_facts_or_uncertainty(self):
        for raw in [
            "周三开会，周五交报告。", "我不确定是周三还是周五，两个时间都可以。",
            "上次预算是三万，这次预算是五万，不要写成三万。",
            "包括前端，包括前台，两边都需要修改。","我想说的是不是这样？",
            "先做一次内部的测试，先公开试一下，稍后再说。",
            "今天发给客户。明天先不要发。", "先发给客户，合同没确认时不要发给供应商。",
            "会议先安排在星期二上午九点，地点在一楼，不对，调整到周四。",
            "上次是三万，改成五万以后，后来又调回去了。",
            "之前是周三，改成周五之后就没人有空了。", "预算三万，改成五个人负责。",
            "三点不对，四点半呢？", "下午三点不对，四点半不行。", "下午三点不对，四点不对。",
            "别用红色，不对，换成蓝色。", "不要买三张票，不对，五张。",
            "他说，今天就发给客户。预算还没确认。算了，先别发。",
            "如果明天开会，改到周五。", "如果审核通过，今天就发给客户。预算还没确认。算了，先别发，等我确认。",
            "今天就发给客户，还没确认的合同不用发。算了，先别发，等我确认。",
            "今天发给客户。明天发给同事。等一下，先别发。", "今天就上线。预算还没核对，另一个功能先别发。",
            "我想講呢份文件。", "你看看，看看还有什么问题。", "还没确认价格，没确认数量。",
            "这个方案有三点不对，四点要重新确认。", "三点不对，四点也不对。",
            "我先发给 Alice，不对吗？Bob 那份不用发。",
            "来10人，不对，20元。", "本来有两个问题，现在有三个。",
            "第一笔1,200元，第二笔800元。", "这张票50元不对，60元也不对。",
            "明天我们去上海。后天他们去北京。",
            "这笔预算是三万元，不对，这次是五个人。",
            "这个版本不发给客户，等一下，先别发。",
            "先别发给客户。算了，还是发给同事吧。",
            "先别通知客户，等一下，还是先别通知。",
            "不能把报告发给小王，不对，发给小李。", "请不要发给小王，不对，发给小李。",
            "发给小王和小李，不对，改成发给小张。", "预算五千美元，不对，三万元。",
            "Do not send the draft to Alice. Actually, send it to Bob instead.",
            "We should send it today. Actually, let's wait until Bob confirms the other order.",
            "我想确认的是明天，不对吗？后天已经约满了。",
            "今天发给 Alice。算了，Bob 的那份先别发，等他确认。",
            "如果审核通过就发给客户，没通过就先别发。",
            "别发给客户，但可以发给同事。", "今天要不要发给客户？要不等确认了再发？",
            "他说“周三，不对，周五”，我还在等确认。", "那个方案就是我要的那个方案。",
            "很重要，很重要。", "千万不要发给客户，千万不要发给供应商。",
            "我先问问，看看行不行。", "我不想说的是这件事。",
            "聽日或者後日都得，等佢確認。", "我唔係話聽日，我話今日。",
            "I said Alice, sorry, Bob is calling too.", "We meet on Tuesday, sorry, Thursday is my day off.",
            "Do not send to Alice. Send to Bob too.", "It was very, very good.",
        ]:
            with self.subTest(raw=raw):
                await self.both(raw,raw,"auto")

    async def test_explicit_restated_fragment_and_unrelated_negatives(self):
        raw = "有两个问题，一个是速度慢，另一个是没保存。啊我说错了，不是没保存，是保存后打不开。"
        await self.both(raw,"有两个问题，一个是速度慢，另一个是保存后打不开。")
        await self.both("先用红色，不对，我说的是蓝色，尺寸不变。","先用蓝色，尺寸不变。")
        await self.both("我不是不喜欢红色，是不确定哪种颜色更合适。","我不是不喜欢红色，是不确定哪种颜色更合适。")
        await self.both("原计划去北京，后来改去上海。","原计划去北京，后来改去上海。")
        await self.both("之前是没保存。不是没保存，是没提交。","之前是没保存。不是没保存，是没提交。")

    async def test_editor_cannot_restore_or_invent_a_fact_or_drop_the_wait(self):
        raw = "今天就发给客户。预算还没确认。算了，先别发，等我确认。"
        expected = "预算还没确认，先别发给客户，等我确认。"
        for bad in ["预算还没确认，先别发给客户。","预算还没确认，先别发给供应商，等我确认。",
                    "预算还没确认，今天先别发给客户，等我确认。","预算还没确认，先发给客户，等我确认。"]:
            with self.subTest(bad=bad), patch.object(engine,"chat", AsyncMock(side_effect=[bad,"OK"])):
                self.assertEqual(guard.evaluate(expected,bad,"zh"),(expected,False))
                self.assertEqual(await engine.tidy(None,raw,"zh"),expected)
        with patch.object(offline,"_chat") as chat:
            self.assertEqual(offline.edit(raw,"zh"),expected)
            chat.assert_not_called()
        corrected = "我觉得明天活动的预算是三万，不对，是五万，场地费用另外算，宣传方面的开支等我们开会时再讨论。"
        for bad in ["三万","八万"]:
            with patch.object(engine,"chat",AsyncMock(side_effect=[corrected.replace("三万，不对，是五万",bad),"OK"])) as chat:
                self.assertEqual(await engine.tidy(None,corrected,"zh"),corrected.replace("三万，不对，是五万","五万"))
                self.assertEqual(chat.await_count,1)
                self.assertNotIn("三万",json.loads(chat.await_args.args[2][1]["content"])["正文"])

    def test_short_unresolved_restarts_reach_editor(self):
        for raw in ["要红色。改一下，蓝色。","我係想講呢，其實呢，咁樣。","Actually, make that the other one."]:
            self.assertTrue(guard.needs_edit(raw))
        for raw in ["我觉得今天可以。","聽日見。","Please check the document."]:
            self.assertFalse(guard.needs_edit(raw))
        self.assertFalse(guard.needs_edit("预算是5万，场地费另外算。","预算3万，不对，是5万，场地费另外算。"))

    def test_protect_person_number_and_wait_in_rewrites(self):
        for source, protected, replacement in [
            ("我觉得活动改到下下周三，时间还是下午五点。","下下周三","下周三"),
            ("等评审通过再发给小王，先别发给客户。","等评审通过",""),
            ("明天先把材料发给小王审批，等他确认再发。","审批",""),
            ("明天先把材料发给小王审批，等他确认再发。","小王","小李"),
            ("我们第一阶段的目标是解决两个问题，第一是速度，第二是准确率。","两个问题","三个问题"),
            ("我觉得预算差不多是三万，这周先别发。","差不多",""),
        ]:
            with self.subTest(source=source, change=protected):
                self.assertEqual(guard.evaluate(source,source.replace(protected,replacement),"zh"),(source,False))

    async def test_noisy_long_message_can_recover_from_a_bad_draft(self):
        raw = ("我觉得这个版本吧，现在有两个问题，就是这个页面打开得太慢了，点一下要等十秒。"
               "还有就是，保存图片也没反应，我希望能一起修一下。")
        good = "我觉得现在有两个问题，页面打开要等十秒，保存图片也没反应。希望能一起修一下。"
        for approval in ("OK","NO"):
            with patch.object(engine,"chat",AsyncMock(side_effect=[good.replace("十秒","一秒"), good, approval])) as chat:
                self.assertEqual(await engine.tidy(None,raw,"zh"), good if approval=="OK" else raw)
                self.assertEqual(chat.await_count,3)
                retry = chat.await_args_list[1].args[2]
                self.assertNotIn("一秒",retry[1]["content"])
                self.assertEqual(json.loads(retry[1]["content"])["正文"], raw)
        with patch.object(engine,"chat",AsyncMock(side_effect=[good,"NO"])) as chat:
            self.assertEqual(await engine.tidy(None,raw,"zh"),raw)
            self.assertEqual(chat.await_count,2)

    def test_list_labels_can_change_but_not_counts(self):
        source = "我觉得有两个问题，第一个是速度有点慢，第二个是图片打不开。"
        candidate = "我觉得有两个问题，一是速度慢，二是图片打不开。"
        self.assertEqual(guard.evaluate(source,candidate,"zh"),(candidate,True))
        self.assertEqual(guard.evaluate(source,candidate.replace("两个","三个"),"zh"),(source,False))

    def test_spoken_list_still_needs_each_action(self):
        raw = "这个产品没有一个检查格式的核对数据的这么一个过程，需要手动处理。"
        baseline = guard.finalize(raw,"","zh")
        for item in ("检查格式","核对数据"):
            self.assertIn(item,json.loads(guard.editor_input(baseline))["保留"])
            self.assertEqual(guard.evaluate(baseline,baseline.replace(item,""),"zh"),(baseline,False))
        self.assertEqual(guard.evaluate(baseline,"这个产品没有检查格式、核对数据，需要手动处理。","zh"),
                         ("这个产品没有检查格式、核对数据，需要手动处理。",True))

    def test_cannot_swap_recipients(self):
        for raw, bad in [
            ("先别发给小王，等我确认，先发给小李。","先别发给小李，等我确认，先发给小王。"),
            ("先别发给客户，先发给同事。","先别发给同事，先发给客户。"),
            ("Do not send the report to Alice. Send it to Ted.","Do not send the report to Ted. Send it to Alice."),
        ]:
            self.assertEqual(guard.evaluate(raw,bad,"auto"),(raw,False))

    def test_do_not_turn_waiting_into_permission_or_move_a_negative(self):
        for raw, bad in [
            ("先不发给客户了，等我跟财务再对一下。","之前先不发给客户，财务核对了，现在可以发了。"),
            ("先不发给客户，等我跟财务核对。","先不发给客户，我已经跟财务核对过了。"),
            ("先不发给客户，等我跟财务核对。","先不发给客户，等他跟财务核对。"),
            ("我已经说过了，先不发给客户。","我已经说过了，先不发给客户，现在可以发了。"),
            ("这个礼物给妈妈，那个给爸爸，别搞错了。","这个礼物给妈妈，别给爸爸。"),
            ("不要取消会议，通知大家。","取消会议，不要通知大家。"),
            ("不要提交申请，通知小李。","提交申请，不要通知小李。"),
            ("Do not call Alice. Send the report.","Call Alice. Do not send the report."),
        ]:
            with self.subTest(source=raw):
                self.assertEqual(guard.evaluate(raw,bad,"auto"),(raw,False))

    def test_nearby_revision_is_not_cut_off_at_the_text_block_boundary(self):
        head = "先讨论另一个话题。" * 61
        old = "时间先定周三，地点不变。"
        revised = "等一下，时间改成周五。"
        pieces = list(guard.text_blocks([(head+old,"zh"),(revised+"其他事情不变。"*10,"zh")],limit=len(head+old)))
        self.assertTrue(any(old+revised in text for text,_ in pieces))
        self.assertEqual("".join(text for text,_ in pieces),head+old+revised+"其他事情不变。"*10)
