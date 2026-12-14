"""Synthetic audio responses for mixed-language dictation."""
import asyncio
import unittest
from unittest.mock import AsyncMock, patch

from server import engine


PCM = b"\x01\x00" * 3200
ZH = "language Chinese<asr_text>"
YUE = "language Cantonese<asr_text>"


class MixedSpeechTests(unittest.IsolatedAsyncioTestCase):
    async def test_ambiguous_sound_requires_audio_confirmation(self):
        for header, original, replay, expected in [
            (ZH, "请问这个卡丁Plan怎么开通？", "请问这个 coding plan 怎么开通？", "请问这个 coding plan 怎么开通？"),
            (ZH, "先别重置两个头杆靠近看。", "先别重置两个 coding plan。", "先别重置两个 coding plan。"),
            (ZH, "目前有三个头杆靠近看。", "目前有三个 coding plan.", "目前有三个 coding plan。"),
            (ZH, "试过两个头杆靠近看", "试过两个 coding plan", "试过两个 coding plan。"),
            (ZH, "头杆靠近看还没重置。", "coding plan 还没重置。", "coding plan 还没重置。"),
            (ZH, "我们四个头杆靠近看下周到期。", "我们四个 coding plan 下周到期。", "我们四个 coding plan 下周到期。"),
            (ZH, "我们还有三个头杆靠近看。", "我们还有三个 token coding plan。", "我们还有三个 token coding plan。"),
            (ZH, "这两个靠近看还有多少额度？", "这两个 coding plan 还有多少额度？", "这两个 coding plan 还有多少额度？"),
            (ZH, "这个月的 calling plan 额度用完了。", "这个月的 coding plan 额度用完了。", "这个月的 coding plan 额度用完了。"),
            (YUE, "呢个putting plan仲有几多额度？", "呢个coding plan仲有几多额度？", "呢個 coding plan 仲有幾多額度？"),
            (YUE, "嗰两个putting plan用咗几多？", "嗰两个coding plan用咗几多？", "嗰兩個 coding plan 用咗幾多？"),
            (YUE, "我哋有两个poaching plan。", "我哋有两个coding plan。", "我哋有兩個 coding plan。"),
        ]:
            with self.subTest(original=original), patch.object(
                    engine, "chat", AsyncMock(side_effect=[header+original, header+replay])) as model:
                raw, lang = await engine.recognize(None, PCM)
                self.assertEqual(await engine.tidy(None, raw, lang), expected)
                self.assertEqual(model.await_count, 2)
                first, second = [call.args[2] for call in model.await_args_list]
                self.assertEqual([m["role"] for m in first], ["user"])
                self.assertEqual(second[0], {"role":"system", "content":"coding plan"})
                self.assertEqual(second[1:], first)

    async def test_ordinary_or_protected_speech_skips_replay(self):
        for original in [
            "把照片放大，靠近看细节。", "你们四个靠近看。", "这个靠近看才清楚。", "把头杆靠近看看。",
            "这四个套餐的额度放大，靠近看。", "球杆的头杆靠近看才看得清。",
            "你们两个靠近看，套餐写在这。", "这张电话卡的 calling plan 还有多少额度？",
            "检查涂层的 coating plan。", "I need a coating plan for these pipes.",
            "她说「这个卡丁 Plan 怎么开通」。", "去开卡丁车。", "这个 code plan 怎么用？",
            "现在用 plan B。", "我的 calling plan 有国际通话。", "我在学高尔夫，看这个 putting plan。",
            "Let's check the putting plan.", "套餐已经开通了。", "这个 coding plan 的额度还没重置。",
            "这个 https://example.org/卡丁plan 的链接。", "确认卡丁planet的拼写。",
            "去 www.example.org/卡丁plan 看看。", "联系 卡丁plan@example.org。",
            "文件名是 `卡丁plan`。", "去开通 A_cordingPlan 的权限。",
        ]:
            with self.subTest(original=original), patch.object(engine, "chat", AsyncMock(return_value=ZH+original)) as model:
                self.assertEqual(await engine.recognize(None, PCM), (original, "zh"))
                self.assertEqual(model.await_count, 1)

    async def test_unconfirmed_or_unrelated_edits_keep_first_pass(self):
        original = "明天先别重置两个头杆靠近看。"
        for replay in [
            ZH+original, ZH+"明天先别重置两个靠近看。", ZH+"明天先别重置两个 code plan。",
            ZH+"今天先别重置两个 coding plan。", ZH+"明天先重置两个 coding plan。",
            ZH+"明天先别重置三个 coding plan。", ZH+"明天先别重置两个 coding plan？",
            ZH+"明天先别重置两个 coding plan 和一个账号。", ZH+"coding plan", ZH+"",
            TimeoutError(), ValueError("truncated"),
        ]:
            with self.subTest(replay=replay), patch.object(engine,"chat",AsyncMock(side_effect=[ZH+original,replay])) as model:
                self.assertEqual(await engine.recognize(None,PCM), (original,"zh"))
                self.assertEqual(model.await_count,2)

    async def test_replay_cancellation_propagates(self):
        with patch.object(engine,"chat",AsyncMock(side_effect=[ZH+"这个卡丁plan怎么开通？",asyncio.CancelledError()])):
            with self.assertRaises(asyncio.CancelledError):
                await engine.recognize(None,PCM)

    async def test_unheard_extra_word_is_never_added(self):
        original = "刚开通了卡丁plan"
        with patch.object(engine, "chat", AsyncMock(side_effect=[ZH+original, ZH+"刚开通了 token coding plan"])):
            self.assertEqual(await engine.recognize(None, PCM), (original, "zh"))

    async def test_coating_requires_unprompted_audio_evidence_too(self):
        original = "我想试下coating plan先。"
        intended = "我想试下coding plan先。"
        for alternate in [intended, original, "我想试下cooking plan先。", "我唔想试下coding plan先。"]:
            with self.subTest(alternate=alternate), patch.object(
                    engine, "chat", AsyncMock(side_effect=[YUE+original,YUE+intended,YUE+alternate])) as model:
                expected = intended if alternate == intended else original
                self.assertEqual(await engine.recognize(None,PCM), (expected, "yue"))
                messages = model.await_args_list[-1].args[2]
                self.assertEqual(model.await_count, 3)
                self.assertEqual([m["role"] for m in messages], ["user"])
                self.assertNotEqual(messages, model.await_args_list[0].args[2])
