import json
import os
import stat
import sys
import tempfile
import unittest
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dayview  # noqa: E402

DAY = "2026-12-01"


def T(h, m):
    return int(datetime(2026, 12, 1, h, m).timestamp())


def rec(t, **kw):
    r = {"ts": datetime.fromtimestamp(t).astimezone().isoformat(timespec="seconds"), "t": t}
    r.update(kw)
    return r


def stats(**kw):
    s = {"day": DAY, "work_start": "09:00", "work_end": "10:00", "counts": {"water": 0, "refill": 0, "toilet": 0},
         "meals": {"breakfast": None, "lunch": None, "dinner": None, "tea": None}, "nap": None,
         "away_blocks": [], "water_gaps": [], "app_blocks": [], "screenshots": [],
         "extra_counts": {}, "meds": None, "coffee_after_16": [], "sessions": {}, "session_minutes": {},
         "longest_sitting": None}
    s.update(kw)
    return s


VIEW = {"headline": "h", "items": [{"name": "写论文", "minutes": 30, "note": ""},
                                   {"name": "微信", "minutes": 5, "note": ""}],
        "timeline": [{"start": "09:00", "end": "09:30", "text": "a", "item": 1},
                     {"start": "09:30", "end": "09:35", "text": "b", "item": 2}]}


class TimeTest(unittest.TestCase):
    def test_day_minutes_wrap_at_four(self):
        self.assertEqual(dayview.day_min("04:00"), 0)
        self.assertEqual(dayview.day_min("03:59"), 1439)
        self.assertEqual(dayview.day_min("00:30"), 1230)

    def test_fmt_minutes(self):
        self.assertEqual(dayview.fmt_minutes(45), "45 分钟")
        self.assertEqual(dayview.fmt_minutes(60), "1 小时")
        self.assertEqual(dayview.fmt_minutes(110), "1 小时 50 分")

    def test_in_front_minutes_skips_long_away(self):
        s = stats(work_start="09:00", work_end="12:00",
                  away_blocks=[{"start": "10:00", "end": "11:00", "minutes": 60},
                               {"start": "12:30", "end": "13:30", "minutes": 60}])
        self.assertEqual(dayview.in_front_minutes(s), 120)
        self.assertEqual(dayview.in_front_minutes(stats(work_start=None)), 0)

    def test_span_ending_at_day_boundary(self):
        self.assertEqual(dayview.span("23:30", "04:00"), (1170, 1440))
        self.assertEqual(dayview.span("09:00", "09:00"), (300, 301))

    def test_unfinished_session_is_not_zero_minutes(self):
        m = {"stats": stats(sessions={"exercise": [{"start": "18:00", "end": None, "minutes": None}]},
                            session_minutes={"exercise": 0})}
        out = dayview.render_body(m)
        self.assertIn("18:00 开始，未结束", out)
        self.assertNotIn("0 分钟", out)


class ViewTest(unittest.TestCase):
    def write(self, content):
        d = tempfile.mkdtemp()
        p = os.path.join(d, "v.json")
        with open(p, "w", encoding="utf-8") as f:
            f.write(content)
        return p

    def test_missing_or_broken_sidecar_is_none(self):
        self.assertIsNone(dayview.load_view("/nonexistent/x.json"))
        self.assertIsNone(dayview.load_view(self.write("{not json")))
        self.assertIsNone(dayview.load_view(self.write('{"items": 3, "timeline": []}')))

    def test_bad_entries_are_dropped_or_neutralised(self):
        v = dayview.load_view(self.write(json.dumps({
            "items": [{"name": "A", "minutes": "x"}, {"oops": 1}],
            "timeline": [{"start": "9:00", "end": "10:00", "item": 1},
                         {"start": "09:00", "end": "bad", "item": 7, "text": 3}]})))
        self.assertEqual([i["name"] for i in v["items"]], ["A"])
        self.assertIsNone(v["items"][0]["minutes"])
        self.assertEqual(len(v["timeline"]), 1)
        self.assertEqual(v["timeline"][0], {"start": "09:00", "end": None, "item": None, "text": ""})
        self.assertEqual(v["headline"], "")

    def test_item_numbers_survive_a_dropped_item(self):
        v = dayview.load_view(self.write(json.dumps({
            "items": [{"bad": 1}, {"name": "A"}, {"name": "B"}],
            "timeline": [{"start": "09:00", "end": "10:00", "item": 2},
                         {"start": "10:00", "end": "11:00", "item": 1}]})))
        self.assertEqual([t["item"] for t in v["timeline"]], [1, None])


class MarkdownTest(unittest.TestCase):
    MD = ("# 12月1日 周二\n\n<!-- 自动小结 开始 -->\n## 小结\n- x\n<!-- 自动小结 结束 -->\n\n"
          "## 我的日记\n今天还行。\n\n- 一\n- 二\n\n## 复盘\n明天早起\n")

    def test_sections(self):
        self.assertEqual(dayview.md_section(self.MD, "我的日记"), "今天还行。\n\n- 一\n- 二")
        self.assertEqual(dayview.md_section(self.MD, "复盘"), "明天早起")
        self.assertEqual(dayview.md_section("# t\n", "复盘"), "")

    def test_render_text_escapes_and_lists(self):
        out = dayview.render_text("a <b>x</b>\nb\n\n- <script>")
        self.assertEqual(out, "<p>a &lt;b&gt;x&lt;/b&gt;<br>b</p><ul><li>&lt;script&gt;</li></ul>")


class CategoryTest(unittest.TestCase):
    def test_sidecar_colours_slots_by_item(self):
        legend, slots = dayview.categories(stats(), dayview.load_view_dict(VIEW))
        i = dayview.day_min("09:00") // 10
        self.assertEqual(slots[i], {1: 10})
        self.assertEqual(slots[i + 3], {2: 5})
        self.assertEqual(legend[0]["color"], dayview.INKS[0])
        self.assertEqual(legend[1]["color"], dayview.GREY)  # 微信 stays grey

    def test_computer_time_outside_timeline_is_other(self):
        s = stats(app_blocks=[{"start": "11:00", "end": "11:10", "minutes": 10, "app": "Edge", "title": ""}])
        _, slots = dayview.categories(s, dayview.load_view_dict(VIEW))
        self.assertEqual(slots[dayview.day_min("11:00") // 10], {"other": 10})

    def test_without_sidecar_colours_by_app(self):
        s = stats(app_blocks=[{"start": "09:00", "end": "09:20", "minutes": 20, "app": "Word", "title": ""},
                              {"start": "09:20", "end": "09:25", "minutes": 5, "app": "微信", "title": ""}])
        legend, slots = dayview.categories(s, None)
        self.assertEqual([e["name"] for e in legend], ["Word"])
        self.assertEqual(slots[dayview.day_min("09:20") // 10], {"other": 5})

    def test_block_crossing_four_am_stays_in_range(self):
        s = stats(app_blocks=[{"start": "03:55", "end": "03:59", "minutes": 4, "app": "Word", "title": ""}])
        _, slots = dayview.categories(s, None)
        self.assertEqual(slots[143], {1: 4})


class PageTest(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.sum = tempfile.mkdtemp()
        folder = os.path.join(self.root, DAY)
        os.makedirs(os.path.join(folder, "shots"))
        open(os.path.join(folder, "shots", "0905.jpg"), "wb").close()
        acts = [rec(T(9, m), type="focus", app="Word", bundle="x.w", title="<script>x</script>")
                for m in range(0, 40, 4)]
        with open(os.path.join(folder, "activity.jsonl"), "w") as f:
            f.write("".join(json.dumps(r) + "\n" for r in acts))
        evs = [rec(T(9, 10), type="tap", kind="water", via="hotkey"),
               rec(T(9, 12), type="tap", kind="toilet", via="hotkey")]
        evs.append(rec(T(9, 13), type="undo", target_ts=evs[1]["ts"]))
        with open(os.path.join(folder, "events.jsonl"), "w") as f:
            f.write("".join(json.dumps(r) + "\n" for r in evs))
        self.now = T(23, 0)

    def page(self):
        return dayview.build_page(self.root, self.sum, DAY, now=self.now)

    def test_live_page_without_summary(self):
        html = self.page()
        self.assertIn("实时数据", html)
        self.assertIn("还没写", html)
        self.assertIn('data-shot="0"', html)
        self.assertIn("💧 09:10 喝水", html)
        self.assertNotIn("🚻", html.split("一天 144 格")[1].split("做了什么")[0])  # undone tap hidden
        self.assertNotIn("<script>x</script>", html)

    def test_summary_page_uses_headline_and_diary(self):
        os.makedirs(os.path.join(self.sum, ".view"))
        with open(os.path.join(self.sum, ".view", DAY + ".json"), "w", encoding="utf-8") as f:
            json.dump(VIEW, f, ensure_ascii=False)
        with open(os.path.join(self.sum, DAY + ".md"), "w", encoding="utf-8") as f:
            f.write(MarkdownTest.MD)
        html = self.page()
        self.assertNotIn("实时数据", html)
        self.assertIn('<p class="headline">h</p>', html)
        self.assertIn("今天还行。", html)
        self.assertIn("hammerspoon://daylog-edit?day=" + DAY, html)

    def test_after_midnight_shots_sort_last(self):
        open(os.path.join(self.root, DAY, "shots", "0030.jpg"), "wb").close()
        html = self.page()
        self.assertLess(html.index('alt="09:05 的截图"'), html.index('alt="00:30 的截图"'))

    def test_only_todays_page_reloads_itself(self):
        self.assertIn("location.reload()", self.page())          # now=23:00 on DAY
        self.now = T(23, 0) + 86400                                # next day
        self.assertNotIn("location.reload()", self.page())

    def test_empty_day(self):
        html = dayview.build_page(self.root, self.sum, "2026-11-30", now=self.now)
        self.assertIn("这一天还没有记录", html)

    def test_cli_writes_readable_file(self):
        out = os.path.join(self.sum, DAY + ".html")
        dayview.main(["--root", self.root, "--summary-dir", self.sum, "--day", DAY])
        self.assertTrue(os.path.exists(out))
        self.assertEqual(stat.S_IMODE(os.stat(out).st_mode), 0o644)
        self.assertEqual([n for n in os.listdir(self.sum) if n.endswith(".tmp")], [])


class TestReadingOnPage(unittest.TestCase):
    def test_kinds_match_config(self):
        import re
        cfg = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "config.lua"), encoding="utf-8").read()
        found = re.findall(r'(\w+)\s*=\s*\{ label = "([^"]+)",\s*emoji = "([^"]+)"', cfg)
        self.assertGreater(len(found), 10)
        for kind, label, emoji in found:
            self.assertEqual(dayview.KINDS.get(kind), (emoji, label), kind)

    def test_reading_time_in_body(self):
        stats = {"sessions": {"reading": [{"start": "10:00", "end": "11:00", "minutes": 60}]},
                 "session_minutes": {"reading": 60}}
        self.assertIn("📖 看书 1 小时", dayview.render_body({"stats": stats}))


if __name__ == "__main__":
    unittest.main()
