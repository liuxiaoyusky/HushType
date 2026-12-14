import json
import unittest
from unittest.mock import patch
from processing import offline


class OfflineTests(unittest.TestCase):
    def test_long_recording_never_waits_for_editing_past_worker_budget(self):
        source = "我想说，明天下午的会议还没有确定，先不要发通知。"
        with patch.object(offline.http.client, "HTTPConnection") as connect:
            self.assertEqual(offline.edit(source, "zh", deadline=0), source)
            connect.assert_not_called()

    def test_short_local_sentence_does_not_start_llm(self):
        with patch.object(offline.http.client, "HTTPConnection") as connect:
            self.assertEqual(offline.edit("嗯那个我们明天下午三点不对，四点半见吧", "zh"),
                             "我们明天下午四点半见吧。")
            for clean in ("这个 project 我还没确认，先不要发给客户。",
                          "Let's meet on Thursday, please do not send the invite yet."):
                self.assertEqual(offline.edit(clean, "auto"), clean)
            connect.assert_not_called()

    def test_model_only_reached_over_loopback(self):
        with patch.object(offline.http.client, "HTTPConnection") as connect:
            client = connect.return_value
            response = client.getresponse.return_value
            response.status = 200
            response.read.side_effect = [b'{"model_info":{"arch":"qwen3"}}',
                json.dumps({"done":True,"message":{"content":"我先问 Alice 确认，然后告诉你。"}}).encode()]
            result = offline.edit("我先问 Alice 确认然后告诉你。", "zh")
            self.assertEqual(result, "我先问 Alice 确认，然后告诉你。")
            self.assertEqual(connect.call_count,2)
            self.assertTrue(all(c.args == ("127.0.0.1",11434) and 0 < c.kwargs["timeout"] <= 5
                                for c in connect.call_args_list))
            self.assertEqual(client.request.call_args_list[0].args[:2], ("POST","/api/show"))
            self.assertEqual(client.request.call_args.args[:2], ("POST","/api/chat"))
            self.assertEqual(json.loads(client.request.call_args.args[2])["model"], "qwen3.5:9b")
            self.assertEqual(client.close.call_count,2)

    def test_intro_does_not_turn_a_fact_into_an_opinion(self):
        raw = "我想说的就是那个报告我们已经写完了，写完了，但是预算还没确认，所以先不要发给客户。"
        edit = "报告已经写完，但预算还没确认，所以先不要发给客户。"
        with patch.object(offline, "_chat", side_effect=[edit, "OK"]):
            self.assertEqual(offline.edit(raw, "zh"), edit)
        with patch.object(offline, "_chat", side_effect=["我觉得"+edit, "OK"]) as llm:
            self.assertEqual(offline.edit(raw, "zh"), raw)
            self.assertEqual(llm.call_count, 1)

    def test_bad_edit_redirect_and_outage_keep_original(self):
        source = "我聽日會問佢跟住話你知，唔會改時間。"
        with patch.object(offline.http.client, "HTTPConnection") as connect:
            response = connect.return_value.getresponse.return_value
            response.status = 200
            response.read.side_effect = [b'{"model_info":{"arch":"qwen3"}}',
                json.dumps({"done":True,"message":{"content":"我今日會問佢，跟住話你知，會改時間。"}}).encode()]
            self.assertEqual(offline.edit(source,"yue"),source)
            response.status = 307
            self.assertEqual(offline.edit(source,"yue"),source)
            connect.return_value.getresponse.side_effect = TimeoutError()
            self.assertEqual(offline.edit(source,"yue"),source)
            self.assertEqual(connect.call_count,4)
            self.assertEqual(connect.return_value.close.call_count,4)
