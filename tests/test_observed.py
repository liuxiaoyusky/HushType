import unittest

from processing.guard import finalize


class ObservedTests(unittest.TestCase):
    def test_spoken_corrections(self):
        for raw, lang, expected in [
            ("嗯那个我们明天下午3点不对，四点半见吧。", "zh", "我们明天下午四点半见吧。"),
            ("嗯，我想约明天下午3点，不对，改到4点半，记得带上电脑。", "zh", "我想约明天下午4点半，记得带上电脑。"),
            ("Let's meet on Tuesday. Sorry, Thursday, please do not send the invite yet.", "en",
             "Let's meet on Thursday, please do not send the invite yet."),
            ("我聽日呢，應該係，呃，冇時間過嚟", "yue", "我聽日應該冇時間過嚟。"),
            ("我聽日應該，系，冇時間過嚟，唔好幫我改時間。", "yue", "我聽日應該係冇時間過嚟，唔好幫我改時間。"),
            ("这个project我还没确认，先不要发给客户。", "zh", "这个 project 我还没确认，先不要发给客户。"),
            ("我想问星期三不对吗？", "zh", "我想问星期三不对吗？"),
            ("我唔係話聽日，我話今日。", "yue", "我唔係話聽日，我話今日。"),
            ("I go on Tuesday. Sorry, Thursday is my day off.", "en", "I go on Tuesday. Sorry, Thursday is my day off."),
        ]:
            with self.subTest(raw=raw):
                self.assertEqual(finalize(raw,"",lang),expected)

    def test_language_switch_in_one_asr_chunk(self):
        raw = ("嗯那个我們明天下午3點不對，四點半見吧。這個project我還沒確認，先不要發給客戶。"
               "我听日应该冇时间过嚟，唔好帮我改时间。Let's meet on Tuesday, sorry, Thursday.")
        expected = ("我们明天下午四点半见吧。这个 project 我还没确认，先不要发给客户。"
                    "我聽日應該冇時間過嚟，唔好幫我改時間。Let's meet on Thursday.")
        for language in ["auto", "zh", "yue"]:
            with self.subTest(language=language):
                self.assertEqual(finalize(raw, "", language), expected)
                self.assertEqual(finalize(raw, expected.replace("聽日", "今日"), language), expected)

    def test_cantonese_continuation_preserves_vernacular(self):
        raw = "聽日幫我問佢。時間改到四點半。個會議唔好取消。"
        self.assertEqual(finalize(raw, "", "yue"), raw)

    def test_mandarin_then_cantonese_in_one_sentence(self):
        raw = "這個項目還沒確認，聽日唔好幫我發。"
        self.assertEqual(finalize(raw, "", "zh"), "这个项目还没确认，聽日唔好幫我發。")

    def test_preserve_point_counts(self):
        raw = "这个方案有三点不对，四点要重新确认。"
        self.assertEqual(finalize(raw, "这个方案有四点要重新确认。", "zh"), raw)

    def test_cantonese_speech_fillers(self):
        for raw in ["我听日呢，应该系，呃，冇时间过嚟", "我聽日呢，應該係，呃，冇時間過嚟"]:
            with self.subTest(raw=raw):
                self.assertEqual(finalize(raw, "我今日應該冇時間過嚟。", "yue"), "我聽日應該冇時間過嚟。")
        self.assertEqual(finalize("我聽日應該係冇時間過嚟", "", "yue"), "我聽日應該係冇時間過嚟。")

    def test_synthesized_cantonese_pause_without_comma(self):
        raw = "我听日呢应该，系啊冇时间过嚟，唔好帮我改时间。"
        self.assertEqual(finalize(raw, "", "yue"), "我聽日應該冇時間過嚟，唔好幫我改時間。")

    def test_model_needed_only_for_eligible_boundary(self):
        from processing.guard import may_add_comma
        self.assertFalse(may_add_comma("这个 project 我还没确认，先不要发给客户。"))
        self.assertFalse(may_add_comma("我會問佢，跟住話你知。"))
        self.assertFalse(may_add_comma("Let's meet on Thursday."))
        for raw in ["明天再确认然后发给你。", "我會問佢跟住話你知。", "I can check and then reply."]:
            self.assertTrue(may_add_comma(raw))

    def test_english_weekday_missing_comma(self):
        raw = "Let's meet on Tuesday sorry, Thursday, please do not send the invite yet."
        expected = "Let's meet on Thursday, please do not send the invite yet."
        self.assertEqual(finalize(raw, "", "en"), expected)
        raw = "They left on Tuesday sorry, Thursday is a holiday."
        self.assertEqual(finalize(raw, "", "en"), raw)
