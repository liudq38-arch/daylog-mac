#!/usr/bin/env python3
"""Daily statistics for daylog: reads ~/.daylog/<day>/ and prints JSON."""
import argparse
import glob
import json
import os
import re
import sys
from datetime import date, datetime, timedelta

IDLE_SECONDS = 300
AWAY_MIN_SECONDS = 30 * 60
WATER_GAP_MIN_SECONDS = 120 * 60
BLOCK_MIN_SECONDS = 60
MEALS = ("breakfast", "lunch", "dinner", "tea")
COUNTED = ("water", "refill", "toilet")
# tap kinds that each count as one drink of water; keep in sync with countsAsWater in config.lua
WATER_KINDS = ("water", "refill")
# tap kinds that reset the sitting timer; keep in sync with config.stand.resetKinds in config.lua
STAND_RESET_KINDS = ("stand", "toilet", "refill", "stretch", "exercise")
# being away at least this long also ends a sitting stretch; keep in sync with stand.awayBreakMin in config.lua
STAND_AWAY_BREAK_MIN = 15
EXTRA_COUNTED = ("stand", "stretch", "coffee", "snack")
SESSION_KINDS = ("exercise", "meeting", "reading")
# reading: at the computer without touching it, so idle inside it is not away.
# An unfinished session counts this long at most; keep in sync with readingMaxSeconds in config.lua
READING_MAX_SECONDS = 3 * 3600
READING_APP = "看书"
LATE_COFFEE_HOUR = 16
DAY_START_HOUR = 4
ACTIVITY_RESUME = ("focus", "idle_end", "unlock", "wake")
# Transient UI surfaces (banners, Spotlight...) are not app switches.
# Keep in sync with ignoredFocusBundles in ~/.hammerspoon/daylog/config.lua.
IGNORED_BUNDLES = (
    "com.apple.notificationcenterui", "com.apple.UserNotificationCenter",
    "com.apple.controlcenter", "com.apple.Spotlight", "com.better365.menubar",
)
AWAY_PAIRS = (("idle_start", "idle_end"), ("lock", "unlock"), ("sleep", "wake"))


def read_jsonl(path):
    """Records (dicts with an integer 't'), sorted by t; bad lines skipped."""
    out = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if isinstance(r, dict) and isinstance(r.get("t"), (int, float)):
                    out.append(r)
    except OSError:
        pass
    out.sort(key=lambda r: r["t"])
    return out


def hhmm(t):
    return datetime.fromtimestamp(t).strftime("%H:%M")


def minutes(seconds):
    return int(seconds / 60 + 0.5)


def local_epoch(day, hour, minute=0):
    y, m, d = map(int, day.split("-"))
    return int(datetime(y, m, d, hour, minute).timestamp())


def effective_taps(events):
    undone = {r.get("target_ts") for r in events if r.get("type") == "undo"}
    return [r for r in events if r.get("type") == "tap" and r.get("ts") not in undone]


def compute_counts(taps):
    counts = {k: sum(1 for r in taps if r.get("kind") == k) for k in COUNTED}
    counts["water"] = sum(1 for r in taps if r.get("kind") in WATER_KINDS)
    return counts


def compute_meals(taps):
    meals = {}
    for k in MEALS:
        first = next((r for r in taps if r.get("kind") == k), None)
        meals[k] = hhmm(first["t"]) if first else None
    return meals


def compute_nap(taps, acts):
    naps = [r for r in taps if r.get("kind") == "nap"]
    start = next((r for r in naps if r.get("phase") == "start"), None)
    if not start:
        return None
    end = next((r for r in naps if r.get("phase") == "end" and r["t"] > start["t"]), None)
    inferred = end is None
    if inferred:
        end = next((r for r in acts if r["t"] > start["t"] and r.get("type") in ACTIVITY_RESUME), None)
    return {
        "start": hhmm(start["t"]),
        "end": hhmm(end["t"]) if end else None,
        "minutes": minutes(end["t"] - start["t"]) if end else None,
        "inferred": inferred,
    }


def compute_extra_counts(taps):
    return {k: sum(1 for r in taps if r.get("kind") == k) for k in EXTRA_COUNTED}


def compute_meds(taps):
    first = next((r for r in taps if r.get("kind") == "meds"), None)
    return hhmm(first["t"]) if first else None


def compute_coffee_after_16(taps):
    out = []
    for r in taps:
        if r.get("kind") != "coffee":
            continue
        h = datetime.fromtimestamp(r["t"]).hour
        if h >= LATE_COFFEE_HOUR or h < DAY_START_HOUR:
            out.append(hhmm(r["t"]))
    return out


def compute_sessions(taps, kind):
    """Pair each phase=start with the next phase=end of the same kind."""
    out = []
    open_start = None

    def close(end):
        out.append({"start": hhmm(open_start["t"]),
                    "end": hhmm(end["t"]) if end else None,
                    "minutes": minutes(end["t"] - open_start["t"]) if end else None})

    for r in taps:
        if r.get("kind") != kind:
            continue
        if r.get("phase") == "start":
            if open_start is not None:
                close(None)
            open_start = r
        elif r.get("phase") == "end" and open_start is not None:
            close(r)
            open_start = None
    if open_start is not None:
        close(None)
    return out


def compute_longest_sitting(taps, periods, work_start, work_end):
    """Longest stretch of [work_start, work_end] with away periods of at least
    STAND_AWAY_BREAK_MIN cut out and split at every stand-reset tap; shorter
    away periods count as sitting. Earliest wins ties."""
    if work_start is None or work_end is None or work_end <= work_start:
        return None
    cuts = [(s, e) for s, e in periods if e - s >= STAND_AWAY_BREAK_MIN * 60]
    cuts += [(r["t"], r["t"]) for r in taps if r.get("kind") in STAND_RESET_KINDS]
    cuts.sort()
    best = None
    pos = work_start
    for s, e in cuts + [(work_end, work_end)]:
        s = min(s, work_end)
        if s > pos and (best is None or s - pos > best[1] - best[0]):
            best = (pos, s)
        pos = max(pos, e)
        if pos >= work_end:
            break
    if best is None:
        return None
    return {"start": hhmm(best[0]), "end": hhmm(best[1]), "minutes": minutes(best[1] - best[0])}


def is_activity(r):
    return r.get("type") in ACTIVITY_RESUME


def is_ignored_focus(r):
    return r.get("type") == "focus" and r.get("bundle") in IGNORED_BUNDLES


def compute_work_start(acts):
    """First activity-type record (focus, idle_end, unlock, wake), or None."""
    return next((r["t"] for r in acts if is_activity(r)), None)


def compute_work_end(acts):
    """Epoch of the last activity-type record, or None. If the day ends inside
    an away period still open (idle_start/lock/sleep with no closing record and
    no activity after it), the end is that period's start (see away_start)."""
    activity = [r for r in acts if is_activity(r)]
    if not activity:
        return None
    last = activity[-1]["t"]
    opens = []
    for begin, finish in AWAY_PAIRS:
        start = None
        for r in acts:
            if r.get("type") == begin and start is None:
                start = r
            elif r.get("type") == finish and start is not None:
                start = None
        if start is not None and start["t"] > last:
            opens.append(start)
    if not opens:
        return last
    first = min(opens, key=lambda r: r["t"])
    return away_start(first, activity[0]["t"])


def away_start(r, floor=None):
    """When the user really left. idle_start is only written once input has
    been idle for a while, so it is moved back by the idle seconds it recorded
    (IDLE_SECONDS for older records), but not before floor."""
    t = r["t"]
    if r.get("type") != "idle_start":
        return t
    idle = r.get("idle")
    if isinstance(idle, bool) or not isinstance(idle, (int, float)) or idle < 0:
        idle = IDLE_SECONDS
    start = t - int(idle)
    return max(start, floor) if floor is not None else start


def away_periods(acts, until):
    """Merged (start, end) away periods of any length; open ones end at until.
    idle_start periods begin when input stopped, not before the day's first record."""
    periods = []
    floor = acts[0]["t"] if acts else None
    for begin, finish in AWAY_PAIRS:
        start = None
        for r in acts:
            if r.get("type") == begin and start is None:
                start = away_start(r, floor)
            elif r.get("type") == finish and start is not None:
                periods.append((start, r["t"]))
                start = None
        if start is not None and until > start:
            periods.append((start, until))
    periods.sort()
    merged = []
    for s, e in periods:
        if merged and s <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], e))
        else:
            merged.append((s, e))
    return merged


def compute_away_blocks(periods):
    return [{"start": hhmm(s), "end": hhmm(e), "minutes": minutes(e - s)}
            for s, e in periods if e - s >= AWAY_MIN_SECONDS]


def active_seconds(start, end, periods):
    total = end - start
    for s, e in periods:
        total -= max(0, min(e, end) - max(s, start))
    return total


def compute_water_gaps(taps, work_start, work_end, periods):
    waters = [r["t"] for r in taps if r.get("kind") in WATER_KINDS]
    points = []
    if work_start is not None:
        points.append(work_start)
    points += waters
    if work_end is not None:
        points.append(work_end)
    gaps = []
    for a, b in zip(points, points[1:]):
        if b <= a:
            continue
        act_s = active_seconds(a, b, periods)
        if act_s >= WATER_GAP_MIN_SECONDS:
            gaps.append({"start": hhmm(a), "end": hhmm(b), "minutes": minutes(act_s)})
    return gaps


def reading_intervals(taps, until):
    """(start, end) epochs of reading sessions; an unfinished one ends at the
    next start, until, or start + READING_MAX_SECONDS."""
    out, open_t = [], None
    for r in taps:
        if r.get("kind") != "reading":
            continue
        if r.get("phase") == "start":
            if open_t is not None:
                out.append((open_t, min(r["t"], open_t + READING_MAX_SECONDS)))
            open_t = r["t"]
        elif r.get("phase") == "end" and open_t is not None:
            out.append((open_t, r["t"]))
            open_t = None
    if open_t is not None:
        out.append((open_t, min(until, open_t + READING_MAX_SECONDS)))
    return [(s, e) for s, e in out if e > s]


def subtract_intervals(periods, cover):
    """Pieces of each (s, e) in periods not covered by any interval in cover."""
    out = []
    for s, e in periods:
        pieces = [(s, e)]
        for cs, ce in cover:
            nxt = []
            for ps, pe in pieces:
                if ce <= ps or cs >= pe:
                    nxt.append((ps, pe))
                    continue
                if cs > ps:
                    nxt.append((ps, cs))
                if ce < pe:
                    nxt.append((ce, pe))
            pieces = nxt
        out += pieces
    return sorted(out)


def compute_app_blocks(acts, periods, work_end, reading=()):
    """The current (app, title) is set by each focus, even one inside an away
    period; its time is split around away periods, so work resumes after them.
    Reading sessions replace whatever app was in front with READING_APP."""
    segments = []
    focuses = [r for r in acts if r.get("type") == "focus"]
    for i, r in enumerate(focuses):
        end = work_end if work_end is not None else r["t"]
        if i + 1 < len(focuses):
            end = min(end, focuses[i + 1]["t"])
        pos = r["t"]
        for ps, pe in periods:
            if pe <= pos:
                continue
            if ps >= end:
                break
            if ps > pos:
                segments.append([pos, ps, r.get("app", ""), r.get("title", "")])
            pos = max(pos, pe)
        if end > pos:
            segments.append([pos, end, r.get("app", ""), r.get("title", "")])
    if reading:
        cut = []
        for s, e, app, title in segments:
            cut += [[ps, pe, app, title] for ps, pe in subtract_intervals([(s, e)], reading)]
        segments = sorted(cut + [[s, e, READING_APP, ""] for s, e in reading])
    merged = []
    for seg in segments:
        if merged and merged[-1][1] == seg[0] and merged[-1][2:] == seg[2:]:
            merged[-1][1] = seg[1]
        else:
            merged.append(seg)
    return [{"start": hhmm(s), "end": hhmm(e), "minutes": minutes(e - s), "app": app, "title": title}
            for s, e, app, title in merged if e - s >= BLOCK_MIN_SECONDS]


def compute_late_night(root, day):
    prev = (date.fromisoformat(day) - timedelta(days=1)).isoformat()
    folder = os.path.join(root, prev)
    empty = {"last_activity": None, "counts_after_23": {k: None for k in COUNTED}}
    if not os.path.isdir(folder):
        return empty
    cutoff = local_epoch(prev, 23)
    acts = [r for r in read_jsonl(os.path.join(folder, "activity.jsonl")) if r["t"] >= cutoff and not is_ignored_focus(r)]
    taps = [r for r in effective_taps(read_jsonl(os.path.join(folder, "events.jsonl"))) if r["t"] >= cutoff]
    last = compute_work_end(acts)
    return {"last_activity": hhmm(last) if last is not None else None,
            "counts_after_23": compute_counts(taps)}


def compute_screenshots(folder):
    shots = []
    for path in glob.glob(os.path.join(folder, "shots", "*.jpg")):
        m = re.fullmatch(r"(\d\d)(\d\d)\.jpg", os.path.basename(path))
        if m:
            shots.append({"time": m.group(1) + ":" + m.group(2), "path": os.path.abspath(path)})
    return sorted(shots, key=lambda s: s["time"])


def build_stats(root, day, until):
    """until: epoch seconds."""
    folder = os.path.join(os.path.expanduser(root), day)
    events = [r for r in read_jsonl(os.path.join(folder, "events.jsonl")) if r["t"] <= until]
    acts = [r for r in read_jsonl(os.path.join(folder, "activity.jsonl"))
            if r["t"] <= until and not is_ignored_focus(r)]
    taps = effective_taps(events)
    work_start = compute_work_start(acts)
    work_end = compute_work_end(acts)
    reading = reading_intervals(taps, until)
    if reading:
        first, last = reading[0][0], max(e for _, e in reading)
        work_start = first if work_start is None else min(work_start, first)
        work_end = last if work_end is None else max(work_end, last)
    periods = subtract_intervals(away_periods(acts, until), reading)
    sessions = {k: compute_sessions(taps, k) for k in SESSION_KINDS}
    return {
        "day": day,
        "work_start": hhmm(work_start) if work_start is not None else None,
        "work_end": hhmm(work_end) if work_end is not None else None,
        "counts": compute_counts(taps),
        "meals": compute_meals(taps),
        "nap": compute_nap(taps, acts),
        "away_blocks": compute_away_blocks(periods),
        "water_gaps": compute_water_gaps(taps, work_start, work_end, periods),
        "app_blocks": compute_app_blocks(acts, periods, work_end, reading),
        "late_night": compute_late_night(os.path.expanduser(root), day),
        "screenshots": compute_screenshots(folder),
        "extra_counts": compute_extra_counts(taps),
        "meds": compute_meds(taps),
        "coffee_after_16": compute_coffee_after_16(taps),
        "sessions": sessions,
        "session_minutes": {k: sum(x["minutes"] for x in v if x["minutes"] is not None)
                            for k, v in sessions.items()},
        "longest_sitting": compute_longest_sitting(taps, periods, work_start, work_end),
    }


def main(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument("--root", default="~/.daylog")
    p.add_argument("--day", required=True)
    p.add_argument("--until", help="ISO 8601 with offset; default now")
    a = p.parse_args(argv)
    try:
        date.fromisoformat(a.day)
        until = datetime.fromisoformat(a.until).timestamp() if a.until else datetime.now().timestamp()
    except ValueError as e:
        p.error("invalid --day/--until: %s" % e)
    json.dump(build_stats(a.root, a.day, until), sys.stdout, ensure_ascii=False, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
