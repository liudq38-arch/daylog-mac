local ui = require("daylog.ui")

local function counts(extra)
  local c = { water = 2, refill = 0, toilet = 1, breakfast = 0, lunch = 0, dinner = 0, tea = 0, nap = 0 }
  for k, v in pairs(extra or {}) do c[k] = v end
  return c
end

test("ui title shows counts and meal marks", function()
  eq(ui._title(counts()), "💧2 🚰0 🚻1 早–午–晚–茶–")
  eq(ui._title(counts({ breakfast = 1 })), "💧2 🚰0 🚻1 早✓午–晚–茶–")
  eq(ui._title(counts({ breakfast = 1, lunch = 1, dinner = 1, tea = 1 })), "💧2 🚰0 🚻1 早✓午✓晚✓茶✓")
end)

test("ui title adds 😴 while napping", function()
  eq(ui._title(counts({ breakfast = 1 }), true), "💧2 🚰0 🚻1 早✓午–晚–茶– 😴")
end)

test("ui menuTitle: hint, done meals, nap states", function()
  local t = os.time({ year = 2026, month = 12, day = 9, hour = 12, min = 10 })
  local mk = require("daylog.core").makeRecord
  local function tp(tt, kind, phase) return mk(tt, { type = "tap", kind = kind, phase = phase }) end
  local ev = { tp(t, "lunch") }
  eq(ui._menuTitle("water", ev), "💧 喝水    ⌥1")
  eq(ui._menuTitle("lunch", ev), "🍱 午饭 ✓ 12:10    ⌥5")
  eq(ui._menuTitle("dinner", ev), "🍽 晚饭    ⌥6")
  eq(ui._menuTitle("nap", ev), "😴 开始午睡    ⌥8")
  ev[#ev + 1] = tp(t + 3000, "nap", "start")
  eq(ui._menuTitle("nap", ev), "😴 结束午睡    ⌥8")
  ev[#ev + 1] = tp(t + 5100, "nap", "end")
  eq(ui._menuTitle("nap", ev), "😴 午睡 ✓ 13:00–13:35    ⌥8")
end)

test("ui recordList newest first, undone excluded", function()
  local t = os.time({ year = 2026, month = 12, day = 9, hour = 10, min = 0, sec = 0 })
  local core = require("daylog.core")
  local ev = {
    core.makeRecord(t, { type = "tap", kind = "water" }),
    core.makeRecord(t + 60, { type = "tap", kind = "lunch" }),
    core.makeRecord(t + 120, { type = "tap", kind = "toilet" }),
    core.makeRecord(t + 180, { type = "undo", target_ts = core.isoTs(t + 120) }),
  }
  eq(ui._recordList(ev), { { text = "10:01 午饭" }, { text = "10:00 喝水" } })
  eq(ui._recordList({}), {})
end)

test("ui debounce: same kind within 1 s dropped, different kind accepted with unique second", function()
  local prev = { clock = 100.0, sec = 1000, kind = "water" }
  eq({ ui._debounce(nil, "water", 5, 77) }, { true, 77 })
  eq({ ui._debounce(prev, "water", 100.4, 1000) }, { false })
  eq({ ui._debounce(prev, "water", 100.9, 1001) }, { false })
  eq({ ui._debounce(prev, "toilet", 100.4, 1000) }, { true, 1001 }, "other kind, same second -> +1")
  eq({ ui._debounce(prev, "toilet", 100.4, 1001) }, { true, 1001 }, "other kind, next second")
  eq({ ui._debounce(prev, "water", 101.2, 1001) }, { true, 1001 })
  eq({ ui._debounce(prev, "water", 101.2, 1000) }, { true, 1001 }, "never reuse a second")
end)

test("ui recordList shows nap start/end labels", function()
  local core = require("daylog.core")
  local t = os.time({ year = 2026, month = 12, day = 9, hour = 13, min = 0, sec = 0 })
  local ev = {
    core.makeRecord(t, { type = "tap", kind = "nap", phase = "start" }),
    core.makeRecord(t + 1800, { type = "tap", kind = "nap", phase = "end" }),
  }
  eq(ui._recordList(ev), { { text = "13:30 结束午睡" }, { text = "13:00 开始午睡" } })
end)

test("ui title: 2 water + 1 refill shows water 3 and refill 1", function()
  local core = require("daylog.core")
  local t = os.time({ year = 2026, month = 12, day = 9, hour = 10, min = 0, sec = 0 })
  local ev = {
    core.makeRecord(t, { type = "tap", kind = "water" }),
    core.makeRecord(t + 60, { type = "tap", kind = "water" }),
    core.makeRecord(t + 120, { type = "tap", kind = "refill" }),
  }
  eq(ui._title(core.counts(ev)), "💧3 🚰1 🚻0 早–午–晚–茶–")
end)
