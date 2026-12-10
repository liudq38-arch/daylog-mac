-- core.lua tests (pure logic)
local core = require("daylog.core")

local function T(day, h, m, s)
  return os.time { year = 2026, month = 12, day = day, hour = h, min = m or 0, sec = s or 0 }
end

local function tap(t, kind)
  return core.makeRecord(t, { type = "tap", kind = kind })
end
local function undo(t, target)
  return core.makeRecord(t, { type = "undo", target_ts = target })
end

test("core.dayKey: 04:00 day boundary", function()
  eq(core.dayKey(T(9, 3, 59), 4), "2026-12-08")
  eq(core.dayKey(T(9, 4, 0), 4), "2026-12-09")
  eq(core.dayKey(T(10, 1, 30), 4), "2026-12-09")
end)

test("core.isoTs: format with colon offset", function()
  local s = core.isoTs(T(9, 14, 32, 5))
  truthy(s:match("^2026%-12%-09T14:32:05[+-]%d%d:%d%d$"), "got " .. s)
end)

test("core.makeRecord: adds ts and t", function()
  local t = T(9, 14, 32, 5)
  local r = core.makeRecord(t, { type = "tap", kind = "water" })
  eq(r.t, t)
  eq(r.ts, core.isoTs(t))
  eq(r.kind, "water")
end)

test("core.counts: undo removes a tap", function()
  local w1, w2, w3 = tap(T(9, 9), "water"), tap(T(9, 10), "water"), tap(T(9, 11), "water")
  local to = tap(T(9, 12), "toilet")
  local ev = { w1, w2, w3, to, undo(T(9, 13), w2.ts) }
  eq(core.counts(ev), { water = 2, refill = 0, toilet = 1, breakfast = 0, lunch = 0,
    dinner = 0, tea = 0, nap = 0, stand = 0, stretch = 0, exercise = 0, coffee = 0,
    snack = 0, meds = 0, meeting = 0, reading = 0 })
end)

test("core.effectiveTaps: ignores non-taps and undone taps", function()
  local a = tap(T(9, 9), "water")
  local b = tap(T(9, 10, 1), "lunch")
  local r = core.makeRecord(T(9, 10, 2), { type = "reminder", kind = "water" })
  local out = core.effectiveTaps({ a, b, r, undo(T(9, 11), a.ts) })
  eq(#out, 1)
  eq(out[1].ts, b.ts)
end)

test("core.lastUndoTarget: walks back through undos", function()
  local a, b = tap(T(9, 9), "water"), tap(T(9, 10), "toilet")
  eq(core.lastUndoTarget({ a, b }), b.ts)
  local ev = { a, b, undo(T(9, 11), b.ts) }
  eq(core.lastUndoTarget(ev), a.ts)
  ev[#ev + 1] = undo(T(9, 12), a.ts)
  eq(core.lastUndoTarget(ev), nil)
  eq(core.lastUndoTarget({}), nil)
end)

test("core.lastTap: skips undone taps", function()
  local w1, w2 = tap(T(9, 9), "water"), tap(T(9, 10), "water")
  local ev = { w1, w2, undo(T(9, 11), w2.ts) }
  eq(core.lastTap(ev, "water"), w1.t)
  eq(core.lastTap(ev, "lunch"), nil)
end)

local function nap(t, phase)
  return core.makeRecord(t, { type = "tap", kind = "nap", phase = phase })
end

test("core.counts: water twice and one nap start", function()
  local ev = { tap(T(9, 9), "water"), tap(T(9, 10), "water"), nap(T(9, 13), "start"), nap(T(9, 13, 40), "end") }
  eq(core.counts(ev), { water = 2, refill = 0, toilet = 0, breakfast = 0, lunch = 0,
    dinner = 0, tea = 0, nap = 1, stand = 0, stretch = 0, exercise = 0, coffee = 0,
    snack = 0, meds = 0, meeting = 0, reading = 0 })
end)

test("core.onceDone: time of the effective tap, nil after undo", function()
  local l = tap(T(9, 12, 10), "lunch")
  eq(core.onceDone({}, "lunch"), nil)
  eq(core.onceDone({ l }, "lunch"), l.t)
  eq(core.onceDone({ l }, "dinner"), nil)
  eq(core.onceDone({ l, undo(T(9, 12, 20), l.ts) }, "lunch"), nil)
end)

test("core.napState: none / sleeping / done / undo end", function()
  eq({ core.napState({}) }, { "none" })
  local s, e = nap(T(9, 13, 5), "start"), nap(T(9, 13, 40), "end")
  eq({ core.napState({ s }) }, { "sleeping", s.t })
  eq({ core.napState({ s, e }) }, { "done", s.t, e.t })
  eq({ core.napState({ s, e, undo(T(9, 13, 41), e.ts) }) }, { "sleeping", s.t })
  eq({ core.napState({ s, e, undo(T(9, 13, 41), e.ts), undo(T(9, 13, 42), s.ts) }) }, { "none" })
end)

test("core.lastUndoTarget: nap end is undoable, then nap start", function()
  local s, e = nap(T(9, 13, 5), "start"), nap(T(9, 13, 40), "end")
  eq(core.lastUndoTarget({ s, e }), e.ts)
  eq(core.lastUndoTarget({ s, e, undo(T(9, 14), e.ts) }), s.ts)
end)

test("core.intervalDue: interval", function()
  local now = T(9, 15)
  local o = { now = now, lastTap = now - 59 * 60, interval = 60, repeat_ = 30 }
  eq(core.intervalDue(o), false)
  o.lastTap = now - 60 * 60
  eq(core.intervalDue(o), true)
end)

test("core.intervalDue: firstActive fallback", function()
  local now = T(9, 15)
  eq(core.intervalDue { now = now, firstActive = now - 61 * 60, interval = 60, repeat_ = 30 }, true)
  eq(core.intervalDue { now = now, firstActive = now - 59 * 60, interval = 60, repeat_ = 30 }, false)
  eq(core.intervalDue { now = now, interval = 60, repeat_ = 30 }, false)
end)

test("core.intervalDue: repeat", function()
  local now = T(9, 15)
  local o = { now = now, lastTap = now - 90 * 60, interval = 60, repeat_ = 30, lastReminder = now - 10 * 60 }
  eq(core.intervalDue(o), false)
  o.lastReminder = now - 30 * 60
  eq(core.intervalDue(o), true)
end)

test("core.mealDue", function()
  local function o(h, m, extra)
    local r = { now = T(9, h, m), at = "12:00", since = "10:30", sentTimes = {} }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
  end
  eq(core.mealDue(o(11, 59)), false)
  eq(core.mealDue(o(12, 0)), true)
  eq(core.mealDue(o(12, 0, { lastMeal = T(9, 11, 0) })), false)
  eq(core.mealDue(o(12, 5, { lastMeal = T(9, 10, 0) })), true)
  eq(core.mealDue(o(12, 29, { sentTimes = { T(9, 12, 0) } })), false)
  eq(core.mealDue(o(12, 30, { sentTimes = { T(9, 12, 0) } })), true)
  eq(core.mealDue(o(12, 45, { sentTimes = { T(9, 12, 0), T(9, 12, 30) } })), false)
end)

test("core.inRemindHours", function()
  eq(core.inRemindHours(T(9, 7, 59), 8, 23), false)
  eq(core.inRemindHours(T(9, 8, 0), 8, 23), true)
  eq(core.inRemindHours(T(9, 22, 59), 8, 23), true)
  eq(core.inRemindHours(T(9, 23, 0), 8, 23), false)
end)

test("core.isExcluded", function()
  local list = { "com.tencent.xinWeChat", "com.tencent.qq" }
  eq(core.isExcluded("com.tencent.qq", list), true)
  eq(core.isExcluded("com.apple.Safari", list), false)
  eq(core.isExcluded(nil, list), false)
end)

test("core.mealDue: 2nd reminder 30 min after the first actual send", function()
  local o = { at = "12:00", since = "10:30", sentTimes = { T(9, 12, 45) } }
  o.now = T(9, 12, 46); eq(core.mealDue(o), false)
  o.now = T(9, 13, 14); eq(core.mealDue(o), false)
  o.now = T(9, 13, 15); eq(core.mealDue(o), true)
end)

test("core.isActivityRecord", function()
  local ign = { "com.apple.notificationcenterui" }
  eq(core.isActivityRecord({ type = "focus", bundle = "com.apple.Safari" }, ign), true)
  eq(core.isActivityRecord({ type = "focus", bundle = "com.apple.notificationcenterui" }, ign), false)
  for _, t in ipairs({ "idle_end", "unlock", "wake" }) do eq(core.isActivityRecord({ type = t }, ign), true) end
  for _, t in ipairs({ "idle_start", "lock", "sleep" }) do eq(core.isActivityRecord({ type = t }, ign), false) end
end)

test("core.napActive: ends on activity, ignores banners, 3 h cap", function()
  local ign = { "com.apple.notificationcenterui" }
  local function nap(t, phase) return core.makeRecord(t, { type = "tap", kind = "nap", phase = phase }) end
  local ev = { nap(T(9, 13, 0), "start") }
  local function act(t, typ, b) return core.makeRecord(t, { type = typ, bundle = b }) end
  eq(core.napActive({}, {}, T(9, 13, 30), ign), false)
  eq(core.napActive(ev, {}, T(9, 13, 30), ign), true)
  eq(core.napActive(ev, { act(T(9, 13, 10), "focus", "com.apple.notificationcenterui"), act(T(9, 13, 12), "idle_start"),
    act(T(9, 13, 14), "lock") }, T(9, 13, 30), ign), true, "banner/idle_start/lock do not end it")
  eq(core.napActive(ev, { act(T(9, 12, 0), "unlock") }, T(9, 13, 30), ign), true, "activity before start ignored")
  for _, typ in ipairs({ "idle_end", "unlock", "wake" }) do
    eq(core.napActive(ev, { act(T(9, 13, 20), typ) }, T(9, 13, 30), ign), false, typ)
  end
  eq(core.napActive(ev, { act(T(9, 13, 20), "focus", "com.apple.Safari") }, T(9, 13, 30), ign), false)
  eq(core.napActive(ev, {}, T(9, 15, 59), ign), true)
  eq(core.napActive(ev, {}, T(9, 16, 0), ign), false, "3 h elapsed")
  ev[2] = nap(T(9, 13, 40), "end")
  eq(core.napActive(ev, {}, T(9, 13, 50), ign), false, "ended")
end)

test("core.counts: refill also counts as a water drink", function()
  local ev = { tap(T(9, 9), "water"), tap(T(9, 10), "water"), tap(T(9, 11), "refill") }
  local c = core.counts(ev)
  eq(c.water, 3)
  eq(c.refill, 1)
end)

test("core.lastWaterTap: refill counts, undone refill does not", function()
  local w, r = tap(T(9, 9), "water"), tap(T(9, 30), "refill")
  eq(core.lastWaterTap({ w, r }), T(9, 30))
  eq(core.lastWaterTap({ w, r, undo(T(9, 31), r.ts) }), T(9, 9))
  eq(core.counts({ w, r, undo(T(9, 31), r.ts) }).water, 1)
  eq(core.lastWaterTap({}), nil)
end)

local function tapP(t, kind, phase)
  return core.makeRecord(t, { type = "tap", kind = kind, phase = phase })
end

test("core.counts: new kinds present, toggle kinds count only starts", function()
  local c = core.counts({})
  eq(c.stand, 0)
  eq(c.meds, 0)
  eq(c.meeting, 0)
  local ev = { tapP(T(9, 9), "exercise", "start"), tapP(T(9, 10), "exercise", "end"),
    tapP(T(9, 11), "exercise", "start") }
  eq(core.counts(ev).exercise, 2)
end)

test("core.toggleState: idle / running / undo of end", function()
  eq({ core.toggleState({}, "meeting") }, { "idle" })
  local s = tapP(T(9, 9), "meeting", "start")
  eq({ core.toggleState({ s }, "meeting") }, { "running", T(9, 9) })
  local e = tapP(T(9, 10), "meeting", "end")
  eq({ core.toggleState({ s, e }, "meeting") }, { "idle" })
  eq({ core.toggleState({ s, e, undo(T(9, 11), e.ts) }, "meeting") }, { "running", T(9, 9) })
end)

test("core.toggleActive: running within cap only", function()
  local s = tapP(T(9, 9), "meeting", "start")
  eq(core.toggleActive({ s }, "meeting", T(9, 11), 3 * 3600), true)
  eq(core.toggleActive({ s }, "meeting", T(9, 12), 3 * 3600), false)
  eq(core.toggleActive({}, "meeting", T(9, 11), 3 * 3600), false)
end)

test("core.lastBreak: only reset taps count", function()
  local reset = { "stand", "toilet", "refill", "stretch", "exercise" }
  local to = tap(T(9, 10), "toilet")
  eq(core.lastBreak({ to }, reset), T(9, 10))
  eq(core.lastBreak({ tap(T(9, 10), "water") }, reset), nil)
  local st = tap(T(9, 10), "stand")
  eq(core.lastBreak({ st, undo(T(9, 11), st.ts) }, reset), nil)
  eq(core.lastBreak({}, reset), nil)
end)

test("core.lastAwayBreak: end of the last away period of at least minSeconds", function()
  local function a(t, ty, idle) return { type = ty, t = t, idle = idle } end
  local M15 = 15 * 60
  -- a 4 s lock is not a break
  eq(core.lastAwayBreak({ a(T(9, 9, 0), "lock"), a(T(9, 9, 0, 4), "unlock") }, M15, 300), nil)
  -- idle_start is dated back by its idle seconds: 9:15-9:30 is 15 min
  eq(core.lastAwayBreak({ a(T(9, 9, 20), "idle_start", 300), a(T(9, 9, 30), "idle_end") }, M15, 300), T(9, 9, 30))
  -- no idle field: back by the default; 9:16-9:30 is 14 min
  eq(core.lastAwayBreak({ a(T(9, 9, 21), "idle_start"), a(T(9, 9, 30), "idle_end") }, M15, 300), nil)
  -- overlapping lock and idle merge into one period
  eq(core.lastAwayBreak({ a(T(9, 10, 0), "lock"), a(T(9, 10, 6), "idle_start", 360), a(T(9, 10, 10), "unlock"),
    a(T(9, 10, 10), "idle_end"), a(T(9, 10, 12), "lock"), a(T(9, 10, 20), "unlock") }, M15, 300), nil)
  eq(core.lastAwayBreak({ a(T(9, 10, 0), "lock"), a(T(9, 10, 6), "idle_start", 360), a(T(9, 10, 16), "unlock"),
    a(T(9, 10, 16), "idle_end") }, M15, 300), T(9, 10, 16))
  -- the latest qualifying one wins; a short one after it does not change that
  eq(core.lastAwayBreak({ a(T(9, 12, 0), "sleep"), a(T(9, 13, 0), "wake"), a(T(9, 14, 0), "lock"), a(T(9, 14, 1), "unlock") },
    M15, 300), T(9, 13, 0))
  -- a period still open is not a break yet; a stray closing record is ignored
  eq(core.lastAwayBreak({ a(T(9, 9, 0), "unlock"), a(T(9, 9, 5), "lock") }, M15, 300), nil)
  eq(core.lastAwayBreak({}, M15, 300), nil)
end)

test("core.sessionIntervals: closed, open (to now) and capped sessions", function()
  local H = 3 * 3600
  eq(core.sessionIntervals({ tapP(T(9, 9, 0), "reading", "start"), tapP(T(9, 10, 0), "reading", "end") },
    "reading", T(9, 12, 0), H), { { T(9, 9, 0), T(9, 10, 0) } })
  eq(core.sessionIntervals({ tapP(T(9, 11, 0), "reading", "start") }, "reading", T(9, 11, 30), H),
    { { T(9, 11, 0), T(9, 11, 30) } })
  eq(core.sessionIntervals({ tapP(T(9, 8, 0), "reading", "start") }, "reading", T(9, 12, 0), H),
    { { T(9, 8, 0), T(9, 11, 0) } })
  local st = tapP(T(9, 9, 0), "reading", "start")
  eq(core.sessionIntervals({ st, undo(T(9, 9, 1), st.ts) }, "reading", T(9, 10, 0), H), {})
  eq(core.sessionIntervals({ tapP(T(9, 9, 0), "meeting", "start") }, "reading", T(9, 10, 0), H), {})
end)

test("core.lastAwayBreak: time inside `present` intervals is not away", function()
  local function a(t, ty) return { type = ty, t = t } end
  local acts = { a(T(9, 10, 0), "lock"), a(T(9, 11, 0), "unlock") }
  eq(core.lastAwayBreak(acts, 15 * 60, 300, { { T(9, 10, 5), T(9, 10, 50) } }), nil)
  eq(core.lastAwayBreak(acts, 15 * 60, 300, { { T(9, 10, 0), T(9, 10, 30) } }), T(9, 11, 0))
  eq(core.lastAwayBreak(acts, 15 * 60, 300, {}), T(9, 11, 0))
end)
