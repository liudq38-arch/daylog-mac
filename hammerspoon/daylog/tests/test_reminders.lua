local core = require("daylog.core")
local reminders = require("daylog.reminders")
local cfg = require("daylog.config")

local function at(h, m) return os.time({ year = 2026, month = 12, day = 9, hour = h, min = m, sec = 0 }) end
local function tap(t, kind) return core.makeRecord(t, { type = "tap", kind = kind }) end
local function rem(t, kind) return core.makeRecord(t, { type = "reminder", kind = kind }) end

local function has(list, kind)
  for _, k in ipairs(list) do if k == kind then return true end end
  return false
end

local function opts(now, events, extra)
  local o = { now = now, events = events or {}, active = true, napping = false,
              firstActive = at(8, 30), cfg = cfg }
  for k, v in pairs(extra or {}) do o[k] = v end
  return o
end

test("reminders: napping, inactive, outside hours give nothing", function()
  local now = at(13, 0)
  local ev = { tap(now - 61 * 60, "water") }
  truthy(has(reminders._dueKinds(opts(now, ev)), "water"), "baseline due")
  eq(reminders._dueKinds(opts(now, ev, { napping = true })), {})
  eq(reminders._dueKinds(opts(now, ev, { active = false })), {})
  local late = at(23, 30)
  eq(reminders._dueKinds(opts(late, { tap(late - 90 * 60, "water") })), {})
  local early = at(7, 30)
  eq(reminders._dueKinds(opts(early, {}, { firstActive = at(6, 0) })), {})
end)

test("reminders: water interval and repeat", function()
  local now = at(15, 0)
  local ev = { tap(now - 61 * 60, "water") }
  truthy(has(reminders._dueKinds(opts(now, ev)), "water"))
  ev[#ev + 1] = rem(now - 10 * 60, "water")
  truthy(not has(reminders._dueKinds(opts(now, ev)), "water"), "reminded 10 min ago")
  ev[#ev] = rem(now - 30 * 60, "water")
  truthy(has(reminders._dueKinds(opts(now, ev)), "water"), "reminded 30 min ago")
end)

test("reminders: water falls back to firstActive when never tapped", function()
  local now = at(10, 0)
  truthy(has(reminders._dueKinds(opts(now, {}, { firstActive = at(9, 20) })), "water"))
  truthy(not has(reminders._dueKinds(opts(now, {}, { firstActive = at(9, 45) })), "water"))
end)

test("reminders: toilet uses its own 120 min interval", function()
  local now = at(15, 0)
  local ev = { tap(now - 61 * 60, "water"), tap(now - 119 * 60, "toilet") }
  truthy(not has(reminders._dueKinds(opts(now, ev)), "toilet"))
  ev[2] = tap(now - 121 * 60, "toilet")
  truthy(has(reminders._dueKinds(opts(now, ev)), "toilet"))
end)

test("reminders: lunch schedule", function()
  local water = tap(at(11, 30), "water")
  truthy(has(reminders._dueKinds(opts(at(12, 0), { water })), "lunch"))
  truthy(not has(reminders._dueKinds(opts(at(12, 0), { water, tap(at(11, 50), "lunch") })), "lunch"), "already ate")
  truthy(not has(reminders._dueKinds(opts(at(12, 29), { water, rem(at(12, 0), "lunch") })), "lunch"), "29 min after first")
  truthy(has(reminders._dueKinds(opts(at(12, 30), { water, rem(at(12, 0), "lunch") })), "lunch"), "30 min after first")
  truthy(not has(reminders._dueKinds(opts(at(13, 0), { water, rem(at(12, 0), "lunch"), rem(at(12, 30), "lunch") })), "lunch"), "two sent")
  truthy(not has(reminders._dueKinds(opts(at(14, 1), { water })), "lunch"), "past cutoff")
end)

test("reminders: dinner schedule", function()
  local water = tap(at(17, 30), "water")
  truthy(has(reminders._dueKinds(opts(at(18, 0), { water })), "dinner"))
  truthy(not has(reminders._dueKinds(opts(at(20, 1), { water })), "dinner"), "past cutoff")
  truthy(not has(reminders._dueKinds(opts(at(18, 0), { water, tap(at(17, 40), "dinner") })), "dinner"))
end)

test("reminders: breakfast and tea are never reminded", function()
  for _, t in ipairs({ at(9, 0), at(12, 0), at(15, 30), at(18, 0) }) do
    local list = reminders._dueKinds(opts(t, {}))
    truthy(not has(list, "breakfast") and not has(list, "tea"))
  end
end)

test("reminders: in-memory send counts when the record write failed", function()
  local now = at(15, 0)
  local ev = { tap(now - 61 * 60, "water") }
  truthy(not has(reminders._dueKinds(opts(now, ev, { extraReminders = { water = { now - 10 * 60 } } })), "water"))
  truthy(has(reminders._dueKinds(opts(now, ev, { extraReminders = { water = { now - 30 * 60 } } })), "water"))
  local n = at(12, 29)
  truthy(not has(reminders._dueKinds(opts(n, {}, { extraReminders = { lunch = { at(12, 0) } } })), "lunch"))
end)

test("reminders: no firstActive and no tap means water not due", function()
  eq(has(reminders._dueKinds(opts(at(15, 0), {}, { firstActive = false })), "water"), false)
end)

test("reminders: a send present in both record and memory counts once", function()
  local water = tap(at(11, 30), "water")
  local ev = { water, rem(at(12, 0), "lunch") }
  local due = reminders._dueKinds(opts(at(12, 30), ev, { extraReminders = { lunch = { at(12, 0) } } }))
  truthy(has(due, "lunch"), "second lunch reminder at 12:30")
end)

test("reminders: lunch 2nd reminder is 30 min after the first actual send", function()
  local water = tap(at(12, 40), "water")
  local first = rem(at(12, 45), "lunch")
  truthy(not has(reminders._dueKinds(opts(at(12, 46), { water, first })), "lunch"), "1 min after first")
  truthy(not has(reminders._dueKinds(opts(at(13, 14), { water, first })), "lunch"), "29 min after first")
  truthy(has(reminders._dueKinds(opts(at(13, 15), { water, first })), "lunch"), "30 min after first")
  truthy(not has(reminders._dueKinds(opts(at(14, 1), { water, first })), "lunch"), "past 14:00 cutoff")
end)

test("reminders: refill resets the water timer (interval 30)", function()
  local now = at(15, 0)
  eq(cfg.water.interval, 30)
  local ev = { tap(now - 90 * 60, "water"), tap(now - 20 * 60, "refill") }
  truthy(not has(reminders._dueKinds(opts(now, ev)), "water"), "refill 20 min ago")
  ev = { tap(now - 90 * 60, "water"), tap(now - 31 * 60, "refill") }
  truthy(has(reminders._dueKinds(opts(now, ev)), "water"), "refill 31 min ago, no reminder")
  ev = { tap(now - 90 * 60, "water"), tap(now - 20 * 60, "refill") }
  ev[#ev + 1] = core.makeRecord(now - 19 * 60, { type = "undo", target_ts = ev[2].ts })
  truthy(has(reminders._dueKinds(opts(now, ev)), "water"), "undone refill does not reset")
end)
