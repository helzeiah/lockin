"""Tests for the helper script (coach.py) and the AI client's safety checks. Run with ./app/test.sh."""
import datetime as dt
import importlib
import json
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path

HELPER = Path(__file__).resolve().parents[1] / "Helper"
sys.path.insert(0, str(HELPER))


def load(data_dir, today="2026-11-23"):
    os.environ["FOCUS_DATA"] = str(data_dir)
    os.environ["FOCUS_TODAY"] = today
    os.environ["FOCUS_CALEVENTS"] = str(Path(data_dir) / "no-calendar")
    import coach
    return importlib.reload(coach)


class CleanItem(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.coach = load(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_keeps_a_good_item(self):
        it = self.coach.clean_item({"ref": "a1", "task": "Write intro", "minutes": 45, "start": "09:30", "done": False, "why": "due soon"})
        self.assertEqual(it, {"ref": "a1", "task": "Write intro", "minutes": 45, "start": "09:30", "done": False, "why": "due soon"})

    def test_clamps_and_cleans(self):
        it = self.coach.clean_item({"task": "  x " * 100, "minutes": 9999, "start": "25:99", "done": "yes"})
        self.assertLessEqual(len(it["task"]), 120)
        self.assertEqual(it["minutes"], 240)
        self.assertEqual(it["start"], "")
        self.assertFalse(it["done"])
        self.assertEqual(it["ref"], "new")

    def test_pads_single_digit_hours_and_rejects_junk(self):
        self.assertEqual(self.coach.clean_item({"task": "a", "minutes": "30", "start": "9:05"})["start"], "09:05")
        self.assertEqual(self.coach.clean_item({"task": "a", "minutes": None})["minutes"], 45)
        self.assertEqual(self.coach.clean_item({"task": "a", "minutes": "abc"})["minutes"], 45)
        self.assertIsNone(self.coach.clean_item({"task": "   "}))


class Windows(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.coach = load(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_gaps_between_busy_times(self):
        d = dt.datetime(2026, 11, 23)
        busy = [(d.replace(hour=10), d.replace(hour=11)), (d.replace(hour=13), d.replace(hour=14))]
        got = self.coach.free_windows(busy, d.replace(hour=9, minute=2), d.replace(hour=17))
        self.assertEqual([(a.strftime("%H:%M"), b.strftime("%H:%M")) for a, b in got],
                         [("09:05", "10:00"), ("11:00", "13:00"), ("14:00", "17:00")])

    def test_break_times_skip_junk(self):
        d = dt.date(2026, 11, 23)
        got = self.coach.break_times({"breaks": [{"start": "12:30", "minutes": 45}, {"start": "noon"}, "x"]}, d)
        self.assertEqual(got, [(dt.datetime(2026, 11, 23, 12, 30), dt.datetime(2026, 11, 23, 13, 15))])
        self.assertEqual(self.coach.day_end_time({}, d, {"finish": "17:00"}), dt.datetime(2026, 11, 23, 17, 0))
        self.assertEqual(self.coach.day_end_time({"day_end": "22:00"}, d, {}), dt.datetime(2026, 11, 23, 22, 0))

    def test_breaks_scale_with_the_session(self):
        self.assertEqual(self.coach.break_after({}, 25), 5)
        self.assertEqual(self.coach.break_after({}, 90), 18)
        self.assertEqual(self.coach.break_after({"break_ratio": 3}, 90), 30)
        self.assertEqual(self.coach.break_after({"break_ratio": 0, "break_minutes": 7}, 90), 7)
        self.assertEqual(self.coach.break_after({"break_minutes": 10}, 90), 10)   # an old config keeps its hand-set break
        d = dt.date(2026, 11, 23)
        busy = self.coach.busy_from([{"start": "09:00", "minutes": 90}], d, {"break_ratio": 3})
        self.assertEqual(busy, [(dt.datetime(2026, 11, 23, 9, 0), dt.datetime(2026, 11, 23, 11, 0))])

    def test_short_gaps_are_dropped(self):
        d = dt.datetime(2026, 11, 23)
        busy = [(d.replace(hour=10, minute=10), d.replace(hour=12))]
        got = self.coach.free_windows(busy, d.replace(hour=10), d.replace(hour=12, minute=30), min_minutes=20)
        self.assertEqual([(a.strftime("%H:%M"), b.strftime("%H:%M")) for a, b in got], [("12:00", "12:30")])


class Doc(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.coach = load(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_stale_file_means_nothing_planned_and_is_not_rewritten(self):
        p = Path(self.tmp.name) / "todos.json"
        p.write_text(json.dumps({"date": "2026-11-20", "items": [{"id": "x", "task": "old", "minutes": 30}], "backlog": [{"id": "b"}]}))
        doc = self.coach.load_doc()
        self.assertEqual(doc["items"], [])
        self.assertEqual(doc["backlog"], [{"id": "b"}])
        self.assertIn("2026-11-20", p.read_text())     # the app does the rollover, not the helper

    def test_recap_counts_kept_early_and_skips(self):
        log = Path(self.tmp.name) / "log.jsonl"
        rows = [
            {"type": "gate_skipped", "reason": "sick", "ts": "2026-11-23T08:00:00"},
            {"type": "block_end", "name": "Focus", "task": "Essay", "completed": True, "focused_min": 45, "ts": "2026-11-23T10:00:00"},
            {"type": "block_end", "name": "Focus", "task": "Pset", "completed": False, "how": "stopped", "focused_min": 10, "ts": "2026-11-23T11:00:00"},
            {"type": "block_end", "name": "Focus", "task": "Old", "completed": True, "focused_min": 99, "ts": "2026-11-22T10:00:00"},
            {"type": "pass", "what": "youtube.com", "ts": "2026-11-23T12:00:00"},
        ]
        log.write_text("\n".join(json.dumps(r) for r in rows) + "\n")
        text = self.coach.recap()
        self.assertIn("0h 55m focused", text)
        self.assertIn("1 kept, 1 ended early", text)
        self.assertIn("sick", text)
        self.assertIn("1 pass", text)

    def test_recap_counts_parked_ideas_and_phone_pulls(self):
        log = Path(self.tmp.name) / "log.jsonl"
        rows = [
            {"type": "block_end", "name": "Focus", "task": "Essay", "completed": True, "focused_min": 45, "ts": "2026-11-23T10:00:00"},
            {"type": "parked", "id": "a", "ts": "2026-11-23T10:10:00"},
            {"type": "parked", "id": "b", "ts": "2026-11-23T10:20:00"},
            {"type": "parked", "id": "c", "ts": "2026-11-23T10:30:00"},
            {"type": "phone", "ts": "2026-11-23T10:40:00"},
            {"type": "parked", "id": "old", "ts": "2026-11-22T10:30:00"},
        ]
        log.write_text("\n".join(json.dumps(r) for r in rows) + "\n")
        self.assertIn("Parked 3 ideas for later · 1 phone pull", self.coach.recap())
        log.write_text(json.dumps({"type": "parked", "id": "a", "ts": "2026-11-23T10:10:00"}) + "\n")
        text = self.coach.recap()
        self.assertIn("no sessions today", text)
        self.assertIn("Parked 1 idea for later", text)


class AIClient(unittest.TestCase):
    def setUp(self):
        import ai
        self.ai = importlib.reload(ai)

    def test_refuses_keys_over_plain_http(self):
        with self.assertRaises(self.ai.AIError) as e:
            self.ai._post("http://example.com/v1/chat/completions", {"Authorization": "Bearer k"}, {})
        self.assertIn("https", str(e.exception))

    def test_refuses_odd_schemes(self):
        with self.assertRaises(self.ai.AIError):
            self.ai._post("file:///etc/passwd", {}, {})

    def test_never_follows_redirects(self):
        handler = self.ai._NoRedirect()
        self.assertIsNone(handler.redirect_request(None, None, 302, "Found", {}, "https://evil.example/"))

    def test_parses_fenced_json(self):
        self.assertEqual(self.ai._parse('```json\n{"ok": true}\n```'), {"ok": True})


if __name__ == "__main__":
    unittest.main()


class PromptAndApply(unittest.TestCase):
    """Apple Intelligence runs in the app: the helper builds the prompt, then applies the model's answer."""
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.coach = load(self.tmp.name)
        (Path(self.tmp.name) / "config.json").write_text(json.dumps({"ai": {"provider": "apple"}}))
        (Path(self.tmp.name) / "todos.json").write_text(json.dumps({"date": "2026-11-23", "items": [
            {"id": "a1", "task": "Essay", "minutes": 45, "start": "10:00", "apps": ["Pages"], "block": "Writing"}]}))

    def tearDown(self):
        self.tmp.cleanup()

    def test_prompt_mentions_the_plan(self):
        p = self.coach.plan_context("finished the essay", "today")["prompt"]
        self.assertIn("Essay", p)
        self.assertIn("finished the essay", p)

    def test_apply_keeps_apps_and_checks_the_answer(self):
        ctx = self.coach.plan_context("add gym", "today")
        out = self.coach.apply_plan(ctx, "add gym", {"items": [
            {"ref": "a1", "task": "Essay", "minutes": 45, "start": "10:00", "done": False, "why": ""},
            {"ref": "new", "task": "Gym", "minutes": 999, "start": "7pm", "done": False, "why": ""}], "reply": "Added gym."})
        essay, gym = out["items"]
        self.assertEqual(essay["apps"], ["Pages"])
        self.assertEqual(essay["block"], "Writing")
        self.assertEqual(gym["minutes"], 240)
        self.assertEqual(gym["start"], "")
        self.assertEqual(gym["block"], "")
        saved = json.loads((Path(self.tmp.name) / "todos.json").read_text())
        self.assertEqual([t["task"] for t in saved["items"]], ["Essay", "Gym"])

    def test_prompt_keeps_breaks_free_and_ends_at_the_finish(self):
        doc = json.loads((Path(self.tmp.name) / "todos.json").read_text())
        doc["shape"] = {"breaks": [{"start": "12:30", "minutes": 60}], "finish": "17:00"}
        (Path(self.tmp.name) / "todos.json").write_text(json.dumps(doc))
        p = self.coach.plan_context("plan my day", "today")["prompt"]
        self.assertIn("Their longer breaks (keep free): 12:30-13:30", p)
        self.assertIn("They finish work at 17:00", p)

    def test_the_planner_sees_the_list_and_can_pull_from_it(self):
        (Path(self.tmp.name) / "tasks.json").write_text(json.dumps({"tasks": [
            {"id": "t1", "title": "Sell fridge", "due": "2026-11-22", "minutes": 30, "first_step": "take photos"},
            {"id": "t2", "title": "Done thing", "done": "2026-11-20"}]}))
        ctx = self.coach.plan_context("plan my day", "today")
        self.assertIn('"ref": "L:t1"', ctx["prompt"])
        self.assertIn("First step: take photos", ctx["prompt"])
        self.assertNotIn("Done thing", ctx["prompt"])
        out = self.coach.apply_plan(ctx, "plan my day", {"items": [
            {"ref": "a1", "task": "Essay", "minutes": 45, "start": "10:00", "done": False, "why": ""},
            {"ref": "L:t1", "task": "Sell fridge", "minutes": 30, "start": "11:00", "done": False, "why": "overdue"}], "reply": "ok"})
        fridge = out["items"][1]
        self.assertEqual(fridge["task_id"], "t1")
        self.assertNotEqual(fridge["id"], "L:t1")

    def test_the_day_level_and_hardest_first_reach_the_planner(self):
        doc = json.loads((Path(self.tmp.name) / "todos.json").read_text())
        doc["level"] = "small"
        (Path(self.tmp.name) / "todos.json").write_text(json.dumps(doc))
        (Path(self.tmp.name) / "tasks.json").write_text(json.dumps({"tasks": [{"id": "t1", "title": "Pset", "effort": 3}]}))
        p = self.coach.plan_context("plan my day", "today")["prompt"]
        self.assertNotIn("ENERGY TODAY", p)   # 3.1: an old saved level is ignored
        self.assertIn("Chunks of 30-45 minutes", p)
        self.assertIn("hardest first", p)
        self.assertIn('"difficulty": "hard"', p)

    def test_breakdown_prompt_is_about_the_task(self):
        (Path(self.tmp.name) / "tasks.json").write_text(json.dumps({"tasks": [{"id": "t1", "title": "Econ final study", "minutes": 60}]}))
        p = self.coach.breakdown_context("t1")["prompt"]
        self.assertIn("Econ final study", p)
        self.assertIn("covering ALL of it", p)
        with self.assertRaises(Exception):
            self.coach.breakdown_context("nope")

    def test_tiny_prompt_is_about_the_task(self):
        p = self.coach.tiny_context({"task": "Econ final study", "spent": 20, "steps": ["Open the slides"]})["prompt"]
        self.assertIn("Econ final study", p)
        self.assertIn("Open the slides", p)
        self.assertIn("under 5 minutes", p)
        with self.assertRaises(Exception):
            self.coach.tiny_context({"task": "  "})

    def test_rejects_a_non_plan(self):
        ctx = self.coach.plan_context("x", "today")
        with self.assertRaises(Exception):
            self.coach.apply_plan(ctx, "x", {"nope": 1})


class Timing(unittest.TestCase):
    """The helper times the day the way the app does: the plan day after midnight, 5-minute marks, the same breaks,
    and the same "Ignore today" keys. Its clock is frozen and its calendar is a file."""
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.coach = load(self.tmp.name, today="2026-12-09")
        cal = self.dir / "calevents"
        cal.write_text('#!/bin/sh\ncat "$(dirname "$0")/events$2.json" 2>/dev/null || echo "[]"\n')
        cal.chmod(0o755)
        self.coach.CALEVENTS = cal

    def tearDown(self):
        self.tmp.cleanup()

    def at(self, now):
        class Clock(dt.datetime):
            @classmethod
            def now(cls, tz=None):
                return cls(now.year, now.month, now.day, now.hour, now.minute)

        class Day(dt.date):
            @classmethod
            def today(cls):
                return cls(now.year, now.month, now.day)
        self.coach.dt = types.SimpleNamespace(datetime=Clock, date=Day, timedelta=dt.timedelta, time=dt.time)

    def plan(self, items=(), cfg=None, events=(), **doc):
        (self.dir / "config.json").write_text(json.dumps(cfg or {"day_end": "23:30"}))
        (self.dir / "todos.json").write_text(json.dumps({"date": "2026-12-09", "items": list(items), **doc}))
        (self.dir / "events0.json").write_text(json.dumps([{"title": t, "start": a, "end": b, "allDay": False} for t, a, b in events]))

    def test_ignore_today_matches_the_apps_titles(self):
        # The app trims titles and calls an untitled event "Event": its keys are "Gym|15:45" and "Event|17:00".
        self.plan(events=[("Gym ", "2026-12-09T15:45:00", "2026-12-09T16:45:00"), (None, "2026-12-09T17:00:00", "2026-12-09T18:00:00")],
                  skip_events=["Gym|15:45", "Event|17:00"])
        self.at(dt.datetime(2026, 12, 9, 15, 30))
        self.assertEqual(self.coach.calendar_events(), [])
        self.assertEqual(self.coach.soonest_slot(60), "15:30")
        self.assertEqual(self.coach.event_title({"title": "\tLab \n"}), "Lab \n")   # line breaks stay, as in Swift

    def test_after_midnight_today_is_still_the_plan_day(self):
        # The plan day 12-09 ended at 23:30: nothing fits at 00:30 or 03:59 (it used to say "04:00", on the old day).
        self.plan()
        for h, m in ((0, 30), (3, 59)):
            self.at(dt.datetime(2026, 12, 10, h, m))
            self.assertEqual(self.coach.soonest_slot(45), "")
        self.assertEqual(self.coach.day_end_time({"day_end": "00:30"}), dt.datetime(2026, 12, 10, 0, 30))
        self.plan(cfg={"day_end": "01:00"})
        self.at(dt.datetime(2026, 12, 10, 0, 30))
        self.assertEqual(self.coach.soonest_slot(20), "00:30")

    def test_sessions_after_midnight_are_tonight(self):
        d = dt.date(2026, 12, 9)
        self.assertEqual(self.coach.busy_from([{"start": "00:10", "minutes": 45}], d, {})[0][0], dt.datetime(2026, 12, 10, 0, 10))
        # 23:55 would run into tonight's 00:10-00:55 session, and after it there are only 25 minutes left.
        self.plan([{"id": "x", "task": "late", "minutes": 45, "start": "00:10"}], cfg={"day_end": "01:30"})
        self.at(dt.datetime(2026, 12, 9, 23, 55))
        self.assertEqual(self.coach.soonest_slot(30), "")
        # The plan card lists tonight's session after this afternoon's.
        self.plan([{"id": "l", "task": "Late call", "minutes": 30, "start": "00:15"}, {"id": "a", "task": "Essay", "minutes": 30, "start": "15:00"}])
        self.at(dt.datetime(2026, 12, 9, 14, 0))
        text = self.coach.plan()
        self.assertLess(text.index("Essay"), text.index("Late call"))

    def test_soonest_starts_on_five_minute_marks(self):
        self.plan([{"id": "a", "task": "a", "minutes": 45, "start": "09:00"}])   # 45 minutes and a 9-minute break: free at 09:54
        self.at(dt.datetime(2026, 12, 9, 9, 0))
        self.assertEqual(self.coach.soonest_slot(5), "09:55")

    def test_prime_time_for_hard_or_missed_sessions(self):
        # The app wrote today's best hours (5-9pm): a hard session's Soonest is there; an easy one's is now.
        self.plan([{"id": "h", "task": "proof set", "minutes": 60, "effort": 3}, {"id": "m", "task": "reading", "minutes": 20, "missed": 1},
                   {"id": "e", "task": "email", "minutes": 20, "effort": 1}])
        (self.dir / "prime.json").write_text(json.dumps({"date": "2026-12-09", "from": 17, "to": 21}))
        self.at(dt.datetime(2026, 12, 9, 12, 0))
        self.assertEqual(self.coach.soonest_slot(60, "h"), "17:00")
        self.assertEqual(self.coach.soonest_slot(20, "m"), "17:00")
        self.assertEqual(self.coach.soonest_slot(20, "e"), "12:00")
        self.at(dt.datetime(2026, 12, 9, 18, 0))   # inside the window already: just the soonest
        self.assertEqual(self.coach.soonest_slot(60, "h"), "18:00")
        (self.dir / "prime.json").write_text(json.dumps({"date": "2026-12-08", "from": 17, "to": 21}))   # yesterday's: ignored
        self.at(dt.datetime(2026, 12, 9, 12, 0))
        self.assertEqual(self.coach.soonest_slot(60, "h"), "12:00")
        self.plan([{"id": "h", "task": "proof set", "minutes": 60, "effort": 3}], cfg={"day_end": "23:30", "prime_time": False})
        (self.dir / "prime.json").write_text(json.dumps({"date": "2026-12-09", "from": 17, "to": 21}))
        self.assertEqual(self.coach.soonest_slot(60, "h"), "12:00")

    def test_breaks_round_halves_up_like_the_app(self):
        self.assertEqual(self.coach.break_after({"break_ratio": 4}, 10), 3)   # 2.5: Swift rounds it up, round() made it 2
        self.assertEqual(self.coach.break_after({"break_ratio": 6}, 45), 8)   # 7.5
