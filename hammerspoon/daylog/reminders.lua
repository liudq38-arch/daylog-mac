-- Water / toilet / lunch / dinner reminders. Decision logic is pure (_dueKinds);
-- the rest sends notifications and records them in today's events.
local config = require("daylog.config")
local core = require("daylog.core")
local store = require("daylog.store")
local ui = require("daylog.ui")
local tracker = require("daylog.tracker")

local M = {}

local CHECK_SECONDS = 60
local MEAL_CUTOFF_SECONDS = 120 * 60

local TEXT = {
  water  = "该喝口水了 💧",
  toilet = "起来走走，去趟厕所 🚻",
  lunch  = "到饭点了，去吃饭吧 🍚",
  dinner = "到饭点了，去吃饭吧 🍚",
  stand  = "坐太久了，站起来活动一下 🧍",
  meds   = "记得吃药 💊",
}

local timer = nil
local sentMem = {} -- kind -> list of epoch times sent this run (fallback if record write fails)
local pending = {} -- kind -> hs.notify (kept so it isn't GC'd and can be withdrawn)

local function has(list, v)
  for _, x in ipairs(list) do if x == v then return true end end
  return false
end

local function today() return core.dayKey(os.time(), config.dayStartHour) end

local function hhmmToday(now, hhmm)
  local h, m = hhmm:match("^(%d+):(%d+)$")
  local d = os.date("*t", now)
  d.hour, d.min, d.sec = tonumber(h), tonumber(m), 0
  return os.time(d)
end

-- times of today's reminders of `kind`: from events plus o.extraReminders[kind]
-- (in-memory fallback for when the record write failed)
local function reminderTimes(o, kind)
  local out, seen = {}, {}
  local function add(t)
    if not seen[t] then seen[t] = true; out[#out + 1] = t end -- same send in record and memory counts once
  end
  for _, t in ipairs((o.extraReminders or {})[kind] or {}) do add(t) end
  for _, e in ipairs(o.events) do
    if e.type == "reminder" and e.kind == kind and e.t then add(e.t) end
  end
  return out
end

-- last time the user got up: a reset tap, or coming back from being away
-- at least stand.awayBreakMin (a short lock or idle does not count)
local function standBreak(o)
  local tapT = core.lastBreak(o.events, o.cfg.stand.resetKinds)
  local reading = core.sessionIntervals(o.events, "reading", o.now, o.cfg.readingMaxSeconds or 3 * 3600)
  local awayT = core.lastAwayBreak(o.activity, (o.cfg.stand.awayBreakMin or 15) * 60, o.cfg.idleSeconds or 300, reading)
  if tapT and awayT then return math.max(tapT, awayT) end
  return tapT or awayT
end

-- o = {now, events, activity, active, reading, napping, inMeeting, firstActive, cfg} -> list of kinds due now
-- reading: the user is at the computer without touching it, so idle does not hold reminders back
function M._dueKinds(o)
  local out = {}
  if o.napping or o.inMeeting or not (o.active or o.reading) then return out end
  local hours = o.cfg.remindHours
  if not core.inRemindHours(o.now, hours[1], hours[2]) then return out end

  for _, kind in ipairs({ "water", "toilet" }) do
    local c = o.cfg[kind]
    local sent = reminderTimes(o, kind)
    local last
    for _, t in ipairs(sent) do if not last or t > last then last = t end end
    if core.intervalDue({
      now = o.now, lastTap = (kind == "water") and core.lastWaterTap(o.events) or core.lastTap(o.events, kind), firstActive = o.firstActive,
      lastReminder = last, interval = c.interval, repeat_ = c.repeat_,
    }) then out[#out + 1] = kind end
  end

  -- stand: never in the same round as a toilet reminder, nor soon after one
  local standOk = not has(out, "toilet")
  if standOk then
    local lastToilet
    for _, t in ipairs(reminderTimes(o, "toilet")) do
      if not lastToilet or t > lastToilet then lastToilet = t end
    end
    if lastToilet and o.now - lastToilet < o.cfg.stand.afterToiletMin * 60 then standOk = false end
  end
  if standOk then
    local last
    for _, t in ipairs(reminderTimes(o, "stand")) do if not last or t > last then last = t end end
    if core.intervalDue({
      now = o.now, lastTap = standBreak(o),
      firstActive = o.firstActive, lastReminder = last,
      interval = o.cfg.stand.interval, repeat_ = o.cfg.stand.repeat_,
    }) then out[#out + 1] = "stand" end
  end

  for _, slot in ipairs({ "lunch", "dinner" }) do
    local m = o.cfg.meals[slot]
    if m and not core.onceDone(o.events, slot) and o.now <= hhmmToday(o.now, m.at) + MEAL_CUTOFF_SECONDS
      and core.mealDue({
        now = o.now, at = m.at, since = m.since or m.at, lastMeal = nil,
        sentTimes = reminderTimes(o, slot),
      }) then out[#out + 1] = slot end
  end

  local md = o.cfg.meds
  if md and not core.onceDone(o.events, "meds") and o.now <= hhmmToday(o.now, md.at) + MEAL_CUTOFF_SECONDS
    and core.mealDue({ now = o.now, at = md.at, since = md.at, sentTimes = reminderTimes(o, "meds") }) then
    out[#out + 1] = "meds"
  end
  return out
end

function M._withdrawKinds(kind, phase, pendingKinds)
  local isPending = {}
  for _, k in ipairs(pendingKinds) do isPending[k] = true end
  if kind == "meeting" and phase == "start" then
    local out = {}
    for _, k in ipairs(pendingKinds) do out[#out + 1] = k end
    return out
  end
  local want = { kind }
  for _, k in ipairs(config.stand and config.stand.resetKinds or {}) do
    if k == kind then want[#want + 1] = "stand"; break end
  end
  local out, seen = {}, {}
  for _, k in ipairs(want) do
    if isPending[k] and not seen[k] then seen[k] = true; out[#out + 1] = k end
  end
  return out
end

-- while reading, keep the display awake so banners can be seen
local displayHeld = false
local function holdDisplay(on)
  if on == displayHeld then return end
  displayHeld = on
  hs.caffeinate.set("displayIdle", on, false)
end

function M.onTap(kind, phase)
  if kind == "reading" and phase then pcall(holdDisplay, phase == "start") end
  local pk = {}
  for k in pairs(pending) do pk[#pk + 1] = k end
  for _, k in ipairs(M._withdrawKinds(kind, phase, pk)) do
    local n = pending[k]
    if n then pcall(function() n:withdraw() end) end
    pending[k] = nil
  end
end

local function send(kind, now, withSound)
  M.onTap(kind) -- replace any earlier banner of the same kind
  local n = hs.notify.new(function(note)
    if note:activationType() == hs.notify.activationTypes.actionButtonClicked then
      local ok, err = pcall(ui.tap, kind, "reminder")
      if not ok then print("[daylog] reminders tap failed: " .. tostring(err)) end
    end
  end, {
    title = "daylog", informativeText = TEXT[kind],
    actionButtonTitle = "记一下", hasActionButton = true, withdrawAfter = 0,
    soundName = withSound and hs.notify.defaultNotificationSound or nil,
  })
  n:send()
  pending[kind] = n
  local ok = store.append(today(), "events", core.makeRecord(now, { type = "reminder", kind = kind }))
  if not ok then
    sentMem[kind] = sentMem[kind] or {}
    table.insert(sentMem[kind], now)
    print("[daylog] reminders: failed to record " .. kind .. " reminder; using in-memory fallback")
  end
end

local function check()
  local now = os.time()
  local reading = ui.isReading()
  holdDisplay(reading)
  local extra = {}
  for kind, times in pairs(sentMem) do
    extra[kind] = {}
    for _, t in ipairs(times) do
      if core.dayKey(t, config.dayStartHour) == today() then table.insert(extra[kind], t) end
    end
  end
  local o = {
    extraReminders = extra, now = now, events = store.read(today(), "events"), active = tracker.isActive(),
    reading = reading, napping = ui.isNapping(), inMeeting = ui.inMeeting(), activity = store.read(today(), "activity"), firstActive = tracker.firstActiveToday(), cfg = config,
  }
  for _, kind in ipairs(M._dueKinds(o)) do send(kind, now, reading) end
end

function M.start()
  if timer then timer:stop() end
  timer = hs.timer.doEvery(CHECK_SECONDS, function()
    local ok, err = pcall(check)
    if not ok then print("[daylog] reminders check failed: " .. tostring(err)) end
  end)
end

return M
