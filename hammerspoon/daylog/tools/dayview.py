#!/usr/bin/env python3
"""Render one log day as a self-contained HTML page (the "144-cell" day view).

Inputs: the raw log (via daystats), the nightly summary <day>.md (for the diary
and review sections), and an optional sidecar .view/<day>.json written by the
nightly task: {"headline": str, "items": [{"name","minutes","note"}],
"timeline": [{"start","end","text","item"}]} where item is 1-based or null.
Without the sidecar the cells are coloured by app instead.

Stdlib only; must run on /usr/bin/python3 (3.9).
"""
import argparse
import html
import json
import os
import re
import sys
import tempfile
from datetime import date, datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import daystats  # noqa: E402

DAY_START_HOUR = 4
SLOT = 10                    # minutes per cell
SLOTS = 24 * 60 // SLOT      # 144
WEEKDAYS = "一二三四五六日"

# keep in sync with kinds in config.lua (emoji, label)
KINDS = {
    "water": ("💧", "喝水"), "refill": ("🚰", "接水"), "toilet": ("🚻", "上厕所"),
    "breakfast": ("🥐", "早饭"), "lunch": ("🍱", "午饭"), "dinner": ("🍽", "晚饭"),
    "tea": ("🧋", "下午茶"), "nap": ("😴", "午睡"), "stand": ("🧍", "站立"),
    "stretch": ("🤸", "拉伸"), "exercise": ("🚶", "运动"), "coffee": ("☕", "咖啡"),
    "snack": ("🍪", "零食"), "meds": ("💊", "吃药"), "meeting": ("📞", "开会"),
    "reading": ("📖", "看书"),
}
# ink colours for categories, in order; "other" is always the grey one
INKS = ["#33558f", "#d4931c", "#2a877c", "#b13b5c", "#6b4d94", "#7b8a36"]
GREY = "#a3aca6"
QUIET_APPS = ("微信", "WeChat", "QQ")


# ---------- time helpers ----------

def day_min(hhmm):
    """'HH:MM' -> minutes since the log day started (04:00 -> 0, 03:59 -> 1439)."""
    h, m = hhmm.split(":")
    return ((int(h) - DAY_START_HOUR) % 24) * 60 + int(m)


def span(start, end):
    """[s, e) in day minutes; a zero-length block still covers its minute."""
    s = day_min(start)
    e = day_min(end) if end else s + 1
    if e < s:          # ends at/after the 04:00 day boundary
        e += 24 * 60
    return s, max(e, s + 1)


def overlap(a0, a1, b0, b1):
    return max(0, min(a1, b1) - max(a0, b0))


def fmt_minutes(n):
    if n < 60:
        return "%d 分钟" % n
    h, m = divmod(n, 60)
    return "%d 小时" % h if m == 0 else "%d 小时 %d 分" % (h, m)


def title_date(day):
    d = date.fromisoformat(day)
    return "%d月%d日" % (d.month, d.day), "周" + WEEKDAYS[d.weekday()]


# ---------- inputs ----------

def load_view(path):
    """The nightly sidecar, or None if missing/unusable."""
    try:
        with open(path, encoding="utf-8") as f:
            v = json.load(f)
    except (OSError, ValueError):
        return None
    return load_view_dict(v)


def load_view_dict(v):
    """Normalise a parsed sidecar; None if its shape is unusable."""
    if not isinstance(v, dict) or not isinstance(v.get("items"), list) \
            or not isinstance(v.get("timeline"), list):
        return None
    items, renum = [], {}
    for n, it in enumerate(v["items"], 1):
        if isinstance(it, dict) and isinstance(it.get("name"), str):
            renum[n] = len(items) + 1
            mins = it.get("minutes")
            items.append({"name": it["name"],
                          "minutes": mins if isinstance(mins, int) and mins >= 0 else None,
                          "note": it.get("note") if isinstance(it.get("note"), str) else ""})
    timeline = []
    for t in v["timeline"]:
        if not isinstance(t, dict):
            continue
        s, e = t.get("start"), t.get("end")
        if not (isinstance(s, str) and re.fullmatch(r"\d\d:\d\d", s)):
            continue
        if not (isinstance(e, str) and re.fullmatch(r"\d\d:\d\d", e)):
            e = None
        item = t.get("item")
        item = renum.get(item) if isinstance(item, int) and not isinstance(item, bool) else None
        timeline.append({"start": s, "end": e, "item": item,
                         "text": t.get("text") if isinstance(t.get("text"), str) else ""})
    headline = v.get("headline")
    return {"headline": headline if isinstance(headline, str) else "",
            "items": items, "timeline": timeline}


def md_section(md, name):
    """Body text under '## name' up to the next '## ' heading or the auto-block marker."""
    m = re.search(r"^##[ \t]+" + re.escape(name) + r"[ \t]*$", md, re.M)
    if not m:
        return ""
    rest = md[m.end():]
    stop = re.search(r"^##[ \t]|^<!-- 自动小结", rest, re.M)
    return (rest[:stop.start()] if stop else rest).strip()


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError:
        return ""


def read_taps(root, day, until):
    folder = os.path.join(os.path.expanduser(root), day)
    events = [r for r in daystats.read_jsonl(os.path.join(folder, "events.jsonl"))
              if r.get("t", 0) <= until]
    return daystats.effective_taps(events)


# ---------- model ----------

def categories(stats, view):
    """-> (legend list, per-slot {cat: minutes} list). Legend entries carry a colour."""
    slots = [dict() for _ in range(SLOTS)]

    def add(cat, s, e):
        for i in range(max(0, s // SLOT), min(SLOTS, (e - 1) // SLOT + 1)):
            o = overlap(s, e, i * SLOT, (i + 1) * SLOT)
            if o:
                slots[i][cat] = slots[i].get(cat, 0) + o

    legend = []
    if view and view["items"]:
        for n, it in enumerate(view["items"], 1):
            quiet = any(q in it["name"] for q in QUIET_APPS)
            legend.append({"key": n, "name": it["name"], "minutes": it["minutes"],
                           "note": it["note"], "quiet": quiet})
        for t in view["timeline"]:
            s, e = span(t["start"], t["end"])
            add(t["item"] or "other", s, e)
        # time on the computer the timeline didn't cover still shows, in grey
        covered = [sum(c.values()) for c in slots]
        for b in stats.get("app_blocks", []):
            s, e = span(b["start"], b["end"])
            for i in range(max(0, s // SLOT), min(SLOTS, (e - 1) // SLOT + 1)):
                if covered[i] == 0:
                    o = overlap(s, e, i * SLOT, (i + 1) * SLOT)
                    slots[i]["other"] = slots[i].get("other", 0) + o
    else:
        totals = {}
        for b in stats.get("app_blocks", []):
            totals[str(b["app"])] = totals.get(str(b["app"]), 0) + b["minutes"]
        ranked = sorted(totals, key=lambda a: (-totals[a], a))
        keyed = [a for a in ranked if a not in QUIET_APPS][:len(INKS)]
        for n, app in enumerate(keyed, 1):
            legend.append({"key": n, "name": app, "minutes": totals[app], "note": "", "quiet": False})
        for b in stats.get("app_blocks", []):
            s, e = span(b["start"], b["end"])
            app = str(b["app"])
            add(keyed.index(app) + 1 if app in keyed else "other", s, e)

    ink = iter(INKS)
    for entry in legend:
        entry["color"] = GREY if entry["quiet"] else next(ink, GREY)
    return legend, slots


def in_front_minutes(stats):
    """work_start..work_end minus the long (>30 min) away blocks inside it."""
    if not stats.get("work_start") or not stats.get("work_end"):
        return 0
    s, e = span(stats["work_start"], stats["work_end"])
    away = sum(overlap(s, e, *span(b["start"], b["end"])) for b in stats.get("away_blocks", []))
    return max(0, e - s - away)


def build_model(stats, taps, view, md, until_label):
    legend, slot_cats = categories(stats, view)
    colors = {e["key"]: e["color"] for e in legend}
    names = {e["key"]: e["name"] for e in legend}
    colors["other"], names["other"] = GREY, "其他"

    marks = [[] for _ in range(SLOTS)]
    for t in taps:
        kind = t.get("kind")
        if not isinstance(kind, str) or kind not in KINDS or t.get("phase") == "end":
            continue
        hm = datetime.fromtimestamp(t["t"]).strftime("%H:%M")
        marks[day_min(hm) // SLOT].append({"kind": kind, "time": hm})

    shots = [[] for _ in range(SLOTS)]
    for n, sh in enumerate(stats.get("screenshots", [])):
        i = day_min(sh["time"]) // SLOT
        if 0 <= i < SLOTS:
            shots[i].append(n)

    gaps = [span(g["start"], g["end"]) for g in stats.get("water_gaps", [])]

    cells = []
    for i in range(SLOTS):
        cats = slot_cats[i]
        cat = max(cats, key=lambda k: (cats[k], k != "other")) if cats else None
        fill = min(SLOT, sum(cats.values())) if cats else 0
        s0 = i * SLOT
        cells.append({
            "i": i, "cat": cat, "fill": fill,
            "color": colors.get(cat) if cat else None,
            "label": names.get(cat, "") if cat else "",
            "marks": marks[i], "shots": shots[i],
            "dry": any(overlap(s0, s0 + SLOT, a, b) >= SLOT // 2 for a, b in gaps),
        })

    used = [c["i"] for c in cells if c["cat"] or c["marks"]]
    rows = (used[0] // 6, used[-1] // 6) if used else None

    active = in_front_minutes(stats)
    return {"stats": stats, "view": view, "legend": legend, "cells": cells, "rows": rows,
            "active": active, "diary": md_section(md, "我的日记"),
            "review": md_section(md, "复盘"), "has_md": bool(md),
            "until": until_label, "live": False}


# ---------- rendering ----------

E = html.escape


def slot_time(i):
    m = DAY_START_HOUR * 60 + i * SLOT
    return "%02d:%02d" % ((m // 60) % 24, m % 60)


def render_text(body):
    """Very small markdown subset: paragraphs and '- ' lists. Everything escaped."""
    out, para, items = [], [], []

    def flush():
        if para:
            out.append("<p>" + "<br>".join(E(x) for x in para) + "</p>")
            para.clear()
        if items:
            out.append("<ul>" + "".join("<li>" + E(x) + "</li>" for x in items) + "</ul>")
            items.clear()

    for line in body.splitlines():
        s = line.strip()
        if not s:
            flush()
        elif re.match(r"^[-*]\s+", s):
            if para:
                flush()
            items.append(re.sub(r"^[-*]\s+", "", s))
        else:
            if items:
                flush()
            para.append(s)
    flush()
    return "".join(out)


def headline(m):
    v = m["view"]
    if v and v["headline"].strip():
        return v["headline"].strip()
    s = m["stats"]
    if not s.get("work_start"):
        return "今天还没有在电脑前的记录。"
    return "在电脑前 %s，从 %s 到 %s。" % (fmt_minutes(m["active"]), s["work_start"], s["work_end"])


def render_grid(m, shot_list):
    if not m["rows"]:
        return '<p class="empty">这一天还没有记录。</p>'
    r0, r1 = m["rows"]
    out = []
    if r0 > 0:
        out.append('<div class="skip">%s 之前没有记录</div>' % slot_time(r0 * 6))
    k = 0
    for r in range(r0, r1 + 1):
        out.append('<div class="row"><span class="hour">%s</span><div class="cells">'
                   % slot_time(r * 6)[:2])
        for c in m["cells"][r * 6:(r + 1) * 6]:
            t0, t1 = slot_time(c["i"]), slot_time(c["i"] + 1)
            tip = [t0 + "–" + t1]
            if c["label"]:
                tip.append(c["label"])
            tip += ["%s %s %s" % (KINDS[x["kind"]][0], x["time"], KINDS[x["kind"]][1])
                    for x in c["marks"]]
            if c["dry"]:
                tip.append("这段时间没喝水")
            style = ["--d:%d" % k]
            if c["color"]:
                style.append("--c:%s;--f:%.2f" % (c["color"], 0.38 + 0.62 * c["fill"] / SLOT))
            cls = "cell" + (" on" if c["color"] else "") + (" dry" if c["dry"] else "")
            glyphs = "".join(KINDS[x["kind"]][0] for x in c["marks"][:2])
            if len(c["marks"]) > 2:
                glyphs += "<small>+%d</small>" % (len(c["marks"]) - 2)
            if glyphs:
                glyphs = '<span class="mk">%s</span>' % glyphs
            attrs = 'class="%s" style="%s" data-tip="%s" aria-label="%s"' % (
                cls, ";".join(style), E("\n".join(tip)), E("，".join(tip)))
            if c["shots"]:
                out.append('<button type="button" %s data-shot="%d">%s<i class="cam"></i></button>'
                           % (attrs, c["shots"][0], glyphs))
            else:
                out.append('<span %s>%s</span>' % (attrs, glyphs))
            k += 1
        out.append("</div></div>")
    if r1 < 23:
        out.append('<div class="skip">%s 之后没有记录</div>' % slot_time((r1 + 1) * 6))
    return "".join(out)


def render_legend(m):
    if not m["legend"]:
        return ""
    known = [e["minutes"] for e in m["legend"] if e["minutes"]]
    top = max(known) if known else 0
    out = ['<ol class="legend">']
    for e in m["legend"]:
        w = (100.0 * e["minutes"] / top) if (top and e["minutes"]) else 0
        out.append(
            '<li style="--c:%s"><div class="lg-head"><span class="sw"></span>'
            '<span class="lg-name">%s</span><span class="lg-min">%s</span></div>'
            '<div class="bar"><span style="width:%.1f%%"></span></div>%s</li>'
            % (e["color"], E(e["name"]), fmt_minutes(e["minutes"]) if e["minutes"] is not None else "",
               w, '<p class="lg-note">%s</p>' % E(e["note"]) if e["note"] else ""))
    out.append("</ol>")
    return "".join(out)


def render_body(m):
    s = m["stats"]
    c, x = s.get("counts", {}), s.get("extra_counts", {})
    rows = []

    water = c.get("water") or 0
    drops = "".join('<span class="drop"></span>' for _ in range(min(water, 16)))
    rows.append('<div class="b-row b-water"><span class="b-k">喝水</span>'
                '<span class="b-v"><b>%d</b> 次<span class="drops" aria-hidden="true">%s</span></span></div>'
                % (water, drops))
    rows.append('<div class="b-row"><span class="b-k">上厕所</span><span class="b-v"><b>%d</b> 次</span></div>'
                % (c.get("toilet") or 0))

    meals = s.get("meals", {})
    chips = []
    for k in ("breakfast", "lunch", "tea", "dinner"):
        t = meals.get(k)
        chips.append('<span class="meal%s">%s %s<em>%s</em></span>'
                     % ("" if t else " none", KINDS[k][0], KINDS[k][1], t or "没记"))
    rows.append('<div class="b-row b-meals">%s</div>' % "".join(chips))

    nap = s.get("nap")
    if nap:
        end = nap.get("end") or "（未结束）"
        extra = "（%s）" % fmt_minutes(nap["minutes"]) if nap.get("minutes") is not None else ""
        if nap.get("inferred") and nap.get("end"):
            extra += "，结束时间是推算的"
        rows.append('<div class="b-row"><span class="b-k">午睡</span><span class="b-v">%s–%s%s</span></div>'
                    % (nap["start"], end, extra))

    ls = s.get("longest_sitting")
    if ls:
        rows.append('<div class="b-row"><span class="b-k">最长连续坐</span><span class="b-v"><b>%s</b>'
                    '<em>%s–%s</em></span></div>' % (fmt_minutes(ls["minutes"]), ls["start"], ls["end"]))

    small = []
    for k in ("stand", "stretch", "coffee", "snack"):
        if x.get(k):
            small.append("%s %s %d 次" % (KINDS[k][0], KINDS[k][1], x[k]))
    if s.get("meds"):
        small.append("💊 吃药 %s" % s["meds"])
    for k in ("exercise", "meeting", "reading"):
        sess = (s.get("sessions") or {}).get(k) or []
        if sess:
            done = (s.get("session_minutes") or {}).get(k) or 0
            open_ = [x for x in sess if x.get("end") is None]
            text = fmt_minutes(done) if done else ""
            if open_:
                text = (text + "，" if text else "") + "%s 开始，未结束" % open_[-1].get("start", "")
            small.append("%s %s %s" % (KINDS[k][0], KINDS[k][1], text))
    if small:
        rows.append('<div class="b-row b-small">%s</div>'
                    % "".join("<span>%s</span>" % E(t) for t in small))
    for t in s.get("coffee_after_16") or []:
        rows.append('<p class="warn">%s 喝了咖啡，有点晚</p>' % t)
    for g in s.get("water_gaps") or []:
        rows.append('<p class="warn">%s–%s 没有喝水记录</p>' % (g["start"], g["end"]))
    return "".join(rows)


def render_timeline(m):
    v = m["view"]
    colors = {e["key"]: e["color"] for e in m["legend"]}
    if v and v["timeline"]:
        entries = [(t["start"], t["end"], t["text"], colors.get(t["item"], GREY)) for t in v["timeline"]]
    else:
        entries = []
        for b in m["stats"].get("app_blocks", []):
            if entries and entries[-1][3] == b["app"] and day_min(b["start"]) - day_min(entries[-1][1]) <= 5:
                entries[-1] = (entries[-1][0], b["end"], entries[-1][2], b["app"])
            else:
                entries.append((b["start"], b["end"], b["app"], b["app"]))
        byname = {e["name"]: e["color"] for e in m["legend"]}
        entries = [(a, b, t, byname.get(app, GREY)) for a, b, t, app in entries]
    if not entries:
        return ""
    lis = "".join('<li style="--c:%s"><time>%s–%s</time><span>%s</span></li>'
                  % (c, a, b or "", E(t)) for a, b, t, c in entries)
    return '<ol class="tl">%s</ol>' % lis


def render_shots(shot_list):
    if not shot_list:
        return '<p class="empty">今天没有截图。</p>'
    return "".join(
        '<button type="button" class="shot" data-shot="%d"><img loading="lazy" src="%s" alt="%s 的截图">'
        '<time>%s</time></button>' % (n, E(file_url(sh["path"])), sh["time"], sh["time"])
        for n, sh in enumerate(shot_list))


def file_url(path):
    from urllib.parse import quote
    return "file://" + quote(path)


def render_notes(m, edit_url):
    def block(title, body, prompt):
        if body:
            inner = '<div class="ink">%s</div>' % render_text(body)
        else:
            inner = '<p class="blank">%s</p>' % prompt
        return '<section class="note"><h3>%s</h3>%s</section>' % (title, inner)

    link = '<a class="write" href="%s">%s</a>' % (
        E(edit_url), "接着写" if (m["diary"] or m["review"]) else "去写今天的日记")
    return ('<div class="notes">%s%s</div>%s'
            % (block("我的日记", m["diary"], "还没写。今天有什么想记下来的？"),
               block("复盘", m["review"], "还没写。哪里做得好，明天想换个做法的是什么？"),
               link))


CSS = r"""
:root{
  --paper:#f4f6f1; --sheet:#fbfcf9; --grid:#93c0a2; --grid-soft:#cfe2d4;
  --ink:#1d2a23; --ink-2:#5d6d64; --ink-3:#8f9c94; --warn:#b4502d;
  --serif:"Songti SC","STSong","Noto Serif CJK SC","Source Han Serif SC",serif;
  --sans:"PingFang SC","Hiragino Sans GB","Noto Sans CJK SC",system-ui,sans-serif;
  --cell:clamp(30px,6.2vw,56px);
}
@media (prefers-color-scheme:dark){
  :root{--paper:#141915;--sheet:#1a201c;--grid:#3f6b50;--grid-soft:#29392f;
    --ink:#e3ebe5;--ink-2:#a3b2a9;--ink-3:#6f7f75;--warn:#e08a63;}
}
*{box-sizing:border-box}
html{background:var(--paper);color:var(--ink);font:15px/1.7 var(--sans);-webkit-font-smoothing:antialiased}
body{margin:0;padding:48px 28px 80px}
main{max-width:1120px;margin:0 auto}
h1,h2,h3{font-family:var(--serif);font-weight:700;margin:0}
header{display:flex;flex-wrap:wrap;align-items:flex-end;gap:8px 28px;padding-bottom:22px;
  border-bottom:2px solid var(--grid);position:relative}
header::after{content:"";position:absolute;left:0;right:0;bottom:-6px;border-bottom:1px solid var(--grid)}
h1{font-size:clamp(40px,6vw,64px);line-height:1;letter-spacing:.02em}
h1 small{font-size:.42em;margin-left:.5em;color:var(--ink-2);font-weight:400}
.when{margin-left:auto;text-align:right;color:var(--ink-2);font-size:14px;line-height:1.5}
.when b{font-family:var(--serif);font-size:22px;color:var(--ink);font-weight:700}
.headline{font-family:var(--serif);font-size:clamp(20px,2.4vw,26px);line-height:1.55;
  margin:28px 0 36px;max-width:36em;text-wrap:pretty}
.live{font-size:13px;color:var(--ink-3);margin:-24px 0 32px}
.top{display:grid;grid-template-columns:minmax(0,auto) minmax(260px,1fr);gap:40px 56px;align-items:start}
h2{font-size:19px;margin-bottom:14px}
h2 span{font-family:var(--sans);font-weight:400;font-size:13px;color:var(--ink-3);margin-left:10px}
/* the manuscript-paper grid */
.sheet{background:var(--sheet);border:2px solid var(--grid);padding:14px 16px 16px 10px;
  outline:1px solid var(--grid);outline-offset:3px;width:max-content;max-width:100%}
.row{display:flex;align-items:center;gap:8px}
.row+.row{margin-top:7px}
.hour{width:22px;text-align:right;font-family:var(--serif);font-size:13px;color:var(--ink-3)}
.cells{display:grid;grid-template-columns:repeat(6,var(--cell));border:1px solid var(--grid)}
.cell{position:relative;height:var(--cell);border:0;border-left:1px solid var(--grid-soft);padding:0;
  background:transparent;font:13px/1 var(--sans);display:flex;align-items:center;justify-content:center;
  gap:1px;color:var(--ink)}
.cell:first-child{border-left:0}
.cell:nth-child(4){border-left-color:var(--grid)}
.cell.on::before{content:"";position:absolute;inset:3px;border-radius:2px;background:var(--c);
  opacity:var(--f);animation:ink .5s cubic-bezier(.2,.7,.3,1) both;animation-delay:calc(var(--d)*6ms)}
.cell>*{position:relative}
.mk{background:var(--sheet);border-radius:9px;padding:1px 4px;font-size:12px;line-height:16px;
  white-space:nowrap;box-shadow:0 0 0 1px var(--grid-soft)}
.mk small{font-size:10px;color:var(--ink-2);margin-left:1px}
.cell.dry{box-shadow:inset 0 -3px 0 var(--warn)}
.cam{position:absolute;right:4px;top:4px;width:5px;height:5px;border-radius:50%;
  background:var(--ink);opacity:.35}
.cell.on .cam{background:#fff;opacity:.85}
button.cell{cursor:zoom-in}
.cell[data-tip]:hover::after,.cell[data-tip]:focus-visible::after{content:attr(data-tip);white-space:pre;
  position:absolute;left:50%;bottom:calc(100% + 8px);transform:translateX(-50%);z-index:5;
  background:var(--ink);color:var(--paper);font:12px/1.5 var(--sans);padding:6px 9px;border-radius:4px;
  pointer-events:none;text-align:left}
.skip{font-size:12px;color:var(--ink-3);padding:2px 0 6px 30px}
.skip:last-child{padding:8px 0 0 30px}
@keyframes ink{from{transform:scale(.35);opacity:0}}
:focus-visible{outline:2px solid var(--ink);outline-offset:2px}
/* right column */
.side>section+section{margin-top:36px}
.legend{list-style:none;margin:0;padding:0}
.legend li+li{margin-top:14px}
.lg-head{display:flex;align-items:baseline;gap:10px}
.sw{width:12px;height:12px;border-radius:2px;background:var(--c);flex:none;transform:translateY(1px)}
.lg-name{font-weight:600}
.lg-min{margin-left:auto;font-family:var(--serif);color:var(--ink-2);white-space:nowrap}
.bar{height:3px;background:var(--grid-soft);margin:6px 0 0 22px}
.bar span{display:block;height:100%;background:var(--c)}
.lg-note{margin:5px 0 0 22px;font-size:13px;color:var(--ink-2);line-height:1.6}
.b-row{display:flex;align-items:baseline;gap:12px;padding:9px 0;border-bottom:1px dashed var(--grid-soft)}
.b-k{color:var(--ink-2);width:5.5em;flex:none}
.b-v b{font-family:var(--serif);font-size:22px;margin-right:2px}
.b-v em{font-style:normal;color:var(--ink-3);margin-left:8px;font-size:13px}
.drops{display:inline-flex;flex-wrap:wrap;gap:4px;margin-left:12px;vertical-align:middle}
.drop{width:8px;height:11px;background:#3d8fc4;border-radius:50% 50% 50% 50%/60% 60% 40% 40%;
  clip-path:polygon(50% 0,100% 62%,92% 88%,50% 100%,8% 88%,0 62%)}
.b-meals{flex-wrap:wrap;gap:6px 18px}
.meal em{font-style:normal;font-family:var(--serif);margin-left:6px}
.meal.none{color:var(--ink-3)}
.b-small{flex-wrap:wrap;gap:4px 16px;font-size:14px}
.warn{margin:10px 0 0;color:var(--warn);font-size:14px}
/* lower sections */
.lower{margin-top:56px}
.tl{list-style:none;margin:0;padding:0}
.tl li{display:grid;grid-template-columns:94px 1fr;gap:12px;padding:6px 0 6px 14px;
  border-left:3px solid var(--c);font-size:14px}
.tl li+li{margin-top:4px}
.tl time{font-family:var(--serif);color:var(--ink-2);white-space:nowrap}
.film{margin-top:56px}
.strip{display:flex;gap:10px;overflow-x:auto;padding-bottom:10px;scroll-snap-type:x proximity}
.shot{flex:none;scroll-snap-align:start}
.shot{border:0;padding:0;background:none;cursor:zoom-in;text-align:left;color:var(--ink-2)}
.shot img{display:block;height:108px;width:auto;max-width:none;min-width:150px;border:1px solid var(--grid-soft);
  border-radius:3px;background:var(--sheet)}
.shot time{display:block;font:12px/1.8 var(--serif)}
.notes{display:grid;grid-template-columns:1fr 1fr;gap:28px}
.note{background-color:var(--sheet);border:1px solid var(--grid);padding:18px 22px 22px;
  min-height:220px}
.note h3{font-size:18px;margin-bottom:12px}
.note .ink,.blank{line-height:32px;font-size:15px;
  background-image:repeating-linear-gradient(to bottom,transparent 0 31px,var(--grid-soft) 31px 32px)}
.note .ink p,.note .ink ul{margin:0}
.note .ink p+p,.note .ink p+ul,.note .ink ul+p{margin-top:32px}
.note .ink ul{padding-left:1.2em}
.blank{color:var(--ink-3);line-height:32px;margin:0}
.write{display:inline-block;margin-top:16px;color:var(--ink);font-weight:600;text-decoration:none;
  border-bottom:2px solid var(--grid);padding-bottom:1px}
.write:hover{border-color:var(--ink)}
.empty{color:var(--ink-3)}
footer{margin-top:64px;font-size:12px;color:var(--ink-3)}
/* lightbox */
dialog{border:0;padding:0;background:transparent;max-width:min(1280px,94vw)}
dialog::backdrop{background:rgba(12,18,14,.82)}
dialog img{display:block;max-width:100%;max-height:82vh;border-radius:4px}
.lb-bar{display:flex;align-items:center;gap:14px;color:#e6ede8;font-size:14px;padding:10px 2px 0}
.lb-bar time{font-family:var(--serif);font-size:20px}
.lb-bar button{margin-left:auto;background:none;border:1px solid #6f8b79;color:#e6ede8;border-radius:4px;
  padding:4px 12px;font:inherit;cursor:pointer}
.lb-bar button+button{margin-left:0}
@media (max-width:900px){
  .top,.notes{grid-template-columns:minmax(0,1fr)}
  .when{margin-left:0;text-align:left}
  .sheet{width:auto}
  .cells{grid-template-columns:repeat(6,minmax(0,1fr));flex:1}
  .cell{height:auto;aspect-ratio:1}
  body{padding:32px 16px 64px}
}
@media (prefers-reduced-motion:reduce){.cell.on::before{animation:none}}
"""

JS = r"""
const shots = JSON.parse(document.getElementById('shots').textContent);
const dlg = document.querySelector('dialog'), img = dlg.querySelector('img'),
      cap = dlg.querySelector('time');
let cur = 0;
function show(n){ if(!shots.length) return; cur=(n+shots.length)%shots.length;
  img.src=shots[cur].url; img.alt=shots[cur].time+' 的截图'; cap.textContent=shots[cur].time;
  if(!dlg.open) dlg.showModal(); }
document.addEventListener('click', e => {
  const b = e.target.closest('[data-shot]'); if (b) show(+b.dataset.shot);
});
dlg.addEventListener('click', e => { if (e.target === dlg) dlg.close(); });
dlg.querySelector('.prev').onclick = () => show(cur-1);
dlg.querySelector('.next').onclick = () => show(cur+1);
dlg.querySelector('.close').onclick = () => dlg.close();
document.addEventListener('keydown', e => { if(!dlg.open) return;
  if(e.key==='ArrowLeft') show(cur-1); if(e.key==='ArrowRight') show(cur+1); });
"""


# today's page only: reload every minute to pick up the re-rendered file,
# but not while a screenshot is open or the tab is in the background
LIVE_JS = r"""
setInterval(() => {
  if (document.visibilityState === 'visible' && !dlg.open) location.reload();
}, 60000);
"""


def render(m, edit_url, generated):
    s = m["stats"]
    d, wd = title_date(s["day"])
    shot_list = s.get("screenshots", [])
    when = ""
    if s.get("work_start"):
        when = ('<div class="when">在电脑前 <b>%s</b><br>%s – %s</div>'
                % (fmt_minutes(m["active"]), s["work_start"], s["work_end"]))
    live = ""
    if not m["has_md"]:
        live = '<p class="live">截至 %s 的实时数据；晚上 22:45 写好文字小结后会自动补上。</p>' % m["until"]
    shots_json = json.dumps([{"time": x["time"], "url": file_url(x["path"])} for x in shot_list],
                            ensure_ascii=False).replace("</", "<\\/")
    return """<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{d} {wd} · 每日记录</title>
<style>{css}</style></head>
<body><main>
<header><h1>{d}<small>{wd}</small></h1>{when}</header>
<p class="headline">{headline}</p>{live}
<div class="top">
  <section><h2>一天 144 格<span>每格 10 分钟，点有小圆点的格子看截图</span></h2>
    <div class="sheet">{grid}</div></section>
  <div class="side">
    <section><h2>做了什么</h2>{legend}</section>
    <section><h2>身体</h2>{body}</section>
    <section><h2>时间线</h2>{timeline}</section>
  </div>
</div>
<section class="film"><h2>截图<span>{nshots} 张，左右滑动</span></h2><div class="strip">{shots}</div></section>
<section class="lower"><h2>写给自己</h2>{notes}</section>
<footer>生成于 {generated}{livenote}</footer>
</main>
<dialog aria-label="截图"><img alt=""><div class="lb-bar"><time></time>
<button type="button" class="prev">上一张</button><button type="button" class="next">下一张</button>
<button type="button" class="close">关闭</button></div></dialog>
<script type="application/json" id="shots">{shots_json}</script>
<script>{js}{livejs}</script>
</body></html>
""".format(d=d, wd=wd, css=CSS, js=JS, when=when, headline=E(headline(m)), live=live,
           grid=render_grid(m, shot_list), legend=render_legend(m) or '<p class="empty">还没有记录。</p>',
           body=render_body(m), timeline=render_timeline(m) or '<p class="empty">还没有记录。</p>',
           nshots=len(shot_list), shots=render_shots(shot_list), notes=render_notes(m, edit_url),
           generated=generated, shots_json=shots_json,
           livenote="。今天的页面每分钟自动刷新" if m["live"] else "",
           livejs=LIVE_JS if m["live"] else "")


# ---------- entry ----------

def day_end(day):
    d = date.fromisoformat(day) + timedelta(days=1)
    return datetime(d.year, d.month, d.day, DAY_START_HOUR).timestamp()


def build_page(root, summary_dir, day, now=None):
    now = datetime.now().timestamp() if now is None else now
    until = min(now, day_end(day))
    stats = daystats.build_stats(root, day, until)
    # daystats sorts by "HH:MM"; after-midnight shots belong at the end of the day
    stats["screenshots"] = sorted(stats.get("screenshots", []), key=lambda x: day_min(x["time"]))
    taps = read_taps(root, day, until)
    md = read_text(os.path.join(summary_dir, day + ".md"))
    view = load_view(os.path.join(summary_dir, ".view", day + ".json"))
    m = build_model(stats, taps, view, md, datetime.fromtimestamp(until).strftime("%H:%M"))
    m["live"] = now < day_end(day)
    edit_url = "hammerspoon://daylog-edit?day=" + day
    return render(m, edit_url, datetime.fromtimestamp(now).strftime("%Y-%m-%d %H:%M"))


def write_atomic(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".dayview-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def main(argv=None):
    p = argparse.ArgumentParser(description="Render a daylog day as HTML")
    p.add_argument("--root", default="~/.daylog")
    p.add_argument("--summary-dir", default="~/Documents/每日记录")
    p.add_argument("--day", required=True)
    p.add_argument("--out", help="default: <summary-dir>/<day>.html")
    a = p.parse_args(argv)
    try:
        date.fromisoformat(a.day)
    except ValueError as e:
        p.error("invalid --day: %s" % e)
    summary_dir = os.path.expanduser(a.summary_dir)
    out = os.path.expanduser(a.out) if a.out else os.path.join(summary_dir, a.day + ".html")
    write_atomic(out, build_page(a.root, summary_dir, a.day))
    print(out)


if __name__ == "__main__":
    main()
