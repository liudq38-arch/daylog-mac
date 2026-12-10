import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import daystats  # noqa: E402

DAY = "2026-12-09"
PREV = "2026-12-08"
SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "daystats.py")


def T(h, m, s=0, day=DAY):
    y, mo, d = map(int, day.split("-"))
    return int(datetime(y, mo, d, h, m, s).timestamp())


def rec(t, **kw):
    r = {"ts": datetime.fromtimestamp(t).astimezone().isoformat(timespec="seconds"), "t": t}
    r.update(kw)
    return r


def focus(t, app, title=""):
    return rec(t, type="focus", app=app, bundle="x." + app, title=title)


def act(t, typ):
    return rec(t, type=typ)


def tap(t, kind, **kw):
    return rec(t, type="tap", kind=kind, via="hotkey", **kw)


class Base(unittest.TestCase):
    def setUp(self):
        self._td = tempfile.TemporaryDirectory()
        self.addCleanup(self._td.cleanup)
        self.root = self._td.name

    def write(self, name, records, day=DAY, raw=None):
        d = os.path.join(self.root, day)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, name), "w") as f:
            for r in records:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
            if raw:
                f.write(raw)

    def stats(self, until=None, day=DAY):
        return daystats.build_stats(self.root, day, until if until else T(23, 59))


class TestCounts(Base):
    def test_undone_tap_not_counted(self):
        a, b = tap(T(9, 0), "water"), tap(T(10, 0), "water")
        self.write("events.jsonl", [a, b, tap(T(11, 0), "toilet"), tap(T(11, 5), "refill"),
                                    rec(T(9, 1), type="undo", target_ts=a["ts"]),
                                    rec(T(12, 0), type="reminder", kind="water")])
        self.assertEqual(self.stats()["counts"], {"water": 2, "refill": 1, "toilet": 1})  # refill counts as water

    def test_missing_files_and_bad_lines(self):
        s = self.stats()
        self.assertEqual(s["counts"], {"water": 0, "refill": 0, "toilet": 0})
        self.assertIsNone(s["work_start"])
        self.assertIsNone(s["work_end"])
        self.assertEqual(s["app_blocks"], [])
        self.assertEqual(s["screenshots"], [])
        self.write("events.jsonl", [tap(T(9, 0), "water")], raw="{not json\n[1]\n")
        self.assertEqual(self.stats()["counts"]["water"], 1)


class TestRefillCountsAsWater(Base):
    def test_counts_water_includes_refill(self):
        self.write("events.jsonl", [tap(T(9, 0), "water"), tap(T(10, 0), "refill"), tap(T(11, 0), "refill")])
        self.assertEqual(self.stats()["counts"], {"water": 3, "refill": 2, "toilet": 0})


class TestActivityTypes(Base):
    def test_ignored_bundle_focus_dropped(self):
        n = rec(T(9, 0), type="focus", app="通知中心", bundle="com.apple.notificationcenterui", title="")
        self.write("activity.jsonl", [n, focus(T(9, 10), "A"), rec(T(9, 30), type="focus", app="x",
                   bundle="com.apple.Spotlight", title=""), focus(T(10, 0), "B"), act(T(10, 30), "lock")])
        s = self.stats()
        self.assertEqual(s["work_start"], "09:10")
        self.assertEqual([b["app"] for b in s["app_blocks"]], ["A", "B"])

    def test_work_start_skips_lock_and_idle_start(self):
        self.write("activity.jsonl", [act(T(4, 5), "lock"), act(T(4, 6), "idle_start"),
                                      focus(T(9, 0), "A"), focus(T(10, 0), "B")])
        self.assertEqual(self.stats()["work_start"], "09:00")

    def test_work_end_trailing_idle_start_then_lock(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(17, 30), "idle_start"), act(T(17, 40), "lock")])
        self.assertEqual(self.stats()["work_end"], "17:25")

    def test_work_end_trailing_lock_and_sleep(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(17, 30), "lock")])
        self.assertEqual(self.stats()["work_end"], "17:30")
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(17, 20), "sleep")])
        self.assertEqual(self.stats()["work_end"], "17:20")

    def test_work_end_closed_away_uses_last_activity(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(12, 0), "lock"), act(T(12, 40), "unlock")])
        self.assertEqual(self.stats()["work_end"], "12:40")


class TestWork(Base):
    def test_work_start_end_and_until(self):
        self.write("activity.jsonl", [focus(T(9, 5), "A"), focus(T(10, 0), "B"), focus(T(18, 0), "C")])
        s = self.stats(until=T(12, 0))
        self.assertEqual(s["work_start"], "09:05")
        self.assertEqual(s["work_end"], "10:00")

    def test_work_end_idle_start_minus_300(self):
        self.write("activity.jsonl", [focus(T(9, 5), "A"), act(T(10, 0), "idle_start")])
        self.assertEqual(self.stats()["work_end"], "09:55")


class TestAway(Base):
    def test_away_blocks_threshold_and_merge(self):
        self.write("activity.jsonl", [
            focus(T(9, 0), "A"),
            act(T(12, 10), "idle_start"), act(T(13, 5), "idle_end"),
            act(T(15, 0), "idle_start"), act(T(15, 20), "idle_end"),
            act(T(16, 0), "lock"), act(T(16, 10), "idle_start"), act(T(16, 40), "unlock"),
            act(T(16, 50), "idle_end"),
        ])
        # idle_start is written 5 min after the last input, so its period starts 5 min earlier;
        # 15:00 idle -> 14:55-15:20 is 25 min, under the 30 min threshold
        self.assertEqual(self.stats()["away_blocks"], [
            {"start": "12:05", "end": "13:05", "minutes": 60},
            {"start": "16:00", "end": "16:50", "minutes": 50},
        ])

    def test_idle_start_uses_recorded_idle_seconds(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"),
                                      rec(T(10, 0), type="idle_start", idle=420), act(T(11, 0), "idle_end")])
        s = self.stats()
        self.assertEqual(s["away_blocks"], [{"start": "09:53", "end": "11:00", "minutes": 67}])

    def test_idle_start_bad_idle_falls_back_to_300(self):
        for bad in (True, "420", -5, None):
            self.write("activity.jsonl", [focus(T(9, 0), "A"),
                                          rec(T(10, 0), type="idle_start", idle=bad), act(T(11, 0), "idle_end")])
            self.assertEqual(self.stats()["away_blocks"][0]["start"], "09:55", bad)

    def test_idle_backdate_stops_at_first_record_of_day(self):
        self.write("activity.jsonl", [rec(T(4, 2), type="idle_start", idle=3000), act(T(5, 0), "idle_end")])
        self.assertEqual(self.stats()["away_blocks"], [{"start": "04:02", "end": "05:00", "minutes": 58}])

    def test_work_end_uses_recorded_idle(self):
        self.write("activity.jsonl", [focus(T(9, 5), "A"), rec(T(10, 0), type="idle_start", idle=420)])
        self.assertEqual(self.stats()["work_end"], "09:53")

    def test_open_period_runs_to_until(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(10, 0), "sleep")])
        self.assertEqual(self.stats(until=T(11, 0))["away_blocks"],
                         [{"start": "10:00", "end": "11:00", "minutes": 60}])


class TestWaterGaps(Base):
    def test_refill_splits_gap(self):
        self.write("events.jsonl", [tap(T(15, 0), "water"), tap(T(16, 30), "refill"), tap(T(18, 0), "water")])
        self.write("activity.jsonl", [focus(T(15, 0), "A")])
        gaps = [g for g in self.stats()["water_gaps"] if g["start"] >= "15:00"]
        self.assertEqual(gaps, [])  # 90 + 90 min, each under 120

    def test_gap_active_minutes(self):
        ev = [tap(T(15, 0), "water"), tap(T(17, 30), "water")]
        self.write("events.jsonl", ev)
        self.write("activity.jsonl", [focus(T(15, 0), "A")])
        gaps = [g for g in self.stats()["water_gaps"] if g["start"] == "15:00"]
        self.assertEqual(gaps, [{"start": "15:00", "end": "17:30", "minutes": 150}])

    def test_gap_excludes_idle(self):
        self.write("events.jsonl", [tap(T(15, 0), "water"), tap(T(17, 30), "water")])
        self.write("activity.jsonl", [focus(T(15, 0), "A"), act(T(16, 0), "idle_start"),
                                      act(T(16, 20), "idle_end"), focus(T(16, 20), "A")])
        gaps = [g for g in self.stats()["water_gaps"] if g["start"] == "15:00"]
        self.assertEqual(gaps, [{"start": "15:00", "end": "17:30", "minutes": 125}])

    def test_edges_and_short_gaps(self):
        self.write("events.jsonl", [tap(T(9, 0), "water"), tap(T(10, 0), "water"),
                                    tap(T(11, 0), "water", ) ])
        self.write("activity.jsonl", [focus(T(8, 0), "A"), focus(T(13, 5), "A")])
        # 08:00->09:00 60 min no; between taps no; last water 11:00 -> work_end 13:05 = 125 yes
        self.assertEqual(self.stats()["water_gaps"], [{"start": "11:00", "end": "13:05", "minutes": 125}])


class TestMealsNap(Base):
    def test_meals(self):
        t = tap(T(16, 0), "tea")
        self.write("events.jsonl", [tap(T(12, 10), "lunch"), t, rec(T(16, 1), type="undo", target_ts=t["ts"])])
        self.assertEqual(self.stats()["meals"],
                         {"breakfast": None, "lunch": "12:10", "dinner": None, "tea": None})

    def test_nap_explicit(self):
        self.write("events.jsonl", [tap(T(13, 0), "nap", phase="start"), tap(T(13, 40), "nap", phase="end")])
        self.assertEqual(self.stats()["nap"],
                         {"start": "13:00", "end": "13:40", "minutes": 40, "inferred": False})

    def test_nap_inferred(self):
        self.write("events.jsonl", [tap(T(13, 0), "nap", phase="start")])
        self.write("activity.jsonl", [focus(T(12, 0), "A"), act(T(13, 25), "wake"), focus(T(13, 30), "A")])
        self.assertEqual(self.stats()["nap"],
                         {"start": "13:00", "end": "13:25", "minutes": 25, "inferred": True})

    def test_nap_inferred_none_and_absent(self):
        self.write("events.jsonl", [tap(T(13, 0), "nap", phase="start")])
        self.assertEqual(self.stats()["nap"],
                         {"start": "13:00", "end": None, "minutes": None, "inferred": True})
        self.write("events.jsonl", [])
        self.assertIsNone(self.stats()["nap"])


class TestAppBlocks(Base):
    def test_merge_split_and_drop(self):
        self.write("activity.jsonl", [
            focus(T(9, 0), "Code", "a.py"), focus(T(9, 10), "Code", "a.py"),   # merge -> 9:00-9:20
            focus(T(9, 20), "Web", "x"), focus(T(9, 20, 30), "Code", ""),      # Web 30s and Code 30s dropped
            focus(T(9, 21), "Web", "x"),
            act(T(9, 40), "idle_start"), act(T(9, 50), "idle_end"),            # short away still cuts (from 9:35)
            focus(T(9, 50), "Web", "x"), focus(T(10, 0), "Web", "x"),
            act(T(10, 10), "lock"),
        ])
        # last record is lock at 10:10 -> work_end 10:10
        blocks = self.stats()["app_blocks"]
        self.assertEqual(blocks, [
            {"start": "09:00", "end": "09:20", "minutes": 20, "app": "Code", "title": "a.py"},
            {"start": "09:21", "end": "09:35", "minutes": 14, "app": "Web", "title": "x"},
            {"start": "09:50", "end": "10:10", "minutes": 20, "app": "Web", "title": "x"},
        ])


class TestAppBlocksResume(Base):
    def test_resumes_after_away_without_focus(self):
        self.write("activity.jsonl", [
            focus(T(9, 0), "Code", "a.py"),
            act(T(9, 30), "idle_start"), act(T(9, 40), "idle_end"),
            focus(T(9, 50), "Web", "x"),
            act(T(10, 0), "lock"), focus(T(10, 5), "Mail", "m"), act(T(10, 30), "unlock"),
            act(T(11, 0), "idle_start"),
        ])
        self.assertEqual(self.stats()["app_blocks"], [
            {"start": "09:00", "end": "09:25", "minutes": 25, "app": "Code", "title": "a.py"},
            {"start": "09:40", "end": "09:50", "minutes": 10, "app": "Code", "title": "a.py"},
            {"start": "09:50", "end": "10:00", "minutes": 10, "app": "Web", "title": "x"},
            {"start": "10:30", "end": "10:55", "minutes": 25, "app": "Mail", "title": "m"},
        ])


class TestBadArgs(unittest.TestCase):
    def test_bad_day_exits_nonzero(self):
        r = subprocess.run([sys.executable, "-I", SCRIPT, "--day", "nope"], capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn("Traceback", r.stderr)


class TestLateNightShots(Base):
    def test_late_night(self):
        self.write("activity.jsonl", [focus(T(22, 0, day=PREV), "A"), focus(T(23, 30, day=PREV), "A"),
                                      act(T(23, 50, day=PREV), "idle_start")], day=PREV)
        self.write("events.jsonl", [tap(T(22, 30, day=PREV), "water"), tap(T(23, 10, day=PREV), "water"),
                                    tap(T(23, 40, day=PREV), "toilet")], day=PREV)
        self.assertEqual(self.stats()["late_night"], {
            "last_activity": "23:45",
            "counts_after_23": {"water": 1, "refill": 0, "toilet": 1}})

    def test_late_night_missing(self):
        self.assertEqual(self.stats()["late_night"], {
            "last_activity": None,
            "counts_after_23": {"water": None, "refill": None, "toilet": None}})

    def test_screenshots(self):
        d = os.path.join(self.root, DAY, "shots")
        os.makedirs(d)
        for n in ("1030.jpg", "0915.jpg", "junk.jpg"):
            open(os.path.join(d, n), "wb").close()
        s = self.stats()["screenshots"]
        self.assertEqual([x["time"] for x in s], ["09:15", "10:30"])
        self.assertEqual(s[0]["path"], os.path.join(os.path.abspath(d), "0915.jpg"))


class TestNewActions(Base):
    def test_none_of_new_taps(self):
        self.write("events.jsonl", [tap(T(9, 0), "water")])
        s = self.stats()
        self.assertEqual(s["extra_counts"], {"stand": 0, "stretch": 0, "coffee": 0, "snack": 0})
        self.assertIsNone(s["meds"])
        self.assertEqual(s["coffee_after_16"], [])
        self.assertEqual(s["sessions"], {"exercise": [], "meeting": [], "reading": []})
        self.assertEqual(s["session_minutes"], {"exercise": 0, "meeting": 0, "reading": 0})
        self.assertIsNone(s["longest_sitting"])
        self.assertEqual(s["counts"], {"water": 1, "refill": 0, "toilet": 0})
        self.assertIn("late_night", s)

    def test_extra_counts_and_meds(self):
        a = tap(T(9, 0), "stand")
        self.write("events.jsonl", [a, tap(T(9, 30), "stand"), tap(T(10, 0), "stretch"),
                                    tap(T(11, 0), "snack"), tap(T(21, 5), "meds"), tap(T(21, 9), "meds"),
                                    rec(T(9, 1), type="undo", target_ts=a["ts"])])
        s = self.stats()
        self.assertEqual(s["extra_counts"], {"stand": 1, "stretch": 1, "coffee": 0, "snack": 1})
        self.assertEqual(s["meds"], "21:05")

    def test_exercise_sessions(self):
        self.write("events.jsonl", [tap(T(18, 0), "exercise", phase="start"), tap(T(18, 30), "exercise", phase="end"),
                                    tap(T(20, 0), "exercise", phase="start")])
        s = self.stats()
        self.assertEqual(s["sessions"]["exercise"], [
            {"start": "18:00", "end": "18:30", "minutes": 30},
            {"start": "20:00", "end": None, "minutes": None}])
        self.assertEqual(s["session_minutes"]["exercise"], 30)
        self.assertEqual(s["sessions"]["meeting"], [])

    def test_undone_meeting_end_is_open(self):
        e = tap(T(15, 0), "meeting", phase="end")
        self.write("events.jsonl", [tap(T(14, 0), "meeting", phase="start"), e,
                                    rec(T(15, 1), type="undo", target_ts=e["ts"])])
        s = self.stats()
        self.assertEqual(s["sessions"]["meeting"], [{"start": "14:00", "end": None, "minutes": None}])
        self.assertEqual(s["session_minutes"]["meeting"], 0)

    def test_coffee_after_16(self):
        self.write("events.jsonl", [tap(T(15, 59), "coffee"), tap(T(16, 30), "coffee"),
                                    tap(T(2, 0, day="2026-12-10"), "coffee")])
        s = self.stats(until=T(3, 0, day="2026-12-10"))
        self.assertEqual(s["coffee_after_16"], ["16:30", "02:00"])
        self.assertEqual(s["extra_counts"]["coffee"], 3)

    def test_longest_sitting(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(11, 0), "lock"), act(T(11, 20), "unlock"),
                                      focus(T(12, 0), "A")])
        self.write("events.jsonl", [tap(T(10, 0), "toilet")])
        self.assertEqual(self.stats()["longest_sitting"], {"start": "09:00", "end": "10:00", "minutes": 60})

    def test_longest_sitting_short_away_does_not_split(self):
        # a 5 min lock is not getting up (same rule as the stand reminder)
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(9, 30), "lock"), act(T(9, 35), "unlock"),
                                      focus(T(10, 30), "A")])
        self.assertEqual(self.stats()["longest_sitting"], {"start": "09:00", "end": "10:30", "minutes": 90})

    def test_longest_sitting_long_away_splits(self):
        # idle 10:05 (dated back) to 10:25 is 20 min: a break
        self.write("activity.jsonl", [focus(T(9, 0), "A"), act(T(10, 10), "idle_start"), act(T(10, 25), "idle_end"),
                                      focus(T(10, 50), "A")])
        self.assertEqual(self.stats()["longest_sitting"], {"start": "09:00", "end": "10:05", "minutes": 65})

    def test_longest_sitting_no_reset(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A"), focus(T(10, 0), "B")])
        s = self.stats()["longest_sitting"]
        self.assertEqual(s["start"], "09:00")
        self.assertEqual(s["end"], "10:00")


class TestReading(Base):
    def test_idle_while_reading_is_not_away(self):
        self.write("events.jsonl", [tap(T(10, 0), "reading", phase="start"), tap(T(11, 0), "reading", phase="end")])
        self.write("activity.jsonl", [focus(T(9, 0), "Code"), act(T(10, 10), "idle_start"), act(T(10, 55), "idle_end"),
                                      focus(T(11, 0), "Code"), focus(T(11, 30), "Code")])
        s = self.stats()
        self.assertEqual(s["away_blocks"], [])
        self.assertEqual(s["sessions"]["reading"], [{"start": "10:00", "end": "11:00", "minutes": 60}])
        self.assertEqual(s["session_minutes"]["reading"], 60)
        self.assertIn({"start": "10:00", "end": "11:00", "minutes": 60, "app": "看书", "title": ""}, s["app_blocks"])
        self.assertEqual(s["longest_sitting"], {"start": "09:00", "end": "11:30", "minutes": 150})

    def test_away_outside_reading_still_counts(self):
        self.write("events.jsonl", [tap(T(10, 0), "reading", phase="start"), tap(T(10, 30), "reading", phase="end")])
        self.write("activity.jsonl", [focus(T(9, 0), "Code"), act(T(10, 10), "idle_start"), act(T(11, 30), "idle_end"),
                                      focus(T(11, 30), "Code"), focus(T(12, 0), "Code")])
        s = self.stats()
        self.assertEqual(s["away_blocks"], [{"start": "10:30", "end": "11:30", "minutes": 60}])

    def test_reading_extends_work_end_and_open_session_is_capped(self):
        self.write("events.jsonl", [tap(T(20, 0), "reading", phase="start")])
        self.write("activity.jsonl", [focus(T(19, 0), "Code"), act(T(20, 5), "idle_start")])
        s = self.stats(until=T(23, 59))
        self.assertEqual(s["work_end"], "23:00")  # open session counts for 3 h at most
        self.assertEqual(s["sessions"]["reading"], [{"start": "20:00", "end": None, "minutes": None}])


class TestCli(Base):
    def test_cli(self):
        self.write("activity.jsonl", [focus(T(9, 0), "A")])
        until = datetime.fromtimestamp(T(10, 0)).astimezone().isoformat()
        out = subprocess.run([sys.executable, "-I", SCRIPT, "--root", self.root, "--day", DAY,
                              "--until", until], capture_output=True, text=True, check=True).stdout
        j = json.loads(out)
        self.assertEqual(j["day"], DAY)
        self.assertEqual(j["work_start"], "09:00")


if __name__ == "__main__":
    unittest.main()
