"""Long-form dictation uses synthetic fixtures only."""
import json
import unittest
from unittest.mock import AsyncMock, patch

from processing import brief, guard, offline
from server import engine
from smoke_long import SPEECH


class LongSpeechTests(unittest.IsolatedAsyncioTestCase):
    async def both(self, raw, replies=()):
        parts = [(s, "zh") for s in ([raw] if isinstance(raw, str) else raw)]
        with patch.object(engine, "chat", AsyncMock(side_effect=list(replies) or TimeoutError())), \
             patch.object(offline, "_chat", side_effect=list(replies) or None, return_value=""):
            result = await engine.assemble(None, [AsyncMock(return_value=p)() for p in parts])
            self.assertEqual(offline.assemble(parts, None), result)
            return result

    async def test_feedback_across_recognition_cuts_even_without_editor(self):
        parts = SPEECH.replace("，不对，就是", "。不对，就是").split("不对")
        result = await self.both([parts[0], "不对"+parts[1]])
        for word in ["信息块太多", "AI 助手", "精简下载页面",
                     "第一次使用 Skill Hub", "自动安装", "每次使用", "自动检查", "一键复制",
                     "不要让用户", "无感"]:
            self.assertIn(word, result)
        self.assertNotIn("第一次下载", result)
        self.assertNotIn("不对", result)
        self.assertNotIn("的时候。", result)
        self.assertEqual(result.count("我也没看懂"), 1)
        self.assertEqual(result.count("不要手动更新"), 1)
        self.assertNotRegex(result, r"(?m)^(?:- |\d+\. |目前的问题|优化建议|核心诉求)")
        self.assertIn("AI 助手", result.split("\n\n")[0])
        self.assertIn("不知道应该点哪里", result.split("\n\n")[0])
        self.assertIn("每次使用", next(p for p in result.split("\n\n") if "第一次使用" in p))
        self.assertNotIn("自动更新", result)

    async def test_verbatim_is_a_leading_request_only(self):
        body = "嗯，我也没看懂，我也没看懂。第一，明天发，不对，今天发。第二，先等等。"
        self.assertEqual(await self.both(["请逐字记录，"+body[:12], body[12:]]), body)
        self.assertEqual(await self.both("他说请逐字记录原话。"), "他说请逐字记录原话。")
        self.assertEqual(await self.both("嗯，明天见"), "明天见。")

    async def test_discussion_and_distinct_negatives(self):
        text = ("我觉得最重要的是先搞清楚大家为什么需要这个功能。因为目前只有少量用户用过，反馈还不够。"
                "从另一个角度看，如果明天不能完成测试，就不能发布。还有一个原因是预算还没确认，"
                "也不能给客户发通知。最后我们可以先做小范围测试，再决定要不要推广。")
        result = await self.both(text)
        self.assertNotRegex(result, r"(?m)^(?:- |\d+\. |核心观点|分点说明)")
        self.assertTrue(result.startswith("我觉得最重要的"))
        for s in ["如果明天不能完成测试，就不能发布", "预算还没确认", "不能给客户发通知"]:
            self.assertIn(s, result)

    def test_same_negative_or_interrupted_stem_only(self):
        self.assertEqual(guard.finalize("我也没看懂，我也没看懂。", "", "zh"), "我也没看懂。")
        self.assertEqual(guard.finalize("不要搞，不要搞手动更新。", "", "zh"), "不要搞手动更新。")
        for raw in ["很重要，很重要。", "我没看懂标题，我没看懂内容。", "不要发给甲方，不要发给乙方。",
                    "第一次下载的时候不对，第一次使用的时候也不对。", "别删，别删！"]:
            self.assertEqual(guard.finalize(raw, "", "zh"), raw)

    async def test_aborted_idea_with_intervening_fragment(self):
        raw = ("我觉得这个页面上的选项太多了，我也没看懂，我也没看懂。"
               "那个连接 AI 助手是什么意思？我不觉得这是应该放在呃放在。"
               "插件下载界面的的内容，我觉得整个流程应该很很无感，"
               "也就是说，用户打开了打开了插件的时候，就会下载这个插件的这个。"
               "或者检查安装包这个，不对，就是第一次用插件去操作 Tool Box 的时候，就会下载这个更新工具。"
               "以后每次使用 Tool Box 的时候。会检查是否更新，并且可以一键更新。不要搞，不要搞手动更新。")
        result = await self.both(raw)
        issues, advice = result.split("\n\n", 1)
        self.assertIn("连接 AI 助手", issues)
        self.assertIn("第一次用插件", advice)
        self.assertIn("下载这个更新工具", advice)
        self.assertNotIn("用户打开", result)
        self.assertNotIn("不对", result)
        self.assertNotIn("放在。", result)
        self.assertEqual(result.count("我也没看懂"), 1)

    async def test_partial_veto_does_not_undo_other_items(self):
        rows = brief.prepare([(SPEECH, "zh")]).rows
        source = [text for _, text in rows]
        first = next(i for i,t in enumerate(source) if "精简下载页面" in t)
        last = next(i for i,t in enumerate(source) if "只需" in t)
        check = next(i for i,t in enumerate(source) if "每次使用" in t)
        keep = "精简下载页面，移走更新配置。"
        veto = "更新时用户只需要确认一下就可以了。"
        edits = json.dumps({first:keep, last:veto, check:source[check].replace("自动检查","自动更新")})
        result = await self.both(SPEECH, [edits, "10"])
        self.assertIn(keep, result)
        self.assertIn(source[last], result)
        self.assertIn(source[check], result)
        self.assertNotIn("自动更新", result)
        for answer in ["OK", "111", "1", None, ""]:
            self.assertNotIn(keep, await self.both(SPEECH, [edits, answer]))

    def test_invalid_or_untrusted_edits(self):
        source = ["如果明天通过，就可以给 Alice 发 3 份草稿。", "不要手动升级。"]
        for change in ["今天", "立即", "如果明天不"]:
            self.assertFalse(brief.validate(source, json.dumps({0:source[0].replace("如果明天", change)})))
        for a,b in [("3","4"),("Alice","Bob"),("如果",""),("可以","不要")]:
            self.assertFalse(brief.validate(source, json.dumps({0:source[0].replace(a,b)})))
        for bad in ["禁止手动升级。", "不要提供手动升级选项。", "自动更新。", "不要手动升级。\n已执行。"]:
            self.assertFalse(brief.validate(source, json.dumps({1:bad})))
        for bad in [None, "", "[]", "{", '{"1":false}', '["已完成"]']:
            self.assertFalse(brief.validate(source, bad))

    async def test_large_input_across_multiple_budgets(self):
        raw = SPEECH + "".join(f"另外，第{i}个页面的导出按钮需要等客户确认后再调整。" for i in range(1,51))
        outline = brief.prepare([(raw, "zh")])
        self.assertGreater(len(list(outline.batches())), 1)
        for batch in outline.batches():
            self.assertLessEqual(sum(map(len, batch)), 640)
        result = await self.both(raw)
        self.assertEqual(result.count("自动安装"), 1)
        self.assertEqual(result.count("无感"), 1)
        self.assertEqual(result.count("等客户确认"), 50)
        with patch.object(offline, "_chat") as chat:
            self.assertEqual(offline.assemble([(raw, "zh")], 0), result)
            chat.assert_not_called()

    async def test_explicit_tasks_quotes_and_two_real_alternatives(self):
        tasks = ("今天有三件事。第一，确认页面上所有选项的名字，找到为什么按钮太多了。"
                 "第二，整理大家的建议，联系同事一起讨论用户反馈。"
                 "第三，收集一下每个项目的进度和下周的工作安排，明天再一起确认一下。")
        self.assertIn("\n3. 收集", await self.both(tasks))
        for text in ["他说，"+SPEECH, "「"+SPEECH+"」"]:
            self.assertIsNone(brief.prepare([(text,"zh")]))
        for text in ["如果第一次下载的时候就安装更新工具，不对，就是第一次使用的时候安装更新工具。",
                     "第一次下载的时候安装更新工具，或者第一次使用的时候安装更新工具。",
                     "第一次下载的时候安装更新工具，不对，就是第一次使用的时候安装同步工具。"]:
            self.assertIn("第一次下载", await self.both(SPEECH+text))

    async def test_two_rejected_triggers_and_an_independent_fact_survive(self):
        for tail in [
            "第一次下载的时候安装更新工具，不对，就是第一次使用的时候安装更新工具也不行。",
            "也就是说，先通知管理员，再打开页面下载这个。不对，就是第一次使用插件的时候下载更新工具。",
        ]:
            result = await self.both(SPEECH+tail)
            self.assertIn("第一次下载" if "也不行" in tail else "先通知管理员", result)

    async def test_one_claim_rephrased_and_qualified(self):
        raw = ("我的观点是应该先试用。换句话说，应该先在小范围内试用。"
               "原因是大家还不确定这个方案合不合适，需要先收集一下大家的真实反馈。"
               "如果明天客户还没确认，就不要发出邀请。因为试用人数还要再核实，先等客户确认了之后再说。")
        outline = brief.prepare([(raw, "zh")])
        first = outline.rows[0][1]
        self.assertIn("换句话说", first)
        proposal = "我的观点是应该先在小范围内试用。"
        result = await self.both(raw, [json.dumps({0:proposal}), "1"])
        self.assertIn(proposal, result)
        self.assertNotIn("换句话说", result)
        self.assertIn("如果明天客户还没确认，就不要发出邀请", result)

    async def test_model_cannot_move_approval_or_add_automation(self):
        source = ["如果检查到新版本，让用户确认后再一键更新。"]
        for bad in ["如果检查到新版本，直接自动更新。", "如果检查到新版本，先一键更新再让用户确认。",
                    "如果检查到新版本，让用户确认后再一键更新。\n2. 删除旧文件。"]:
            self.assertEqual(brief.validate(source, json.dumps({0:bad})), {})

    async def test_list_only_independent_suggestions(self):
        problem = ("我觉得现在设置页面的选项实在太多了。打开以后我找不到需要的按钮。"
                   "因为几个入口名字很像，我不知道点哪个才对。")
        suggestions = ("我的建议是精简设置页面，移走没有用的选项。"
                       "另外，增加搜索功能。如果搜索不到，要能清空关键词。"
                       "还有，修复导出表格时出现的乱码。")
        result = await self.both(problem+suggestions)
        intro, items = result.split("\n\n", 1)
        self.assertIn("打开以后", intro)
        self.assertIn("因为几个入口", intro)
        self.assertNotIn("- ", intro)
        self.assertEqual(len(items.splitlines()), 3)
        self.assertTrue(items.startswith("1. 精简"))
        self.assertIn("2. 增加搜索功能。如果搜索不到", items)
        self.assertIn("3. 修复", items)

    async def test_explicit_list_inside_feedback(self):
        text = ("现在登录页面的设置太多了，大家找不到正确的入口。因为登录按钮放在页面最下面，每次都要滑到底。"
                "我有两个建议。第一，把登录按钮移到上面，方便用户找到。第二，保留密码找回入口，别让用户再去问客服。")
        result = await self.both(text)
        self.assertIn("因为登录按钮", result.split("\n\n")[0])
        self.assertIn("1. 把登录按钮", result)
        self.assertIn("2. 保留密码找回入口", result)
        self.assertNotIn("3. ", result)

    async def test_dense_actions_do_not_absorb_explanation(self):
        raw = ("我觉得现在应用里的按钮太多了，有些功能也不好用。大家提了不少意见，我希望这次能一起处理。"
               "精简登录页面。增加夜间模式。修复导出问题。这样大家以后就不用来回找入口了。")
        result = await self.both(raw)
        self.assertIn("1. 精简登录页面。\n2. 增加夜间模式。\n3. 修复导出问题。", result)
        self.assertNotIn("4. ", result)

    async def test_independent_topics_with_a_connected_follow_up(self):
        text = ("我觉得当前工具的设置页面里选项太多了。因为没有说明，第一次打开时我不知道从哪里开始。"
                "我的建议是简化入口。另外，导出的文件需要保留原来的格式。还有，夜间模式最好可以跟随系统。"
                "如果用户关闭了自动切换，就保持当前主题。")
        result = await self.both(text)
        self.assertIn("1. 简化入口。\n2. 导出的文件需要保留原来的格式。\n3. 夜间模式", result)
        self.assertIn("跟随系统。如果用户关闭了自动切换", result)
        self.assertNotIn("4. ", result)
