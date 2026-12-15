"""A list is a single dictation. Never number an explanation or a pending condition."""
import unittest
from unittest.mock import AsyncMock, patch

from processing import offline
from server import engine


class OutlineTests(unittest.IsolatedAsyncioTestCase):
    async def check_both(self, raw, expected, lang="zh"):
        parts = [(p,lang) for p in ([raw] if isinstance(raw,str) else raw)]
        await self.check_parts(parts,expected)

    async def check_parts(self, parts, expected):
        with patch.object(engine,"chat",AsyncMock(side_effect=TimeoutError())), \
             patch.object(offline,"_chat",return_value=""):
            server = await engine.assemble(None,[AsyncMock(return_value=p)() for p in parts])
            self.assertEqual(server,expected)
            self.assertEqual(offline.assemble(parts,None),expected)

    async def test_explicit_lists_keep_context_and_scope(self):
        for source, expected in [
            ("明天有三件事，第一，整理合同。第二，确认预算。第三，预约会议室。",
             "明天有三件事：\n1. 整理合同。\n2. 确认预算。\n3. 预约会议室。"),
            ("现在有两个问题，一个是登录很慢，另一个是图片打不开。",
             "现在有两个问题：\n1. 登录很慢。\n2. 图片打不开。"),
            ("第一件事是确认预算，第二件事是联系 Alice，第三件事是准备 demo。",
             "1. 确认预算。\n2. 联系 Alice。\n3. 准备 demo。"),
            ("一是登录超时，二是导出失败。", "1. 登录超时。\n2. 导出失败。"),
            ("登录还是很慢。这第一。第二，图片加载失败。",
             "1. 登录还是很慢。\n2. 图片加载失败。"),
            ("登录还是很慢，这第一第二图片加载失败。",
             "1. 登录还是很慢。\n2. 图片加载失败。"),
            ("我有两个问题，附件打不开，这是第一点。第二个是导出超时。",
             "我有两个问题：\n1. 附件打不开。\n2. 导出超时。"),
            ("清单已更新，这是第一件事。第二，检查预算。第三，发给小王。",
             "1. 清单已更新。\n2. 检查预算。\n3. 发给小王。"),
            ("第一，下午三点，不对，四点半开会。第二，预算还没确认，先别发给客户，等我确认。",
             "1. 下午四点半开会。\n2. 预算还没确认，先别发给客户，等我确认。"),
            (["第一，今天就发给客户。预算还没确认。","算了，先别发，等我确认。第二，明天联系小李。"],
             "1. 预算还没确认，先别发给客户，等我确认。\n2. 明天联系小李。"),
            ("第一，预算是1,250.50元。第二，会议改到14:30。","1. 预算是1,250.50元。\n2. 会议改到14:30。"),
            ("今天有两件事：联系供应商，整理合同。", "今天有两件事：\n1. 联系供应商。\n2. 整理合同。"),
            ("今天要做三件事，一，整理报告，二，发给小王，三，联系客户。",
             "今天要做三件事：\n1. 整理报告。\n2. 发给小王。\n3. 联系客户。"),
            ("有两个问题，一个是登录太慢，一个是页面打不开。","有两个问题：\n1. 登录太慢。\n2. 页面打不开。"),
            ("我有两件事，第一个呢，就是整理合同，第二个呢，就是提交申请。",
             "我有两件事：\n1. 整理合同。\n2. 提交申请。"),
            ("第一件事是整理合同第二件事是预约会议室","1. 整理合同。\n2. 预约会议室。"),
            ("有三件事第一整理合同第二联系小王第三修改合同",
             "有三件事：\n1. 整理合同。\n2. 联系小王。\n3. 修改合同。"),
            ("首先，联系小王，其次，整理合同，最后，订机票。","1. 联系小王。\n2. 整理合同。\n3. 订机票。"),
            ("购物清单，牛奶、鸡蛋、香蕉。","购物清单：\n1. 牛奶。\n2. 鸡蛋。\n3. 香蕉。"),
            ("第一，打开 https://example.com/a?x=2。第二，联系 help@example.com。",
             "1. 打开 https://example.com/a?x=2。\n2. 联系 help@example.com。"),
            ("嗯，第一，第一的话呢就是，登录已经修好，然后呢，然后第二个就是，那个，导出明天修。",
             "1. 登录已经修好。\n2. 导出明天修。"),
        ]:
            with self.subTest(raw=source):
                await self.check_both(source,expected)

    async def test_multiple_tasks_without_saying_first_and_second(self):
        for raw,expected in [
            ("买牛奶，取快递，交电费。","1. 买牛奶。\n2. 取快递。\n3. 交电费。"),
            ("明天记得买牛奶，取快递，还有给妈妈打电话。",
             "明天记得：\n1. 买牛奶。\n2. 取快递。\n3. 给妈妈打电话。"),
            ("先把合同发给小王，然后帮我订一下明天的车票。另外提醒小李下午开会。",
             "1. 先把合同发给小王。\n2. 帮我订一下明天的车票。\n3. 提醒小李下午开会。"),
            ("周三开会，周五交报告。","1. 周三开会。\n2. 周五交报告。"),
            ("明天记得买牛奶取快递，还有给妈妈打电话。",
             "明天记得：\n1. 买牛奶。\n2. 取快递。\n3. 给妈妈打电话。"),
            ("今天上午九点开会，明天下午两点去医院。","1. 今天上午九点开会。\n2. 明天下午两点去医院。"),
            ("先准备材料，另外不要把预算给客户，等我确认。",
             "1. 先准备材料。\n2. 不要把预算给客户，等我确认。"),
            ("登录页面打不开。另外，导出的表格没有标题。","1. 登录页面打不开。\n2. 导出的表格没有标题。"),
        ]:
            with self.subTest(raw=raw):
                await self.check_both(raw,expected)

    async def test_cantonese_and_english(self):
        await self.check_both("有兩件事，第一聽日約阿明食飯，第二記得交報告。",
                              "有兩件事：\n1. 聽日約阿明食飯。\n2. 記得交報告。","yue")
        await self.check_both("第一就係聽日我冇時間，第二就係份報告未做完，唔好發俾客戶。",
                              "1. 聽日我冇時間。\n2. 份報告未做完，唔好發俾客戶。","yue")
        await self.check_both("First, call Alice. Second, review the budget. Third, book the meeting room.",
                              "1. Call Alice.\n2. Review the budget.\n3. Book the meeting room.","en")
        await self.check_both("First, call Alice, second, review the budget, third, book the meeting room.",
                              "1. Call Alice.\n2. Review the budget.\n3. Book the meeting room.","en")
        await self.check_both("I have two things. First, call Alice. Second, confirm the budget.",
                              "I have two things:\n1. Call Alice.\n2. Confirm the budget.","en")
        await self.check_both("Call Alice, book a flight, and send the report.",
                              "1. Call Alice.\n2. Book a flight.\n3. Send the report.","en")

    async def test_mixed_list_preserves_script_per_item(self):
        for parts,expected in [
            ([("第一，明天联系客户。","zh"),("第二，记得交报告。","yue"),("第三，call Alex.","en")],
             "1. 明天联系客户。\n2. 記得交報告。\n3. Call Alex."),
            ([("第一，記得交報告。","yue"),("第二，記得交報告。","zh")],
             "1. 記得交報告。\n2. 记得交报告。"),
            ([("First, call Alex.","en"),("第二，聯絡客戶。","yue")],
             "1. Call Alex.\n2. 聯絡客戶。"),
            ([("第一，聽日幫忙訂位。第二，記得交報告。","auto")],
             "1. 聽日幫忙訂位。\n2. 記得交報告。"),
        ]:
            with self.subTest(parts=parts):
                await self.check_parts(parts,expected)

    async def test_keep_related_information_and_protected_numbers_together(self):
        for raw in [
            "预算还没确认，先别发给客户，等我确认。", "如果今天能确认预算，就把合同发给客户。",
            "不是明天开会，是后天开会。", "周三或者周五开会，你觉得哪个时间合适？",
            "第一阶段试用，第二阶段再推广。", "第一版有问题，第二版已经好了。",
            "先做调研，这是第一阶段。第二阶段再试用。", "跑完全程，这是第一。第二名还在路上。",
            "第一次开会，第二次开会都在这里。", "有两个时间可选，周三或者周五。",
            "第一个客户要发合同，第二个客户想改期。", "第一个版本没问题，第二个版本还没试。",
            "我买的书，写得挺好。", "我今天买到牛奶了，拿到家发现过期了。",
            "今天下午两点开会，地点在一楼，记得带电脑。", "一，二，三。",
            "下午两点，开始录音，记得戴耳机。", "1,250元是成本，2,350元是报价。",
            "第一，打电话给我。第二，如果还有时间就联系小王。第三。",
            "第一点五公里和第二点五公里都标出来。", "这个报价一是没税，二是金额不对。",
            "预算审批后再发给小王，或者等我明天确认。",
            "项目一是内部项目，项目二是外部项目。", "他原话是“第一，打电话，第二，交报告”。",
            "我先问 Alice 确认，然后告诉你。", "有三个问题，第一个是速度慢，第二个是卡顿。",
            "第一，先测试。第三，提交申请。", "今天就发给客户。明天先不要发。",
            "先整理合同，再发给小王，等他确认后再通知大家。", "先别联系客户，等我说可以再联系。",
            "这个 project 我还没确认，先不要发给客户。", "先试一下，然后再决定要不要推广。",
            "费用是1,250.50元，下午3点半支付。", "会议定在星期一上午十点，地点不变。",
        ]:
            with self.subTest(raw=raw):
                await self.check_both(raw,raw)

    async def test_single_correction_and_silence(self):
        await self.check_both("今天就发给客户。预算还没确认。算了，先别发，等我确认。",
                              "预算还没确认，先别发给客户，等我确认。")
        await self.check_both("", "")
