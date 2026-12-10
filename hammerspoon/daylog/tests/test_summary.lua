local summary = require("daylog.summary")

local function at(day, hour, min)
  return os.time({ year = 2026, month = 12, day = day, hour = hour, min = min, sec = 0 })
end

local DIR = "/Users/x/Documents/每日记录"

local function base(over)
  local o = {
    now = at(9, 22, 47), day = "2026-12-09",
    changed = { DIR .. "/2026-12-09.md" }, fileExists = true,
    lastNotified = nil, notifyAfter = "22:30", dayStartHour = 4,
  }
  for k, v in pairs(over or {}) do o[k] = v end
  return o
end

test("summary: notifies when tonight's file is written", function()
  eq(summary._shouldNotify(base()), true)
end)

test("summary: only once per day", function()
  eq(summary._shouldNotify(base({ lastNotified = "2026-12-09" })), false)
  eq(summary._shouldNotify(base({ lastNotified = "2026-12-08" })), true)
end)

test("summary: ignores writes before notifyAfter (manual runs, own edits)", function()
  eq(summary._shouldNotify(base({ now = at(9, 20, 46) })), false)
  eq(summary._shouldNotify(base({ now = at(9, 22, 29) })), false)
  eq(summary._shouldNotify(base({ now = at(9, 22, 30) })), true)
end)

test("summary: after midnight still counts for the same log day", function()
  eq(summary._shouldNotify(base({ now = at(10, 0, 30) })), true)
  eq(summary._shouldNotify(base({ now = at(10, 3, 59) })), true)
end)

test("summary: other files (backfilled yesterday, notes) don't notify", function()
  eq(summary._shouldNotify(base({ changed = { DIR .. "/2026-12-08.md" } })), false)
  eq(summary._shouldNotify(base({ changed = { DIR .. "/系统说明/x.md" } })), false)
  eq(summary._shouldNotify(base({ changed = { DIR .. "/2026-12-08.md", DIR .. "/2026-12-09.md" } })), true)
end)

test("summary: deleted file doesn't notify", function()
  eq(summary._shouldNotify(base({ fileExists = false })), false)
end)

test("summary: path for a day", function()
  eq(summary._path(DIR, "2026-12-09"), DIR .. "/2026-12-09.md")
end)

test("summary: html path for a day", function()
  eq(summary._htmlPath(DIR, "2026-12-09"), DIR .. "/2026-12-09.html")
end)

test("summary: re-render days whose md or sidecar changed", function()
  local days = summary._daysToRender(DIR, {
    DIR .. "/2026-12-09.md", DIR .. "/.view/2026-12-08.json", DIR .. "/2026-12-09.md",
  })
  eq(#days, 2); eq(days[1], "2026-12-08"); eq(days[2], "2026-12-09")
end)

test("summary: own html writes and unrelated files don't re-render", function()
  eq(#summary._daysToRender(DIR, {
    DIR .. "/2026-12-09.html", DIR .. "/.dayview-abc.tmp", DIR .. "/系统说明/2026-12-09.md",
    DIR .. "/.view/notes.json", "/elsewhere/2026-12-09.md",
  }), 0)
  eq(#summary._daysToRender(DIR, nil), 0)
end)
