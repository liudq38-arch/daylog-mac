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

test("ui menuTitle: new kinds, toggles, once without hint", function()
  local core = require("daylog.core")
  local t = os.time({ year = 2026, month = 12, day = 9, hour = 14, min = 5, sec = 0 })
  local function tp(tt, kind, phase) return core.makeRecord(tt, { type = "tap", kind = kind, phase = phase }) end
  eq(ui._menuTitle("stand", {}), "🧍 站立    ⌥9")
  eq(ui._menuTitle("coffee", {}), "☕ 咖啡")
  local m = os.time({ year = 2026, month = 12, day = 9, hour = 21, min = 5, sec = 0 })
  eq(ui._menuTitle("meds", { tp(m, "meds") }), "💊 吃药 ✓ 21:05")
  eq(ui._menuTitle("meeting", {}), "📞 开始开会")
  eq(ui._menuTitle("exercise", {}), "🚶 开始运动")
  local ev = { tp(t, "meeting", "start") }
  eq(ui._menuTitle("meeting", ev), "📞 结束开会（14:05 开始）")
  ev[#ev + 1] = tp(t + 600, "meeting", "end")
  eq(ui._menuTitle("meeting", ev), "📞 开始开会")
end)

test("ui menuItems follows menuLayout", function()
  local items = ui._menuItems({})
  eq(items[4].kind, "stand")
  eq(items[5].title, "-")
  eq(items[6].title, "🍽 吃饭")
  eq(#items[6].menu, 4)
  eq(items[6].menu[1].kind, "breakfast")
  eq(items[#items - 2].kind, "meeting")
  eq(items[#items - 1].kind, "reading")
  eq(items[#items - 1].title, "📖 开始看书")
  eq(items[#items].kind, "nap")
end)

test("ui pickerChoices lists every kind with pinyin", function()
  local ch = ui._pickerChoices({})
  eq(#ch, 16)
  local by = {}
  for _, c in ipairs(ch) do by[c.kind] = c end
  eq(by.coffee.text, "☕ 咖啡")
  eq(by.coffee.subText, "kafei")
  eq(by.water.subText, "heshui  ⌥1")
  eq(by.nap.text, "😴 开始午睡")
  eq(ch[1].kind, "water")
end)

test("ui recordList labels toggle taps", function()
  local core = require("daylog.core")
  local t = os.time({ year = 2026, month = 12, day = 9, hour = 14, min = 5, sec = 0 })
  local ev = {
    core.makeRecord(t, { type = "tap", kind = "meeting", phase = "start" }),
    core.makeRecord(t + 3600, { type = "tap", kind = "meeting", phase = "end" }),
    core.makeRecord(t + 7200, { type = "tap", kind = "coffee" }),
  }
  eq(ui._recordList(ev), { { text = "16:05 咖啡" }, { text = "15:05 结束开会" }, { text = "14:05 开始开会" } })
end)


test("ui toggleEndMsg flags forgotten sessions", function()
  local t0 = 1000000
  eq(ui._toggleEndMsg("开会", t0, t0 + 40 * 60), "开会 40 分钟")
  eq(ui._toggleEndMsg("开会", t0, t0 + 185 * 60), "开会 185 分钟（超过 3 小时，可能忘了结束）")
end)
